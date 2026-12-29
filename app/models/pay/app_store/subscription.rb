module Pay
  module AppStore
    # The processor ID is Apple's originalTransactionId, which stays the same through renewals and plan changes.
    # The plan is the product ID.
    class Subscription < Pay::Subscription
      extend Pay::Sync

      store_accessor :data, :bundle_id
      store_accessor :data, :environment
      store_accessor :data, :signed_at
      store_accessor :data, :next_plan

      # Still marked as active although the paid period is over: a notification went missing. Call sync! on these.
      scope :renewal_overdue, -> { where(status: %w[active trialing], current_period_end: ...1.hour.ago).not_ended }

      # object: {"status" => 1, "transaction" => {…}, "renewal" => {…}}, decoded. Fetched from Apple when left out.
      def self.sync(original_transaction_id, object: nil, customer: nil, name: Pay.default_product_name, bundle_id: nil)
        sync_with_retries do
          state = object || Pay::AppStore.retrieve_subscription(original_transaction_id, bundle_id: bundle_id)
          transaction, renewal = state.fetch("transaction"), state["renewal"] || {}

          pay_subscription = find_by(processor_id: transaction["originalTransactionId"])
          return pay_subscription if pay_subscription&.newer_than?(transaction, renewal)

          # Someone can cancel on one account and subscribe again from another with the same Apple ID.
          # Apple sees one subscription, and it belongs to the account of the latest purchase.
          pay_customer = find_pay_customer((transaction["appAccountToken"] || renewal["appAccountToken"])&.downcase) || pay_subscription&.customer || customer
          return unless pay_customer

          attributes = attributes_for(state, pay_subscription).merge(customer: pay_customer)
          if pay_subscription
            pay_subscription.with_lock { pay_subscription.update!(attributes) }
            pay_subscription
          else
            create!(attributes.merge(name: name, processor_id: transaction["originalTransactionId"]))
          end
        end
      end

      def self.attributes_for(state, pay_subscription)
        transaction, renewal = state.fetch("transaction"), state["renewal"] || {}
        status = state["status"] || status_from(transaction)
        trial = transaction["offerDiscountType"] == "FREE_TRIAL"
        expires_at = AppStore.time(transaction["expiresDate"])
        period_end = (status == GRACE_PERIOD && AppStore.time(renewal["gracePeriodExpiresDate"])) || expires_at

        {
          status: pay_status(status, trial: trial),
          processor_plan: transaction["productId"],
          quantity: transaction["quantity"] || 1,
          current_period_start: AppStore.time(transaction["purchaseDate"]),
          current_period_end: period_end,
          trial_ends_at: (expires_at if trial),
          ends_at: ends_at_for(status, transaction, renewal, period_end, pay_subscription),
          bundle_id: transaction["bundleId"],
          environment: transaction["environment"],
          signed_at: signed_at(transaction, renewal),
          next_plan: renewal["autoRenewProductId"],
          object: state
        }
      end

      # Active means the customer is entitled to the plan. During the billing grace period Apple still wants them
      # to have it. During billing retry they don't, while Apple keeps trying to charge them.
      def self.pay_status(status, trial: false)
        case status
        when ACTIVE, GRACE_PERIOD then trial ? "trialing" : "active"
        when BILLING_RETRY then "past_due"
        else "canceled"
        end
      end

      # A transaction from a device has no status with it
      def self.status_from(transaction)
        return REVOKED if transaction["revocationDate"].present?
        AppStore.time(transaction["expiresDate"])&.future? ? ACTIVE : EXPIRED
      end

      def self.ends_at_for(status, transaction, renewal, period_end, pay_subscription)
        case status
        when REVOKED then AppStore.time(transaction["revocationDate"]) || Time.current
        when EXPIRED then [period_end, Time.current].compact.min
        when ACTIVE, GRACE_PERIOD
          if renewal.key?("autoRenewStatus")
            period_end if renewal["autoRenewStatus"].to_i == 0
          elsif pay_subscription&.current_period_end == period_end
            pay_subscription.ends_at # Nothing new is known about the renewal
          end
        end
      end

      def self.signed_at(transaction, renewal)
        [transaction["signedDate"], renewal["signedDate"]].compact.map(&:to_i).max
      end

      private_class_method :attributes_for, :pay_status, :status_from, :ends_at_for

      # Notifications can arrive late, twice or in the wrong order, and a refund can be about an earlier period
      def newer_than?(transaction, renewal)
        purchased_at = AppStore.time(transaction["purchaseDate"])
        return true if current_period_start && purchased_at && purchased_at < current_period_start

        signed_at.to_i > self.class.signed_at(transaction, renewal).to_i
      end

      def sync!(**options)
        super(bundle_id: bundle_id, **options)
      end

      def api_record(**options)
        Pay::AppStore.retrieve_subscription(processor_id, bundle_id: bundle_id)
      end

      def portal_url
        customer.portal_url
      end

      def paused?
        false
      end

      def resumable?
        false
      end

      # Nothing can be canceled from the server, so deleting an account doesn't stop Apple from charging.
      # Send customers to portal_url first.
      def cancel_on_destroy?
        false
      end

      def cancel(**options)
        managed_by_customer!
      end

      def cancel_now!(**options)
        managed_by_customer!
      end

      def pause(**options)
        raise Pay::NotSupportedError, "The App Store doesn't pause subscriptions"
      end

      def resume
        managed_by_customer!
      end

      def swap(plan, **options)
        managed_by_customer!
      end

      def change_quantity(quantity, **options)
        managed_by_customer!
      end

      def retry_failed_payment
        raise Pay::NotSupportedError, "Apple retries failed payments itself"
      end

      private

      def managed_by_customer!
        raise Pay::NotSupportedError, "Only the customer can change an App Store subscription, in the app or at #{portal_url}"
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_app_store_subscription, Pay::AppStore::Subscription
