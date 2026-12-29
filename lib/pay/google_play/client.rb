require "json"
require "net/http"

module Pay
  module GooglePlay
    # The parts of the Google Play Developer API that Pay needs
    # https://developers.google.com/android-publisher/api-ref/rest/v3
    class Client
      HOST = "androidpublisher.googleapis.com"
      SCOPE = "https://www.googleapis.com/auth/androidpublisher"

      attr_reader :package_name

      def initialize(package_name:)
        GooglePlay.verify_package!(package_name)
        @package_name = package_name
      end

      def subscription(token)
        request(Net::HTTP::Get, "purchases/subscriptionsv2/tokens/#{escape(token)}")
      end

      def acknowledge_subscription(token, product_id:)
        request(Net::HTTP::Post, "purchases/subscriptions/#{escape(product_id)}/tokens/#{escape(token)}:acknowledge", {})
      end

      # The subscription runs until the end of the paid period and doesn't renew
      def cancel_subscription(token)
        request(Net::HTTP::Post, "purchases/subscriptionsv2/tokens/#{escape(token)}:cancel", {cancellationContext: {cancellationType: "USER_REQUESTED_STOP_RENEWALS"}})
      end

      # The subscription ends now. refund is :full (the latest payment) or :prorated (the time that's left).
      def revoke_subscription(token, refund:)
        context = {full: {fullRefund: {}}, prorated: {proratedRefund: {}}}.fetch(refund)
        request(Net::HTTP::Post, "purchases/subscriptionsv2/tokens/#{escape(token)}:revoke", {revocationContext: context})
      end

      def product(token)
        request(Net::HTTP::Get, "purchases/productsv2/tokens/#{escape(token)}")
      end

      def acknowledge_product(token, product_id:)
        request(Net::HTTP::Post, "purchases/products/#{escape(product_id)}/tokens/#{escape(token)}:acknowledge", {})
      end

      def order(order_id)
        request(Net::HTTP::Get, "orders/#{escape(order_id)}")
      end

      # revoke: true also takes the purchase away from the customer
      def refund_order(order_id, revoke: false)
        request(Net::HTTP::Post, "orders/#{escape(order_id)}:refund?revoke=#{revoke}")
      end

      private

      def request(verb, path, body = nil)
        request = verb.new("/androidpublisher/v3/applications/#{escape(package_name)}/#{path}", "Accept" => "application/json", "Authorization" => "Bearer #{GooglePlay.access_token}")
        if body
          request["Content-Type"] = "application/json"
          request.body = body.to_json
        end

        response = Net::HTTP.start(HOST, 443, use_ssl: true, open_timeout: 10, read_timeout: 20) { |http| http.request(request) }

        case response
        when Net::HTTPSuccess then response.body.present? ? JSON.parse(response.body) : {}
        # A purchase token that expired long ago is answered with 410
        when Net::HTTPNotFound, Net::HTTPGone then raise NotFound, error_message(response)
        else raise Error, error_message(response)
        end
      rescue JSON::ParserError, SocketError, SystemCallError, Timeout::Error, OpenSSL::OpenSSLError => e
        raise Error, "The Google Play Developer API request failed: #{e.class}"
      end

      def escape(value)
        ERB::Util.url_encode(value)
      end

      def error_message(response)
        message = begin
          JSON.parse(response.body).dig("error", "message")
        rescue JSON::ParserError, TypeError, NoMethodError
          nil
        end
        ["Google Play Developer API responded with #{response.code}", message.presence].compact.join(": ")
      end
    end
  end
end
