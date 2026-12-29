module Pay
  module Webhooks
    class AppStoreController < BaseController
      private

      # The notification is one string signed by Apple. Nothing outside it is used.
      def verified_event
        signed_payload = JSON.parse(request.raw_post)["signedPayload"]
        Pay::AppStore.decode_notification(signed_payload)
      rescue JSON::ParserError, TypeError, NoMethodError
        raise Pay::AppStore::Error, "Not an App Store notification"
      end

      # DID_RENEW is instrumented as "app_store.did_renew"
      def event_type(event)
        event["notificationType"].to_s.downcase
      end
    end
  end
end
