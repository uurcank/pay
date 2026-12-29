module Pay
  # In-app purchases sold through Apple's App Store
  module AppStore
    class Error < Pay::Error
    end

    # The data wasn't signed by Apple, or was signed for an app or environment this app doesn't accept
    class InvalidSignature < Error
    end

    class NotFound < Error
    end

    autoload :Client, "pay/app_store/client"
    autoload :SignedData, "pay/app_store/signed_data"

    module Webhooks
      autoload :Notification, "pay/app_store/webhooks/notification"
    end

    SUBSCRIPTION_TYPE = "Auto-Renewable Subscription"

    # What the status of a subscription would be, going by a transaction alone
    ACTIVE, EXPIRED, BILLING_RETRY, GRACE_PERIOD, REVOKED = 1, 2, 3, 4, 5

    extend Env

    credential :issuer_id, :key_id, :private_key, :bundle_id, :accept_sandbox

    def self.enabled?
      Pay.enabled_processors.include?(:app_store) && !!defined?(::JWT)
    end

    # ENV can't hold line breaks everywhere, so a key with escaped ones works too
    def self.private_key
      super&.gsub("\\n", "\n")
    end

    # The apps whose purchases are accepted: one bundle ID, a list, or a comma separated string
    def self.bundle_ids
      Array(bundle_id).flat_map { |id| id.to_s.split(",") }.map(&:strip).reject(&:empty?)
    end

    # Sandbox purchases are free. TestFlight and App Review make them, and so can any sandbox tester of the app.
    def self.accept_sandbox?
      value = accept_sandbox
      value.nil? ? !Rails.env.production? : ActiveModel::Type::Boolean.new.cast(value)
    end

    # Whether the App Store Server API can be called. Notifications and signed transactions work without it.
    def self.api_configured?
      [issuer_id, key_id, private_key].all?(&:present?)
    end

    def self.configure_webhooks
      Pay::Webhooks.configure do |events|
        # Every notification about a purchase carries its current state, so they are all handled the same way
        events.subscribe "app_store.", Pay::AppStore::Webhooks::Notification.new
      end
    end

    # Verifies a server notification and returns it with its transaction and renewal info decoded
    def self.decode_notification(signed_payload)
      event = SignedData.decode(signed_payload)
      data = event["data"]
      return event unless data

      verify_app!(data)
      signed_transaction, signed_renewal = data.delete("signedTransactionInfo"), data.delete("signedRenewalInfo")
      data["transaction"] = decode_transaction(signed_transaction) if signed_transaction
      data["renewal"] = SignedData.decode(signed_renewal) if signed_renewal
      event
    end

    # Verifies a transaction, from the App Store or from the app on the customer's device
    def self.decode_transaction(signed_transaction)
      SignedData.decode(signed_transaction).tap { |transaction| verify_app!(transaction) }
    end

    # The current state of a subscription, from the App Store Server API
    def self.retrieve_subscription(original_transaction_id, bundle_id: nil)
      each_app(bundle_id) do |client|
        item = client.subscription_statuses(original_transaction_id).fetch("data", [])
          .flat_map { |group| group.fetch("lastTransactions", []) }
          .find { |transaction| transaction["originalTransactionId"] == original_transaction_id.to_s }
        next unless item

        {
          "status" => item["status"],
          "transaction" => decode_transaction(item["signedTransactionInfo"]),
          "renewal" => (SignedData.decode(item["signedRenewalInfo"]) if item["signedRenewalInfo"])
        }.compact
      end
    end

    def self.retrieve_transaction(transaction_id, bundle_id: nil)
      each_app(bundle_id) do |client|
        decode_transaction(client.transaction(transaction_id).fetch("signedTransactionInfo"))
      end
    end

    def self.time(milliseconds)
      Time.at(milliseconds.to_i / 1000.0).utc if milliseconds.present?
    end

    # A request is made on behalf of one app, so without a bundle ID each app is asked in turn
    def self.each_app(bundle_id)
      (bundle_id ? [bundle_id] : bundle_ids).each do |id|
        found = yield Client.new(bundle_id: id)
        return found if found
      rescue NotFound
        next
      end
      raise NotFound, "The App Store doesn't know this purchase"
    end
    private_class_method :each_app

    def self.verify_app!(data)
      raise InvalidSignature, "This purchase belongs to another app: #{data["bundleId"].inspect}" unless bundle_ids.include?(data["bundleId"])

      case data["environment"]
      when "Production"
        true
      when "Sandbox"
        raise InvalidSignature, "Sandbox purchases aren't accepted" unless accept_sandbox?
      else
        raise InvalidSignature, "Unknown App Store environment: #{data["environment"].inspect}"
      end
    end
    private_class_method :verify_app!
  end
end
