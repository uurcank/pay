require "test_helper"

class Pay::Webhooks::AppStoreControllerTest < EngineIntegrationTest
  include AppStoreHelpers

  setup do
    setup_app_store
    @pay_customer = users(:none).set_payment_processor(:app_store)
  end

  test "a notification from Apple is recorded" do
    signed = app_store_notification("SUBSCRIBED", transaction: app_store_transaction(appAccountToken: @pay_customer.app_account_token))

    perform_enqueued_jobs { notify(signed) }

    assert_response :success
    assert @pay_customer.subscribed?(processor_plan: "pro.monthly")
    assert_equal 1, @pay_customer.charges.count
    assert_empty Pay::Webhook.all
  end

  test "notifications without a purchase are accepted" do
    perform_enqueued_jobs { notify(app_store_notification("TEST", transaction: nil, renewal: nil)) }
    assert_response :success
  end

  test "refuses what Apple didn't sign" do
    assert_no_difference "Pay::Webhook.count" do
      notify AppStoreHelpers::Authority.new.sign({notificationType: "SUBSCRIBED", data: {bundleId: BUNDLE_ID, environment: "Production"}})
      assert_response :bad_request

      notify nil
      assert_response :bad_request

      ["", "[]", "null", "{", '"text"'].each do |body|
        post webhooks_app_store_path, params: body, headers: {"Content-Type" => "text/plain"}
        assert_response :bad_request
      end
    end
  end

  test "refuses a transaction inside a notification when Apple didn't sign it" do
    forged = AppStoreHelpers::Authority.new.sign(app_store_transaction)
    notify app_store_notification("SUBSCRIBED", data: {signedTransactionInfo: forged})
    assert_response :bad_request
  end

  test "refuses notifications of other apps and of the sandbox" do
    notify app_store_notification("SUBSCRIBED", data: {bundleId: "com.example.other"})
    assert_response :bad_request

    notify app_store_notification("SUBSCRIBED", data: {environment: "Sandbox"})
    assert_response :bad_request
  end

  private

  def notify(signed_payload)
    post webhooks_app_store_path, params: {signedPayload: signed_payload}, as: :json
  end
end
