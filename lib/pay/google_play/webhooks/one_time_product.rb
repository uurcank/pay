module Pay
  module GooglePlay
    module Webhooks
      class OneTimeProduct
        def call(event)
          Pay::GooglePlay::Charge.sync_product(event.dig("oneTimeProductNotification", "purchaseToken"), package_name: event["packageName"])
        end
      end
    end
  end
end
