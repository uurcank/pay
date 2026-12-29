module Pay
  module GooglePlay
    module Webhooks
      # A purchase was refunded, charged back or taken away
      class VoidedPurchase
        SUBSCRIPTION = 1

        def call(event)
          voided = event["voidedPurchaseNotification"]
          Pay::GooglePlay::Charge.sync(voided["orderId"], package_name: event["packageName"])
          return unless voided["productType"] == SUBSCRIPTION

          Pay::GooglePlay::Subscription.sync(voided["purchaseToken"], package_name: event["packageName"])
        end
      end
    end
  end
end
