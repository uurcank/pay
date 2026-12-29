require "test_helper"

class Pay::Shopify::CustomerTest < ActiveSupport::TestCase
  setup { @pay_customer = users(:none).set_payment_processor(:shopify) }

  test "is a Shopify customer" do
    assert_instance_of Pay::Shopify::Customer, @pay_customer
    assert @pay_customer.shopify?
    assert_equal [@pay_customer], Pay::Customer.shopify.to_a
  end

  test "generates a processor_id" do
    assert_nil @pay_customer.processor_id
    assert_equal @pay_customer, @pay_customer.api_record
    assert_not_nil @pay_customer.processor_id
  end

  test "remembers the Shopify account" do
    @pay_customer.update!(shopify_account: "store.myshopify.com")
    assert_equal "store.myshopify.com", @pay_customer.reload.shopify_account
  end

  test "charge" do
    assert_difference("Pay::Charge.count") { @pay_customer.charge(10_00) }
    assert Pay::Charge.last.shopify?

    Pay::Charge.last.refund!(5_00)
    assert Pay::Charge.last.partial_refund?
  end

  test "subscribe" do
    subscription = @pay_customer.subscribe(plan: "pro", promotion_code: "promo", trial_period_days: 14)

    assert_instance_of Pay::Shopify::Subscription, subscription
    assert subscription.shopify?
    assert_equal ["pro", "active"], [subscription.processor_plan, subscription.status]
    assert subscription.on_trial?
    assert @pay_customer.subscribed?
  end

  test "add payment method" do
    @pay_customer.add_payment_method("x", default: true)
    assert_equal "Shopify", @pay_customer.default_payment_method.brand
  end
end
