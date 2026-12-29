require "test_helper"

class Pay::Shopify::SubscriptionTest < ActiveSupport::TestCase
  setup do
    @pay_customer = users(:none).set_payment_processor(:shopify)
    @subscription = @pay_customer.subscribe
  end

  test "cancel keeps the plan until the end of the month, or of the trial" do
    freeze_time
    @subscription.cancel
    assert_equal Time.current.end_of_month.to_i, @subscription.ends_at.to_i

    trial = @pay_customer.subscribe(name: "trial", trial_period_days: 7)
    trial.cancel
    assert_equal 7.days.from_now, trial.ends_at
  end

  test "cancel_now!" do
    @subscription.cancel_now!
    refute @subscription.active?
    refute @pay_customer.subscribed?
  end

  test "resume" do
    @subscription.cancel
    @subscription.resume
    assert_nil @subscription.ends_at

    assert_raises(Pay::Shopify::Error) { @subscription.resume }
  end

  test "pause" do
    @subscription.pause
    assert @subscription.paused?
    refute @subscription.active?
  end

  test "swap and change_quantity" do
    @subscription.swap("business")
    @subscription.change_quantity(3)
    assert_equal ["business", 3], [@subscription.processor_plan, @subscription.quantity]
  end

  test "deleting the owner ends the subscription" do
    users(:none).destroy!
    assert_equal "canceled", @subscription.reload.status
  end
end
