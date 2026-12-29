require "test_helper"

class Pay::SubscriptionWithoutTypeTest < ActiveSupport::TestCase
  test "a row without a type knows whether it's active" do
    subscription = Pay::Subscription.create!(customer: pay_customers(:fake), name: "default", processor_id: "1", processor_plan: "pro", status: "active")
    assert_nil subscription.type
    assert subscription.active?

    subscription.update!(status: "paused")
    refute subscription.active?
    assert subscription.paused?
  end
end
