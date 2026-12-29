module Pay
  module GooglePlay
    module Webhooks
      # Notifications only say that something changed, so the subscription is read from Google
      class Subscription
        def call(event)
          Pay::GooglePlay::Subscription.sync(event.dig("subscriptionNotification", "purchaseToken"), package_name: event["packageName"])
        end
      end
    end
  end
end
