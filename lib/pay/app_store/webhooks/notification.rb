module Pay
  module AppStore
    module Webhooks
      # Handles App Store Server Notifications (version 2), already verified and decoded by the webhook controller
      class Notification
        # These can be about an earlier period of a subscription that is still running
        REFUNDS = Pay.make_shareable(%w[REFUND REFUND_REVERSED])

        def call(event)
          data = event["data"] || {}
          return unless (transaction = data["transaction"])

          subscription = sync_subscription(event, data) if transaction["type"] == SUBSCRIPTION_TYPE
          Pay::AppStore::Charge.sync(transaction["transactionId"], object: transaction, subscription: subscription)
        end

        private

        def sync_subscription(event, data)
          transaction = data["transaction"]
          object = data.slice("status", "transaction", "renewal")
          object = nil if REFUNDS.include?(event["notificationType"]) && Pay::AppStore.api_configured?

          Pay::AppStore::Subscription.sync(transaction["originalTransactionId"], object: object, bundle_id: transaction["bundleId"])
        end
      end
    end
  end
end
