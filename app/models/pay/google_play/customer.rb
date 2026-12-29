module Pay
  module GooglePlay
    class Customer < Pay::Customer
      has_many :charges, dependent: :destroy, class_name: "Pay::GooglePlay::Charge"
      has_many :subscriptions, dependent: :destroy, class_name: "Pay::GooglePlay::Subscription"
      has_many :payment_methods, dependent: :destroy, class_name: "Pay::GooglePlay::PaymentMethod"
      has_one :default_payment_method, -> { where(default: true) }, class_name: "Pay::GooglePlay::PaymentMethod"

      # Google has no customers. The processor ID is a UUID of ours that the app attaches to a purchase.
      def api_record
        update!(processor_id: SecureRandom.uuid) unless processor_id?
        self
      end

      def update_api_record(**attributes)
        self
      end

      # The app passes this to Play Billing when it starts a purchase: BillingFlowParams setObfuscatedAccountId
      def obfuscated_account_id
        api_record.processor_id
      end

      # Records a subscription right after it was bought or restored in the app, without waiting for Google's
      # notification. Takes the purchase token, returns a Pay::Subscription.
      def sync_subscription(purchase_token, package_name: nil)
        api_record
        only_mine Subscription.sync(purchase_token, customer: self, package_name: package_name)
      end

      # The same for a one-time product. Returns a Pay::Charge.
      def sync_product(purchase_token, package_name: nil)
        api_record
        only_mine Charge.sync_product(purchase_token, customer: self, package_name: package_name)
      end

      def charge(amount, options = {})
        raise Pay::NotSupportedError, "In-app purchases are made in the app, not from the server"
      end

      def subscribe(name: Pay.default_product_name, plan: Pay.default_plan_name, **options)
        raise Pay::NotSupportedError, "In-app purchases are made in the app, not from the server"
      end

      def add_payment_method(payment_method_id = nil, default: false)
        raise Pay::NotSupportedError, "Payment methods are managed in Google Play"
      end

      # Where customers manage or cancel their subscriptions
      def portal_url
        "https://play.google.com/store/account/subscriptions"
      end

      private

      # A purchase token can be copied, so it only counts for the customer who made the purchase
      def only_mine(record)
        raise Error, "This purchase belongs to another customer" if record && record.customer_id != id
        record
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_google_play_customer, Pay::GooglePlay::Customer
