require "test_helper"

class Pay::AppStore::ClientTest < ActiveSupport::TestCase
  include AppStoreHelpers

  PRODUCTION = "https://api.storekit.apple.com/inApps/v1/subscriptions/2000000000000001"
  SANDBOX = "https://api.storekit-sandbox.apple.com/inApps/v1/subscriptions/2000000000000001"

  setup do
    @key = OpenSSL::PKey::EC.generate("prime256v1")
    setup_app_store issuer_id: "issuer", key_id: "key", private_key: @key.to_pem
  end

  test "signs requests with the key from App Store Connect" do
    request = stub_request(:get, PRODUCTION).with { |request|
      claims, header = JWT.decode(request.headers["Authorization"].delete_prefix("Bearer "), @key, true, algorithm: "ES256")
      header["kid"] == "key" && claims["iss"] == "issuer" && claims["bid"] == BUNDLE_ID && claims["aud"] == "appstoreconnect-v1"
    }.to_return_json(body: {data: []})

    Pay::AppStore::Client.new(bundle_id: BUNDLE_ID).subscription_statuses("2000000000000001")
    assert_requested request
  end

  test "retrieves the subscription that was asked for" do
    other = app_store_transaction(originalTransactionId: "2")
    stub_request(:get, PRODUCTION).to_return_json(body: statuses(other, app_store_transaction))

    state = Pay::AppStore.retrieve_subscription("2000000000000001")
    assert_equal 1, state["status"]
    assert_equal "2000000000000001", state.dig("transaction", "originalTransactionId")
    assert_equal 1, state.dig("renewal", "autoRenewStatus")
  end

  test "asks the sandbox only when sandbox purchases are allowed" do
    stub_request(:get, PRODUCTION).to_return_json(status: 404, body: {errorCode: 4040010, errorMessage: "Transaction id not found."})
    sandbox = stub_request(:get, SANDBOX).to_return_json(body: statuses(app_store_transaction(environment: "Sandbox")))

    assert_raises(Pay::AppStore::NotFound) { Pay::AppStore.retrieve_subscription("2000000000000001") }
    assert_not_requested sandbox

    Pay::AppStore.stubs(:accept_sandbox).returns("true")
    assert_equal "Sandbox", Pay::AppStore.retrieve_subscription("2000000000000001").dig("transaction", "environment")
  end

  test "asks for each app until one knows the purchase" do
    Pay::AppStore.stubs(:bundle_id).returns("com.example.first,#{BUNDLE_ID}")
    stub_request(:get, PRODUCTION).to_return(
      {status: 404, body: "{}"},
      {status: 200, body: statuses(app_store_transaction).to_json}
    )

    assert_equal BUNDLE_ID, Pay::AppStore.retrieve_subscription("2000000000000001").dig("transaction", "bundleId")
  end

  test "errors carry Apple's explanation" do
    stub_request(:get, PRODUCTION).to_return_json(status: 429, body: {errorCode: 4290000, errorMessage: "Rate limit exceeded."})
    error = assert_raises(Pay::AppStore::Error) { Pay::AppStore.retrieve_subscription("2000000000000001") }
    assert_equal "App Store Server API responded with 429: 4290000 Rate limit exceeded.", error.message

    stub_request(:get, PRODUCTION).to_return(status: 502, body: "<html>")
    error = assert_raises(Pay::AppStore::Error) { Pay::AppStore.retrieve_subscription("2000000000000001") }
    assert_equal "App Store Server API responded with 502", error.message

    stub_request(:get, PRODUCTION).to_timeout
    assert_raises(Pay::AppStore::Error) { Pay::AppStore.retrieve_subscription("2000000000000001") }
  end

  test "needs the credentials" do
    Pay::AppStore.stubs(:key_id).returns(nil)
    assert_raises(Pay::AppStore::Error) { Pay::AppStore.retrieve_subscription("2000000000000001") }
  end

  private

  def statuses(*transactions)
    {data: [{subscriptionGroupIdentifier: "1", lastTransactions: transactions.map { |transaction|
      {
        originalTransactionId: transaction["originalTransactionId"],
        status: 1,
        signedTransactionInfo: app_store_sign(transaction),
        signedRenewalInfo: app_store_sign(app_store_renewal)
      }
    }}]}
  end
end
