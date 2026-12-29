module Pay
  module GooglePlay
    # The processor ID is the purchase token. It stays the same through renewals, and is replaced when the customer
    # changes plans or subscribes again, so a subscription's processor ID can change.
    # The plan is "product_id:base_plan_id", because one product can have a monthly and a yearly base plan.
    class Subscription < Pay::Subscription
      extend Pay::Sync

      # Active means the customer is entitled to the plan. During the grace period Google still wants them to have it.
      # On hold they don't, while Google keeps trying to charge them.
      STATUSES = Pay.make_shareable({
        "SUBSCRIPTION_STATE_PENDING" => "incomplete",
        "SUBSCRIPTION_STATE_ACTIVE" => "active",
        "SUBSCRIPTION_STATE_IN_GRACE_PERIOD" => "active",
        "SUBSCRIPTION_STATE_CANCELED" => "active", # Paid until the end of the period, see ends_at
        "SUBSCRIPTION_STATE_ON_HOLD" => "past_due",
        "SUBSCRIPTION_STATE_PAUSED" => "paused",
        "SUBSCRIPTION_STATE_EXPIRED" => "canceled",
        "SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED" => "canceled"
      })

      store_accessor :data, :package_name

      # Still marked as active although the paid period is over: a notification went missing. Call sync! on these.
      scope :renewal_overdue, -> { where(status: %w[active trialing], current_period_end: ...1.hour.ago).not_ended }

      def self.sync(purchase_token, object: nil, customer: nil, name: Pay.default_product_name, package_name: nil)
        sync_with_retries do
          package_name ||= find_by(processor_id: purchase_token)&.package_name
          purchase = object || GooglePlay.each_package(package_name) { |id| Client.new(package_name: package_name = id).subscription(purchase_token) }
          return if purchase["testPurchase"] && !GooglePlay.accept_test_purchases?

          pay_subscription = find_by(processor_id: purchase_token)
          # The old purchase of someone who changed plans. The new one took over its record.
          return if pay_subscription.nil? && purchase.dig("canceledStateContext", "replacementCancellation")

          pay_subscription ||= find_by(processor_id: purchase["linkedPurchaseToken"]) if purchase["linkedPurchaseToken"]
          pay_customer = find_pay_customer(account_id(purchase)) || pay_subscription&.customer || customer
          return unless pay_customer

          attributes = attributes_for(purchase).merge(customer: pay_customer, processor_id: purchase_token, package_name: package_name)
          if pay_subscription
            pay_subscription.with_lock { pay_subscription.update!(attributes) }
          else
            pay_subscription = create!(attributes.merge(name: name))
          end

          pay_subscription.finish_purchase(purchase)
          pay_subscription
        end
      end

      def self.account_id(purchase)
        # The second one is for customers who subscribe again from the Play Store instead of the app
        purchase.dig("externalAccountIdentifiers", "obfuscatedExternalAccountId") ||
          purchase.dig("outOfAppPurchaseContext", "expiredExternalAccountIdentifiers", "obfuscatedExternalAccountId")
      end

      def self.attributes_for(purchase)
        item = purchase.fetch("lineItems").max_by { |line_item| line_item["expiryTime"].to_s }
        state = purchase["subscriptionState"]
        trial = !item.dig("offerPhase", "freeTrial").nil? # An empty object
        period_end = GooglePlay.time(item["expiryTime"])
        status = STATUSES.fetch(state, "incomplete")

        {
          status: (status == "active" && trial) ? "trialing" : status,
          processor_plan: [item["productId"], item.dig("offerDetails", "basePlanId")].compact.join(":"),
          quantity: 1,
          current_period_end: period_end,
          trial_ends_at: (period_end if trial),
          pause_resumes_at: GooglePlay.time(purchase.dig("pausedStateContext", "autoResumeTime")),
          ends_at: ends_at_for(state, item, period_end),
          created_at: GooglePlay.time(purchase["startTime"]) || Time.current,
          object: purchase
        }
      end

      def self.ends_at_for(state, item, period_end)
        case state
        when "SUBSCRIPTION_STATE_EXPIRED", "SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED"
          [period_end, Time.current].compact.min
        when "SUBSCRIPTION_STATE_CANCELED"
          period_end
        when "SUBSCRIPTION_STATE_ACTIVE", "SUBSCRIPTION_STATE_IN_GRACE_PERIOD"
          # A prepaid plan has nothing that renews
          period_end if item["prepaidPlan"]
        end
      end

      private_class_method :account_id, :attributes_for, :ends_at_for

      # Google refunds a subscription that isn't acknowledged within three days, so do that once it's saved.
      # Then record the latest payment, if it's a new one.
      def finish_purchase(purchase)
        client = Client.new(package_name: package_name)
        items = purchase.fetch("lineItems")

        if purchase["acknowledgementState"] == "ACKNOWLEDGEMENT_STATE_PENDING" && purchase["subscriptionState"] == "SUBSCRIPTION_STATE_ACTIVE"
          client.acknowledge_subscription(processor_id, product_id: items.first["productId"])
        end

        items.filter_map { |item| item["latestSuccessfulOrderId"] }.uniq.each do |order_id|
          next if Charge.exists?(customer_id: customer_id, processor_id: order_id)
          Charge.sync(order_id, subscription: self, package_name: package_name)
        end
      end

      def sync!(**options)
        super(package_name: package_name, **options)
      end

      def api_record(**options)
        GooglePlay.each_package(package_name) { |name| Client.new(package_name: name).subscription(processor_id) }
      end

      def portal_url
        "#{customer.portal_url}?#{{sku: processor_plan.split(":").first, package: package_name}.compact.to_query}"
      end

      def paused?
        status == "paused"
      end

      def resumable?
        false
      end

      # Stops the renewals. The customer keeps the plan until the end of the period they paid for.
      def cancel(**options)
        return if canceled?

        client.cancel_subscription(processor_id)
        sync!
      end

      # Ends the subscription now. Google always refunds with this: :prorated for the time that's left, :full for the latest payment
      def cancel_now!(refund: nil, **options)
        raise Pay::NotSupportedError, "Google Play can only end a subscription now with a refund. Pass refund: :prorated or refund: :full" unless %i[prorated full].include?(refund)

        client.revoke_subscription(processor_id, refund: refund)
        sync!
      end

      def cancel_on_destroy?
        !canceled? && %w[active trialing past_due paused].include?(status)
      end

      # The account is gone, so Google must stop charging. Nothing is refunded.
      def cancel_after_owner_destroy!
        client.cancel_subscription(processor_id) if cancel_on_destroy?
      end

      def pause(**options)
        managed_by_customer!
      end

      def resume
        managed_by_customer!
      end

      def swap(plan, **options)
        managed_by_customer!
      end

      def change_quantity(quantity, **options)
        raise Pay::NotSupportedError, "Google Play subscriptions have no quantity"
      end

      def retry_failed_payment
        raise Pay::NotSupportedError, "Google retries failed payments itself"
      end

      private

      def client
        Client.new(package_name: package_name)
      end

      def cancel_before_destroy
        cancel_after_owner_destroy!
      rescue => e
        Rails.logger.info "[Pay] Unable to automatically cancel subscription `google_play #{id}`: #{e.message}"
      end

      def managed_by_customer!
        raise Pay::NotSupportedError, "Only the customer can do this, in the app or at #{portal_url}"
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_google_play_subscription, Pay::GooglePlay::Subscription
