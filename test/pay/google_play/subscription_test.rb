require "test_helper"

class Pay::GooglePlay::SubscriptionTest < ActiveSupport::TestCase
  include GooglePlayHelpers

  setup do
    freeze_time
    setup_google_play
    @pay_customer = users(:none).set_payment_processor(:google_play)
    @account_id = @pay_customer.obfuscated_account_id
    stub_order
  end

  test "a purchase in the app becomes a subscription and a charge" do
    stub_purchase google_play_purchase
    subscription = @pay_customer.sync_subscription("token")

    assert_equal ["token", "pro:monthly", "active", "default"], [subscription.processor_id, subscription.processor_plan, subscription.status, subscription.name]
    assert_equal 1.month.from_now, subscription.current_period_end
    assert users(:none).payment_processor.subscribed?

    charge = subscription.charges.sole
    assert_equal [1099, 100, "usd", "GPA.1"], [charge.amount, charge.tax, charge.currency, charge.processor_id]
    assert_equal "Google Play", charge.charged_to
  end

  test "a new purchase is acknowledged, because Google refunds it otherwise" do
    stub_purchase google_play_purchase(acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING")
    acknowledged = stub_request(:post, "#{API}/purchases/subscriptions/pro/tokens/token:acknowledge").to_return(status: 204)

    @pay_customer.sync_subscription("token")
    assert_requested acknowledged
  end

  test "when acknowledging fails the subscription is saved and the error is raised, so the webhook tries again" do
    stub_purchase google_play_purchase(acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING")
    stub_request(:post, "#{API}/purchases/subscriptions/pro/tokens/token:acknowledge").to_return(status: 500)

    assert_raises(Pay::GooglePlay::Error) { sync }
    assert @pay_customer.subscribed?
  end

  test "a payment that is still pending doesn't give the plan and isn't acknowledged" do
    stub_purchase google_play_purchase("PENDING", acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING", item: {latestSuccessfulOrderId: nil, expiryTime: nil}, startTime: nil)

    subscription = sync
    assert subscription.incomplete?
    refute subscription.active?
    assert_empty subscription.charges
  end

  test "a purchase can't be used by another customer" do
    stub_purchase google_play_purchase
    other = users(:stripe).set_payment_processor(:google_play)

    assert_raises(Pay::GooglePlay::Error) { other.sync_subscription("token") }
    refute other.subscribed?
  end

  test "a purchase from outside the app belongs to the first customer who brings it" do
    stub_purchase google_play_purchase(externalAccountIdentifiers: nil)
    assert_nil sync
    assert @pay_customer.sync_subscription("token").active?

    other = users(:stripe).set_payment_processor(:google_play)
    assert_raises(Pay::GooglePlay::Error) { other.sync_subscription("token") }
  end

  test "test purchases are free, so they are refused unless they are allowed" do
    stub_purchase google_play_purchase(testPurchase: {})
    assert_nil @pay_customer.sync_subscription("token")

    Pay::GooglePlay.stubs(:accept_test_purchases).returns("true")
    assert @pay_customer.sync_subscription("token").active?
  end

  test "canceled, but paid until the end of the period" do
    stub_purchase google_play_purchase("CANCELED")
    subscription = sync

    assert subscription.active?
    assert subscription.on_grace_period?
    assert_equal 1.month.from_now, subscription.ends_at
  end

  test "the states where the customer keeps or loses the plan" do
    {"ACTIVE" => ["active", true], "IN_GRACE_PERIOD" => ["active", true], "ON_HOLD" => ["past_due", false], "PAUSED" => ["paused", false], "EXPIRED" => ["canceled", false]}.each do |state, (status, active)|
      expiry = (state == "EXPIRED") ? 1.hour.ago : 1.day.from_now
      stub_purchase google_play_purchase(state, item: {expiryTime: expiry.iso8601(3)}, pausedStateContext: ({autoResumeTime: 1.week.from_now.iso8601} if state == "PAUSED"))
      subscription = sync

      assert_equal [status, active], [subscription.status, subscription.active?], state
    end
    assert_equal 1.week.from_now, sync_state("PAUSED", pausedStateContext: {autoResumeTime: 1.week.from_now.iso8601}).pause_resumes_at
    assert_equal 1.hour.ago, sync_state("EXPIRED", item: {expiryTime: 1.hour.ago.iso8601(3)}).ends_at
    assert_nil sync_state("ACTIVE").ends_at
  end

  test "an unknown state doesn't give the plan" do
    refute sync_state("SOMETHING_NEW").active?
  end

  test "a free trial" do
    subscription = sync_state("ACTIVE", item: {offerPhase: {freeTrial: {}}, latestSuccessfulOrderId: nil})

    assert_equal "trialing", subscription.status
    assert subscription.on_trial?
  end

  test "a prepaid plan ends on its own" do
    subscription = sync_state("ACTIVE", item: {autoRenewingPlan: nil, prepaidPlan: {}})
    assert subscription.active?
    assert_equal 1.month.from_now, subscription.ends_at
  end

  test "a renewal adds a charge, and a payment is only asked for once" do
    subscription = sync_state("ACTIVE")
    sync_state("ACTIVE")
    assert_requested :get, "#{API}/orders/GPA.1", times: 1

    stub_order google_play_order("GPA.1..0")
    sync_state("ACTIVE", item: {latestSuccessfulOrderId: "GPA.1..0", expiryTime: 2.months.from_now.iso8601(3)})
    assert_equal %w[GPA.1 GPA.1..0], subscription.charges.order(:id).pluck(:processor_id)
    assert_equal 2.months.from_now, subscription.reload.current_period_end
  end

  test "changing plans replaces the purchase token and keeps the subscription" do
    subscription = sync_state("ACTIVE")
    stub_purchase google_play_purchase(linkedPurchaseToken: "token", item: {productId: "business"}), token: "token2"

    assert_no_difference "Pay::Subscription.count" do
      assert_equal subscription, sync("token2")
      stub_purchase google_play_purchase("EXPIRED", canceledStateContext: {replacementCancellation: {}})
      assert_nil sync("token")
    end
    assert_equal ["token2", "business:monthly", "active"], subscription.reload.values_at(:processor_id, :processor_plan, :status)
  end

  test "someone who subscribes again from the Play Store is recognized" do
    subscription = sync_state("ACTIVE", externalAccountIdentifiers: nil, outOfAppPurchaseContext: {expiredExternalAccountIdentifiers: {obfuscatedExternalAccountId: @account_id}})
    assert_equal @pay_customer, subscription.customer
  end

  test "cancel stops the renewals" do
    subscription = sync_state("ACTIVE")
    canceled = stub_request(:post, "#{API}/purchases/subscriptionsv2/tokens/token:cancel").with(body: {cancellationContext: {cancellationType: "USER_REQUESTED_STOP_RENEWALS"}}).to_return_json(body: {})
    stub_purchase google_play_purchase("CANCELED")
    subscription.cancel

    assert_requested canceled
    assert subscription.on_grace_period?
  end

  test "cancel_now! only ends the subscription when it's told how to refund" do
    subscription = sync_state("ACTIVE")
    assert_raises(Pay::NotSupportedError) { subscription.cancel_now! }

    revoked = stub_request(:post, "#{API}/purchases/subscriptionsv2/tokens/token:revoke").with(body: {revocationContext: {proratedRefund: {}}}).to_return_json(body: {})
    stub_purchase google_play_purchase("EXPIRED", item: {expiryTime: Time.current.iso8601(3)})
    subscription.cancel_now!(refund: :prorated)

    assert_requested revoked
    refute subscription.active?
  end

  test "deleting the account stops the renewals without a refund" do
    sync_state("ACTIVE")
    canceled = stub_request(:post, "#{API}/purchases/subscriptionsv2/tokens/token:cancel").to_return_json(body: {})
    users(:none).destroy!

    assert_requested canceled, times: 1
  end

  test "a refund" do
    charge = sync_state("ACTIVE").charges.sole
    assert_raises(Pay::NotSupportedError) { charge.refund!(100) }

    refunded = stub_request(:post, "#{API}/orders/GPA.1:refund?revoke=false").to_return(status: 204)
    charge.refund!
    assert_requested refunded
    assert charge.full_refund?
  end

  test "partial refunds that went through are counted" do
    charge = sync_state("ACTIVE").charges.sole
    events = [["PROCESSED_SUCCESSFULLY", "2"], ["PROCESSED_SUCCESSFULLY", "1"], ["PENDING", "4"]].map { |state, units| {state: state, refundDetails: {total: {currencyCode: "USD", units: units}}} }
    stub_order google_play_order(state: "PARTIALLY_REFUNDED", orderHistory: {partialRefundEvents: events})

    assert_equal 300, charge.sync!.amount_refunded
  end

  test "one-time products become charges and are acknowledged" do
    stub_request(:get, "#{API}/purchases/productsv2/tokens/product-token").to_return_json(body: {
      orderId: "GPA.9", obfuscatedExternalAccountId: @account_id, acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
      purchaseStateContext: {purchaseState: "PURCHASED"}, productLineItem: [{productId: "credits"}]
    })
    stub_order google_play_order("GPA.9", purchaseToken: "product-token", lineItems: [{productId: "credits"}])
    acknowledged = stub_request(:post, "#{API}/purchases/products/credits/tokens/product-token:acknowledge").to_return(status: 204)

    charge = @pay_customer.sync_product("product-token")
    assert_equal ["credits", nil], [charge.product_id, charge.subscription]
    assert_requested acknowledged
  end

  test "amounts follow the currency" do
    money = ->(currency, units, nanos = 0) { Pay::GooglePlay.to_subunit({"currencyCode" => currency, "units" => units, "nanos" => nanos}) }

    assert_equal [1999, 1500, 2990, 99, 0], [money["USD", "19", 990_000_000], money["JPY", "1500"], money["KWD", "2", 990_000_000], money["EUR", nil, 990_000_000], Pay::GooglePlay.to_subunit(nil)]
  end

  test "purchases of other apps are refused" do
    assert_raises(Pay::GooglePlay::Error) { Pay::GooglePlay::Subscription.sync("token", package_name: "com.example.other") }
  end

  test "an unknown purchase raises, with Google's explanation" do
    stub_request(:get, "#{API}/purchases/subscriptionsv2/tokens/token").to_return_json(status: 400, body: {error: {message: "Invalid Value"}})
    error = assert_raises(Pay::GooglePlay::Error) { sync }
    assert_equal "Google Play Developer API responded with 400: Invalid Value", error.message

    stub_request(:get, "#{API}/purchases/subscriptionsv2/tokens/token").to_return(status: 410)
    assert_raises(Pay::GooglePlay::NotFound) { sync }
  end

  test "the page where the customer manages the subscription" do
    assert_equal "https://play.google.com/store/account/subscriptions?package=com.example.app&sku=pro", sync_state("ACTIVE").portal_url
  end

  private

  def sync(token = "token")
    Pay::GooglePlay::Subscription.sync(token, package_name: PACKAGE_NAME)
  end

  def sync_state(state, **options)
    stub_purchase google_play_purchase(state, **options)
    sync
  end
end
