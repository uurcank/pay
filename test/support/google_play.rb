module GooglePlayHelpers
  PACKAGE_NAME = "com.example.app"
  API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/#{PACKAGE_NAME}"

  def setup_google_play(**credentials)
    {package_name: PACKAGE_NAME, accept_test_purchases: "false", access_token: "google-token"}.merge(credentials).each { |name, value| Pay::GooglePlay.stubs(name).returns(value) }
  end

  def google_play_purchase(state = "ACTIVE", item: {}, **attributes)
    {
      "kind" => "androidpublisher#subscriptionPurchaseV2",
      "startTime" => Time.current.iso8601,
      "subscriptionState" => "SUBSCRIPTION_STATE_#{state}",
      "acknowledgementState" => "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED",
      "externalAccountIdentifiers" => {"obfuscatedExternalAccountId" => @account_id},
      "lineItems" => [{
        "productId" => "pro",
        "expiryTime" => 1.month.from_now.iso8601(3),
        "autoRenewingPlan" => {"autoRenewEnabled" => true},
        "offerDetails" => {"basePlanId" => "monthly"},
        "offerPhase" => {"basePrice" => {}},
        "latestSuccessfulOrderId" => "GPA.1"
      }.merge(item.deep_stringify_keys).compact]
    }.merge(attributes.deep_stringify_keys).compact
  end

  def google_play_order(id = "GPA.1", **attributes)
    {
      "orderId" => id,
      "purchaseToken" => "token",
      "state" => "PROCESSED",
      "createTime" => Time.current.iso8601,
      "lineItems" => [{"productId" => "pro"}],
      "total" => {"currencyCode" => "USD", "units" => "10", "nanos" => 990_000_000},
      "tax" => {"currencyCode" => "USD", "units" => "1"}
    }.merge(attributes.deep_stringify_keys)
  end

  def stub_purchase(purchase, token: "token")
    stub_request(:get, "#{API}/purchases/subscriptionsv2/tokens/#{token}").with(headers: {"Authorization" => "Bearer google-token"}).to_return_json(body: purchase)
  end

  def stub_order(order = google_play_order)
    stub_request(:get, "#{API}/orders/#{order["orderId"]}").to_return_json(body: order)
  end
end
