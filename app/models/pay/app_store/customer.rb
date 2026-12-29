module Pay
  module AppStore
    class Customer < Pay::Customer
      has_many :charges, dependent: :destroy, class_name: "Pay::AppStore::Charge"
      has_many :subscriptions, dependent: :destroy, class_name: "Pay::AppStore::Subscription"
      has_many :payment_methods, dependent: :destroy, class_name: "Pay::AppStore::PaymentMethod"
      has_one :default_payment_method, -> { where(default: true) }, class_name: "Pay::AppStore::PaymentMethod"

      # Apple has no customers. The processor ID is a UUID of ours that the app attaches to a purchase.
      def api_record
        update!(processor_id: SecureRandom.uuid) unless processor_id?
        self
      end

      def update_api_record(**attributes)
        self
      end

      # The app passes this to StoreKit when it starts a purchase: Product.PurchaseOption.appAccountToken(_:)
      def app_account_token
        api_record.processor_id
      end

      # Records a purchase right after it was made or restored in the app, without waiting for Apple's notification.
      # Takes the signed transaction (jwsRepresentation in StoreKit), returns a Pay::Subscription or a Pay::Charge.
      def sync_transaction(signed_transaction)
        transaction = AppStore.decode_transaction(signed_transaction)
        verify_owner!(transaction)
        return Charge.sync(transaction["transactionId"], object: transaction, customer: self) unless transaction["type"] == SUBSCRIPTION_TYPE

        # The transaction doesn't say whether the subscription renews, so ask Apple when we can
        object = {"transaction" => transaction} unless AppStore.api_configured?
        subscription = Subscription.sync(transaction["originalTransactionId"], object: object, customer: self, bundle_id: transaction["bundleId"])
        raise Error, "This purchase belongs to another customer" unless subscription&.customer_id == id

        Charge.sync(transaction["transactionId"], object: transaction, customer: self, subscription: subscription)
        subscription
      end

      def charge(amount, options = {})
        raise Pay::NotSupportedError, "In-app purchases are made in the app, not from the server"
      end

      def subscribe(name: Pay.default_product_name, plan: Pay.default_plan_name, **options)
        raise Pay::NotSupportedError, "In-app purchases are made in the app, not from the server"
      end

      def add_payment_method(payment_method_id = nil, default: false)
        raise Pay::NotSupportedError, "Payment methods are managed in the App Store"
      end

      # Where customers manage or cancel their subscriptions
      def portal_url
        "https://apps.apple.com/account/subscriptions"
      end

      private

      # A signed transaction can be copied, so it only counts for the customer who made the purchase.
      # Purchases that started outside the app have no token: those belong to whoever brings them first.
      def verify_owner!(transaction)
        token = transaction["appAccountToken"]
        belongs_here = if token.present?
          token.casecmp?(app_account_token)
        else
          owner_id = Subscription.find_by(processor_id: transaction["originalTransactionId"])&.customer_id ||
            Charge.find_by(processor_id: transaction["transactionId"])&.customer_id
          owner_id.nil? || owner_id == id
        end

        raise Error, "This purchase belongs to another customer" unless belongs_here
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_app_store_customer, Pay::AppStore::Customer
