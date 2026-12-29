module Pay
  module AppStore
    # One transaction: a purchase, or one period of a subscription.
    #
    # Amounts are what the customer paid according to the transaction. Apple's fee and taxes aren't in it, and
    # Apple's own reports are the ones to use for accounting.
    class Charge < Pay::Charge
      extend Pay::Sync

      # The customer lost access without getting money back
      UNPAID_REVOCATIONS = Pay.make_shareable(%w[FAMILY_REVOKE ASSIGNMENT_REVOKE])

      store_accessor :data, :product_id
      store_accessor :data, :bundle_id
      store_accessor :data, :environment

      def self.sync(transaction_id, object: nil, customer: nil, subscription: nil, bundle_id: nil)
        sync_with_retries do
          transaction = object || Pay::AppStore.retrieve_transaction(transaction_id, bundle_id: bundle_id)
          pay_charge = find_by(processor_id: transaction["transactionId"])
          pay_customer = pay_charge&.customer || find_pay_customer(transaction["appAccountToken"]&.downcase) || subscription&.customer || customer
          amount = amount_for(transaction)
          return pay_charge if pay_customer.nil? || amount.zero?

          attributes = {
            amount: amount,
            amount_refunded: amount_refunded_for(transaction, amount),
            currency: transaction["currency"].to_s.downcase,
            created_at: AppStore.time(transaction["purchaseDate"]),
            payment_method_type: "app_store",
            product_id: transaction["productId"],
            bundle_id: transaction["bundleId"],
            environment: transaction["environment"],
            object: transaction
          }
          attributes[:subscription] = subscription if subscription

          if pay_charge
            pay_charge.with_lock { pay_charge.update!(attributes) }
            pay_charge
          else
            create!(attributes.merge(customer: pay_customer, processor_id: transaction["transactionId"]))
          end
        end
      end

      # Apple sends prices in thousandths of the currency. A subscription's price is for one seat.
      def self.amount_for(transaction)
        seats = (transaction["type"] == SUBSCRIPTION_TYPE) ? (transaction["quantity"] || 1) : 1
        (transaction["price"].to_i * seats * Pay::Currency.subunit_to_unit_for(transaction["currency"])).fdiv(1000).round
      end

      def self.amount_refunded_for(transaction, amount)
        return 0 if transaction["revocationDate"].blank? || UNPAID_REVOCATIONS.include?(transaction["revocationType"])

        # 100% is 100000
        (amount * (transaction["revocationPercentage"] || 100_000)).fdiv(100_000).round
      end

      def sync!(**options)
        super(bundle_id: bundle_id, **options)
      end

      def api_record
        Pay::AppStore.retrieve_transaction(processor_id, bundle_id: bundle_id)
      end

      def refund!(amount_to_refund = nil)
        raise Pay::NotSupportedError, "Only Apple can refund an in-app purchase"
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_app_store_charge, Pay::AppStore::Charge
