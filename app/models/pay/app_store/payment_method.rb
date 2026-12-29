module Pay
  module AppStore
    # Apple doesn't share how a customer pays, so there are none of these
    class PaymentMethod < Pay::PaymentMethod
      def make_default!
        raise Pay::NotSupportedError, "Payment methods are managed in the App Store"
      end

      def detach
        raise Pay::NotSupportedError, "Payment methods are managed in the App Store"
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_app_store_payment_method, Pay::AppStore::PaymentMethod
