require "test_helper"

class Pay::AppStore::SubscriptionTest < ActiveSupport::TestCase
  include AppStoreHelpers

  setup do
    freeze_time
    setup_app_store
    @pay_customer = users(:none).set_payment_processor(:app_store)
    @token = @pay_customer.app_account_token
  end

  test "a purchase in the app becomes a subscription and a charge" do
    subscription = @pay_customer.sync_transaction(app_store_sign(transaction))

    assert_equal "2000000000000001", subscription.processor_id
    assert_equal "pro.monthly", subscription.processor_plan
    assert_equal "default", subscription.name
    assert subscription.active?
    assert_equal 1.month.from_now, subscription.current_period_end
    assert users(:none).payment_processor.subscribed?

    charge = subscription.charges.sole
    assert_equal [999, "usd", "2000000000000001"], [charge.amount, charge.currency, charge.processor_id]
    assert_equal "App Store", charge.charged_to
  end

  test "the same purchase twice is recorded once" do
    assert_difference -> { Pay::Subscription.count } => 1, -> { Pay::Charge.count } => 1 do
      2.times { @pay_customer.sync_transaction(app_store_sign(transaction)) }
    end
  end

  test "asks Apple for the status when it can" do
    Pay::AppStore.stubs(:api_configured?).returns(true)
    Pay::AppStore.expects(:retrieve_subscription).with("2000000000000001", bundle_id: BUNDLE_ID).returns(state(renewal: {autoRenewStatus: 0}))

    assert @pay_customer.sync_transaction(app_store_sign(transaction)).on_grace_period?
  end

  test "a purchase can't be used by another customer" do
    other = users(:stripe).set_payment_processor(:app_store)
    other.app_account_token

    assert_no_difference "Pay::Subscription.count" do
      assert_raises(Pay::AppStore::Error) { other.sync_transaction(app_store_sign(transaction)) }
    end
  end

  test "an old purchase doesn't give a customer the subscription that now belongs to someone else" do
    other = users(:stripe).set_payment_processor(:app_store)
    Pay::AppStore.stubs(:api_configured?).returns(true)
    Pay::AppStore.stubs(:retrieve_subscription).returns(state(transaction: {appAccountToken: other.app_account_token}))

    assert_raises(Pay::AppStore::Error) { @pay_customer.sync_transaction(app_store_sign(transaction)) }
    refute @pay_customer.subscribed?
  end

  test "a purchase from outside the app belongs to the first customer who brings it" do
    signed = app_store_sign(transaction(appAccountToken: nil))
    assert @pay_customer.sync_transaction(signed).active?
    assert @pay_customer.sync_transaction(signed).active?

    other = users(:stripe).set_payment_processor(:app_store)
    assert_raises(Pay::AppStore::Error) { other.sync_transaction(signed) }
  end

  test "the token is compared without looking at the case" do
    assert @pay_customer.sync_transaction(app_store_sign(transaction(appAccountToken: @token.upcase)))
    assert sync(transaction: {appAccountToken: @token.upcase})
  end

  test "nothing is recorded for unknown customers" do
    assert_no_difference "Pay::Subscription.count" do
      assert_nil sync(transaction: {appAccountToken: SecureRandom.uuid})
      assert_nil sync(transaction: {appAccountToken: nil})
    end
  end

  test "a renewal moves the period and adds a charge" do
    subscription = @pay_customer.sync_transaction(app_store_sign(transaction))
    travel_to 1.month.from_now
    renewed = transaction(transactionId: "2000000000000002", originalPurchaseDate: milliseconds(1.month.ago))
    notify "DID_RENEW", transaction: renewed

    assert_equal 1.month.from_now, subscription.reload.current_period_end
    assert_equal %w[2000000000000001 2000000000000002], subscription.charges.order(:created_at).pluck(:processor_id)
  end

  test "turning off auto-renew keeps the plan until the end of the period" do
    subscription = sync
    travel 1.day
    notify "DID_CHANGE_RENEWAL_STATUS", transaction: transaction(purchaseDate: milliseconds(1.day.ago), expiresDate: milliseconds(29.days.from_now)), renewal: app_store_renewal(autoRenewStatus: 0)

    assert_equal 29.days.from_now, subscription.reload.ends_at
    assert subscription.active?
    assert subscription.on_grace_period?

    travel 30.days
    refute subscription.active?
  end

  test "turning auto-renew back on" do
    subscription = sync(renewal: {autoRenewStatus: 0})
    travel 1.minute
    sync(transaction: {purchaseDate: milliseconds(1.minute.ago)})

    assert_nil subscription.reload.ends_at
  end

  test "restoring a purchase without the status keeps what is known about the renewal" do
    subscription = sync(renewal: {autoRenewStatus: 0})
    @pay_customer.sync_transaction(app_store_sign(transaction))

    assert_equal 1.month.from_now, subscription.reload.ends_at
  end

  test "expired" do
    subscription = sync
    travel 32.days
    sync(status: 2, transaction: {purchaseDate: milliseconds(32.days.ago), expiresDate: milliseconds(1.day.ago)}, renewal: {autoRenewStatus: 0})

    subscription.reload
    assert_equal ["canceled", 1.day.ago], [subscription.status, subscription.ends_at]
    refute subscription.active?
    refute @pay_customer.subscribed?
  end

  test "an expired transaction from a device doesn't give the plan" do
    old = transaction(purchaseDate: milliseconds(2.months.ago), expiresDate: milliseconds(1.month.ago))
    refute @pay_customer.sync_transaction(app_store_sign(old)).active?
  end

  test "billing problems: the plan stays during the grace period and stops during the retry period" do
    subscription = sync
    travel 31.days
    late = {purchaseDate: milliseconds(31.days.ago), expiresDate: milliseconds(1.hour.ago)}
    sync(status: 4, transaction: late, renewal: {gracePeriodExpiresDate: milliseconds(16.days.from_now), isInBillingRetryPeriod: true})
    assert subscription.reload.active?
    assert_equal 16.days.from_now, subscription.current_period_end

    travel 17.days
    late = {purchaseDate: milliseconds(48.days.ago), expiresDate: milliseconds(17.days.ago)}
    sync(status: 3, transaction: late, renewal: {isInBillingRetryPeriod: true})
    assert subscription.reload.past_due?
    refute subscription.active?
  end

  test "a free trial" do
    subscription = @pay_customer.sync_transaction(app_store_sign(transaction(offerDiscountType: "FREE_TRIAL", price: 0)))

    assert_equal "trialing", subscription.status
    assert subscription.on_trial?
    assert subscription.active?
    assert_empty subscription.charges
  end

  test "an upgrade takes effect right away, a downgrade at the renewal" do
    subscription = sync
    travel 1.minute
    sync(transaction: {transactionId: "2", productId: "business.monthly"}, renewal: {autoRenewProductId: "pro.monthly"})

    assert_equal ["business.monthly", "pro.monthly"], [subscription.reload.processor_plan, subscription.next_plan]
  end

  test "older news doesn't overwrite newer news" do
    subscription = sync(renewal: {autoRenewStatus: 0, signedDate: milliseconds(Time.current)})
    sync(transaction: {signedDate: milliseconds(1.hour.ago)}, renewal: {signedDate: milliseconds(1.hour.ago)})

    assert subscription.reload.canceled?
  end

  test "a refund of an earlier period leaves the running one alone" do
    first = transaction(purchaseDate: milliseconds(1.month.ago), expiresDate: milliseconds(Time.current), signedDate: milliseconds(1.month.ago))
    @pay_customer.sync_transaction(app_store_sign(first))
    subscription = sync(transaction: {transactionId: "2"})

    travel 1.hour
    notify "REFUND", status: 1, transaction: first.merge("revocationDate" => milliseconds(Time.current), "revocationType" => "REFUND_FULL", "signedDate" => milliseconds(Time.current))

    assert subscription.reload.active?
    assert @pay_customer.charges.find_by(processor_id: "2000000000000001").full_refund?
  end

  test "a refund of the running period ends the plan" do
    subscription = @pay_customer.sync_transaction(app_store_sign(transaction))
    bought_at = Time.current
    travel 1.day
    refund = {purchaseDate: milliseconds(bought_at), revocationDate: milliseconds(Time.current), revocationType: "REFUND_PRORATED", revocationPercentage: 67932}
    notify "REFUND", status: 5, transaction: transaction(**refund)

    refute subscription.reload.active?
    assert_equal 679, subscription.charges.sole.amount_refunded

    travel 1.day
    notify "REFUND_REVERSED", transaction: transaction(purchaseDate: milliseconds(bought_at))
    assert subscription.reload.active?
    assert_equal 0, subscription.charges.sole.amount_refunded
  end

  test "losing family sharing isn't a refund" do
    subscription = @pay_customer.sync_transaction(app_store_sign(transaction))
    travel 1.minute
    notify "REVOKE", status: 5, transaction: transaction(purchaseDate: milliseconds(1.minute.ago), revocationDate: milliseconds(Time.current), revocationType: "FAMILY_REVOKE")

    refute subscription.reload.active?
    refute subscription.charges.sole.refunded?
  end

  test "the subscription moves along when someone subscribes again from another account" do
    subscription = sync
    other = users(:stripe).set_payment_processor(:app_store)
    travel 1.minute
    sync(transaction: {transactionId: "2", appAccountToken: other.app_account_token})

    assert_equal other.id, subscription.reload.customer_id
    refute @pay_customer.subscribed?
    assert other.subscribed?
  end

  test "one-time purchases become charges" do
    charge = @pay_customer.sync_transaction(app_store_sign(transaction(type: "Consumable", productId: "credits.100", price: 4990, quantity: 2, expiresDate: nil)))

    assert_instance_of Pay::AppStore::Charge, charge
    assert_equal [499, "credits.100", nil], [charge.amount, charge.product_id, charge.subscription]
    assert_empty @pay_customer.subscriptions
  end

  test "amounts follow the currency, and each seat counts" do
    amounts = [["JPY", 1_500_000, 1500], ["KWD", 2_990, 2990], ["EUR", 9_990, 999]].map do |currency, price, _|
      Pay::AppStore::Charge.amount_for(transaction(currency: currency, price: price))
    end
    assert_equal [1500, 2990, 999], amounts
    assert_equal 2997, Pay::AppStore::Charge.amount_for(transaction(quantity: 3))
  end

  test "subscriptions whose renewal wasn't heard of can be found" do
    subscription = sync
    assert_empty Pay::AppStore::Subscription.renewal_overdue

    travel 32.days
    assert_equal [subscription], Pay::AppStore::Subscription.renewal_overdue.to_a
  end

  test "sync! asks Apple" do
    subscription = sync
    travel 1.minute
    Pay::AppStore.expects(:retrieve_subscription).with("2000000000000001", bundle_id: BUNDLE_ID).returns(state(status: 5, transaction: {revocationDate: milliseconds(Time.current)}))

    refute subscription.sync!.active?
  end

  test "the server can't do what only the customer can" do
    subscription = sync
    [-> { subscription.cancel }, -> { subscription.cancel_now! }, -> { subscription.pause }, -> { subscription.resume }, -> { subscription.swap("x") },
      -> { subscription.change_quantity(2) }, -> { @pay_customer.charge(100) }, -> { @pay_customer.subscribe }].each do |call|
      assert_raises(Pay::NotSupportedError, &call)
    end
  end

  test "deleting the account works while the subscription runs" do
    sync
    assert_nothing_raised { users(:none).destroy! }
  end

  private

  def transaction(**attributes)
    app_store_transaction(appAccountToken: @token, **attributes)
  end

  def state(status: 1, transaction: {}, renewal: {})
    {"status" => status, "transaction" => transaction(**transaction), "renewal" => app_store_renewal(**renewal)}
  end

  def sync(**options)
    Pay::AppStore::Subscription.sync("2000000000000001", object: state(**options))
  end

  def notify(type, transaction:, status: 1, renewal: app_store_renewal)
    event = Pay::AppStore.decode_notification(app_store_notification(type, status: status, transaction: transaction, renewal: renewal))
    Pay::AppStore::Webhooks::Notification.new.call(event)
  end
end
