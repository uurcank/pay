require "test_helper"
require "googleauth/id_tokens"

class Pay::Webhooks::GooglePlayControllerTest < EngineIntegrationTest
  include GooglePlayHelpers

  setup do
    setup_google_play push_audience: "https://example.org/pay/webhooks/google_play", push_service_account_email: "push@example.org"
    ::Google::Auth::IDTokens.stubs(:verify_oidc).with("valid", aud: "https://example.org/pay/webhooks/google_play").returns({"email" => "push@example.org", "email_verified" => true})
    @pay_customer = users(:none).set_payment_processor(:google_play)
    @account_id = @pay_customer.obfuscated_account_id
    stub_order
  end

  test "a subscription notification is recorded with the state Google has" do
    stub_purchase google_play_purchase
    perform_enqueued_jobs { notify(subscriptionNotification: {notificationType: 4, purchaseToken: "token"}) }

    assert_response :success
    assert @pay_customer.subscribed?(processor_plan: "pro:monthly")
    assert_empty Pay::Webhook.all
  end

  test "a voided purchase is a refund" do
    stub_purchase google_play_purchase
    @pay_customer.sync_subscription("token")

    stub_order google_play_order(state: "REFUNDED")
    stub_purchase google_play_purchase("EXPIRED", item: {expiryTime: 1.minute.ago.iso8601(3)})
    perform_enqueued_jobs { notify(voidedPurchaseNotification: {purchaseToken: "token", orderId: "GPA.1", productType: 1, refundType: 1}) }

    assert @pay_customer.charges.sole.full_refund?
    refute @pay_customer.subscribed?
  end

  test "test notifications and new kinds are accepted and ignored" do
    assert_no_difference "Pay::Webhook.count" do
      notify(testNotification: {version: "1.0"})
      assert_response :success
      notify(somethingNew: {})
      assert_response :success
    end
  end

  test "refuses requests without a token, with a wrong one, or from another account" do
    notify({testNotification: {}}, token: nil)
    assert_response :bad_request

    ::Google::Auth::IDTokens.stubs(:verify_oidc).raises(::Google::Auth::IDTokens::SignatureError)
    notify({testNotification: {}}, token: "forged")
    assert_response :bad_request

    ::Google::Auth::IDTokens.stubs(:verify_oidc).returns({"email" => "someone@example.org", "email_verified" => true})
    notify({testNotification: {}}, token: "other")
    assert_response :bad_request
  end

  test "refuses everything until the audience and the account are set" do
    Pay::GooglePlay.stubs(:push_audience).returns(nil)
    notify(testNotification: {})
    assert_response :bad_request
  end

  test "refuses other apps and requests that aren't notifications" do
    notify({testNotification: {}}, package_name: "com.example.other")
    assert_response :bad_request

    ["", "[]", "{}", '{"message":{}}', '{"message":{"data":"???"}}', {message: {data: Base64.strict_encode64("[1]")}}.to_json].each do |body|
      post webhooks_google_play_path, params: body, headers: {"Content-Type" => "text/plain", "Authorization" => "Bearer valid"}
      assert_response :bad_request, body
    end
  end

  private

  def notify(notification = {}, token: "valid", package_name: PACKAGE_NAME, **rest)
    data = {version: "1.0", packageName: package_name, eventTimeMillis: "1503349566168"}.merge(notification, rest)
    headers = token ? {"Authorization" => "Bearer #{token}"} : {}
    post webhooks_google_play_path, params: {message: {data: Base64.strict_encode64(data.to_json), messageId: "1"}, subscription: "projects/x/subscriptions/y"}, headers: headers, as: :json
  end
end
