require "stringio"

module Pay
  # In-app purchases sold through Google Play
  module GooglePlay
    class Error < Pay::Error
    end

    # The notification didn't come from the Pub/Sub subscription this app set up
    class InvalidSignature < Error
    end

    class NotFound < Error
    end

    autoload :Client, "pay/google_play/client"

    module Webhooks
      autoload :OneTimeProduct, "pay/google_play/webhooks/one_time_product"
      autoload :Subscription, "pay/google_play/webhooks/subscription"
      autoload :VoidedPurchase, "pay/google_play/webhooks/voided_purchase"
    end

    extend Env

    credential :service_account, :package_name, :push_audience, :push_service_account_email, :accept_test_purchases

    def self.enabled?
      Pay.enabled_processors.include?(:google_play) && !!defined?(::Google::Auth)
    end

    # The JSON key of a Google Cloud service account with access to the app in the Play Console, as a string or a hash
    def self.service_account
      value = super
      value.is_a?(Hash) ? value.to_json : value
    end

    # The apps whose purchases are accepted: one package name, a list, or a comma separated string
    def self.package_names
      Array(package_name).flat_map { |name| name.to_s.split(",") }.map(&:strip).reject(&:empty?)
    end

    # License testers, added in the Play Console, buy for free
    def self.accept_test_purchases?
      value = accept_test_purchases
      value.nil? ? !Rails.env.production? : ActiveModel::Type::Boolean.new.cast(value)
    end

    def self.configure_webhooks
      Pay::Webhooks.configure do |events|
        events.subscribe "google_play.subscription", Pay::GooglePlay::Webhooks::Subscription.new
        events.subscribe "google_play.one_time_product", Pay::GooglePlay::Webhooks::OneTimeProduct.new
        events.subscribe "google_play.voided_purchase", Pay::GooglePlay::Webhooks::VoidedPurchase.new
      end
    end

    # Pub/Sub signs its requests with a Google token, made for the audience and the service account
    # that were set on the push subscription
    def self.verify_push_token!(token)
      require "googleauth/id_tokens"
      raise InvalidSignature, "Google Play notifications need a push audience and a push service account" if push_audience.blank? || push_service_account_email.blank?
      raise InvalidSignature, "The notification has no token" if token.blank?

      claims = ::Google::Auth::IDTokens.verify_oidc(token, aud: push_audience)
      trusted = claims["email"] == push_service_account_email && claims["email_verified"]
      raise InvalidSignature, "The notification was sent by another account" unless trusted
    rescue ::Google::Auth::IDTokens::VerificationError, ::Google::Auth::IDTokens::KeySourceError
      raise InvalidSignature, "Unable to verify the notification's token"
    end

    # Access tokens last an hour. They are kept in memory only, one for each service account, and each non-main
    # Ractor keeps its own.
    def self.access_token
      raise Error, "The Google Play Developer API needs a service account" if service_account.blank?

      tokens = (::Ractor.current == ::Ractor.main) ? (@access_tokens ||= Concurrent::Map.new) : (::Ractor.current[:pay_google_play_access_tokens] ||= Concurrent::Map.new)
      key = Digest::SHA256.hexdigest(service_account)
      token, expires_at = tokens[key]
      return token if token && expires_at.future?

      token = fetch_access_token
      tokens[key] = [token, 50.minutes.from_now]
      token
    end

    def self.fetch_access_token
      credentials = ::Google::Auth::ServiceAccountCredentials.make_creds(json_key_io: StringIO.new(service_account), scope: Client::SCOPE)
      credentials.fetch_access_token!.fetch("access_token")
    rescue ::Signet::AuthorizationError, ::Google::Auth::Error, JSON::ParserError, OpenSSL::PKey::PKeyError
      raise Error, "Unable to get an access token for the Google service account"
    end
    private_class_method :fetch_access_token

    def self.verify_package!(package_name)
      raise Error, "This purchase belongs to another app: #{package_name.inspect}" unless package_names.include?(package_name)
    end

    # Without a package name each app is asked in turn
    def self.each_package(package_name)
      return yield(package_name) if package_name

      package_names.each do |name|
        return yield(name)
      rescue NotFound
        next
      end
      raise NotFound, "Google Play doesn't know this purchase"
    end

    def self.time(timestamp)
      Time.iso8601(timestamp) if timestamp.present?
    end

    # Google's Money, like {"currencyCode" => "USD", "units" => "9", "nanos" => 990000000}, in the currency's subunit
    def self.to_subunit(money)
      return 0 unless money
      amount = money["units"].to_i + Rational(money["nanos"].to_i, 1_000_000_000)
      (amount * Pay::Currency.subunit_to_unit_for(money["currencyCode"])).round
    end
  end
end
