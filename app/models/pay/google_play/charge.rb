module Pay
  module GooglePlay
    # One Google Play order: a one-time product, or one period of a subscription.
    # The amounts are what the customer paid, tax included. Google's fee isn't taken off.
    class Charge < Pay::Charge
      extend Pay::Sync

      UNPAID = Pay.make_shareable(%w[STATE_UNSPECIFIED PENDING CANCELED])

      store_accessor :data, :product_id
      store_accessor :data, :package_name

      def self.sync(order_id, object: nil, customer: nil, subscription: nil, package_name: nil)
        sync_with_retries do
          pay_charge = find_by(processor_id: order_id)
          package_name ||= pay_charge&.package_name
          order = object || GooglePlay.each_package(package_name) { |name| Client.new(package_name: package_name = name).order(order_id) }

          subscription ||= pay_charge&.subscription || Subscription.find_by(processor_id: order["purchaseToken"])
          pay_customer = pay_charge&.customer || subscription&.customer || customer
          amount = GooglePlay.to_subunit(order["total"])
          return pay_charge if pay_customer.nil? || (pay_charge.nil? && (amount.zero? || UNPAID.include?(order["state"])))

          attributes = {
            amount: amount,
            amount_refunded: amount_refunded_for(order, amount),
            tax: GooglePlay.to_subunit(order["tax"]),
            currency: order.dig("total", "currencyCode").to_s.downcase,
            created_at: GooglePlay.time(order["createTime"]),
            payment_method_type: "google_play",
            product_id: order.dig("lineItems", 0, "productId"),
            package_name: package_name,
            subscription: subscription,
            object: order
          }

          if pay_charge
            pay_charge.with_lock { pay_charge.update!(attributes) }
            pay_charge
          else
            create!(attributes.merge(customer: pay_customer, processor_id: order_id))
          end
        end
      end

      # Google refunds one-time products that aren't acknowledged within three days
      def self.sync_product(purchase_token, customer: nil, package_name: nil)
        product = GooglePlay.each_package(package_name) { |name| Client.new(package_name: package_name = name).product(purchase_token) }
        return if product["testPurchaseContext"] && !GooglePlay.accept_test_purchases?
        return if product["orderId"].blank?

        pay_customer = find_pay_customer(product["obfuscatedExternalAccountId"]) || customer
        return unless pay_customer

        pay_charge = sync(product["orderId"], customer: pay_customer, package_name: package_name)
        purchased = product.dig("purchaseStateContext", "purchaseState") == "PURCHASED"
        if pay_charge && purchased && product["acknowledgementState"] == "ACKNOWLEDGEMENT_STATE_PENDING"
          Client.new(package_name: package_name).acknowledge_product(purchase_token, product_id: product.dig("productLineItem", 0, "productId"))
        end
        pay_charge
      end

      def self.amount_refunded_for(order, amount)
        return amount if order["state"] == "REFUNDED"

        order.dig("orderHistory", "partialRefundEvents").to_a
          .select { |event| event["state"] == "PROCESSED_SUCCESSFULLY" }
          .sum { |event| GooglePlay.to_subunit(event.dig("refundDetails", "total")) }
      end
      private_class_method :amount_refunded_for

      def sync!(**options)
        super(package_name: package_name, **options)
      end

      def api_record
        GooglePlay.each_package(package_name) { |name| Client.new(package_name: name).order(processor_id) }
      end

      # Google only refunds whole orders through its API. revoke: true also takes the purchase away.
      def refund!(amount_to_refund = nil, revoke: false)
        amount_to_refund ||= amount
        raise Pay::NotSupportedError, "Google Play can only refund the whole payment" unless amount_to_refund == amount && !refunded?

        GooglePlay.each_package(package_name) { |name| Client.new(package_name: name).refund_order(processor_id, revoke: revoke) }
        update!(amount_refunded: amount)
      end
    end
  end
end

ActiveSupport.run_load_hooks :pay_google_play_charge, Pay::GooglePlay::Charge
