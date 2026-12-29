require "json"
require "net/http"

module Pay
  module AppStore
    # The parts of the App Store Server API that Pay needs
    # https://developer.apple.com/documentation/appstoreserverapi
    class Client
      PRODUCTION = "https://api.storekit.apple.com"
      SANDBOX = "https://api.storekit-sandbox.apple.com"

      attr_reader :bundle_id

      def initialize(bundle_id:)
        @bundle_id = bundle_id
      end

      def subscription_statuses(transaction_id)
        get("/inApps/v1/subscriptions/#{ERB::Util.url_encode(transaction_id)}")
      end

      def transaction(transaction_id)
        get("/inApps/v1/transactions/#{ERB::Util.url_encode(transaction_id)}")
      end

      private

      # A transaction ID doesn't say which environment it is from. Apple's advice is to ask production first.
      def get(path)
        request(PRODUCTION, path)
      rescue NotFound
        raise unless AppStore.accept_sandbox?
        request(SANDBOX, path)
      end

      def request(host, path)
        raise Error, "The App Store Server API needs an issuer ID, a key ID and a private key" unless AppStore.api_configured?

        uri = URI("#{host}#{path}")
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) do |http|
          http.get(uri.request_uri, "Authorization" => "Bearer #{token}", "Accept" => "application/json")
        end

        case response
        when Net::HTTPSuccess then JSON.parse(response.body)
        when Net::HTTPNotFound then raise NotFound, error_message(response)
        else raise Error, error_message(response)
        end
      rescue JSON::ParserError, SocketError, SystemCallError, Timeout::Error, OpenSSL::OpenSSLError => e
        raise Error, "The App Store Server API request failed: #{e.class}"
      end

      def token
        now = Time.current.to_i
        payload = {iss: AppStore.issuer_id, iat: now, exp: now + 5.minutes.to_i, aud: "appstoreconnect-v1", bid: bundle_id}
        ::JWT.encode(payload, OpenSSL::PKey::EC.new(AppStore.private_key), "ES256", {kid: AppStore.key_id, typ: "JWT"})
      end

      def error_message(response)
        details = begin
          JSON.parse(response.body).values_at("errorCode", "errorMessage").compact.join(" ")
        rescue JSON::ParserError, TypeError
          nil
        end
        ["App Store Server API responded with #{response.code}", details.presence].compact.join(": ")
      end
    end
  end
end
