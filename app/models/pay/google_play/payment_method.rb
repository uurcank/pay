module Pay
  module GooglePlay
    # Google doesn't share how a customer pays, so there are none of these
    class PaymentMethod < Pay::PaymentMethod
      def make_default!
        raise Pay::NotSupportedError, "Payment methods are managed in Google Play"
      end

      def detach
        raise Pay::NotSupportedError, "Payment methods are managed in Google Play"
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_google_play_payment_method, Pay::GooglePlay::PaymentMethod
