module Pay
  module Webhooks
    # Real-time developer notifications, pushed by Cloud Pub/Sub
    class GooglePlayController < BaseController
      # The name of each notification in the message, and the event type it's instrumented with
      TYPES = Pay.make_shareable({
        "subscriptionNotification" => "subscription",
        "oneTimeProductNotification" => "one_time_product",
        "voidedPurchaseNotification" => "voided_purchase",
        "pendingRefundReviewNotification" => "pending_refund_review",
        "testNotification" => "test"
      })

      private

      def verified_event
        Pay::GooglePlay.verify_push_token!(request.headers["Authorization"].to_s[/\ABearer (.+)\z/, 1])

        event = JSON.parse(Base64.strict_decode64(JSON.parse(request.raw_post).fetch("message").fetch("data")))
        Pay::GooglePlay.verify_package!(event["packageName"])
        event
      rescue JSON::ParserError, KeyError, ArgumentError, TypeError, NoMethodError
        raise Pay::GooglePlay::Error, "Not a Google Play notification"
      end

      def event_type(event)
        TYPES.find { |key, _| event.key?(key) }&.last
      end
    end
  end
end
