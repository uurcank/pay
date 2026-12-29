# Google Play

Sell subscriptions and one-time products inside an Android app with Google Play Billing.

The purchase happens in the app. Pay reads it from Google, acknowledges it, keeps the subscription up to date from Google's notifications, and records each payment as a charge.

Requires the `googleauth` gem.

## Setup

1. Create the subscriptions in the Play Console. The `processor_plan` is the product ID and the base plan ID, like `pro:monthly`.
2. In Google Cloud, turn on the Google Play Android Developer API and create a service account with a JSON key. Invite the account in the Play Console with the permissions to view financial data and to manage orders and subscriptions.
3. Set the credentials, in the environment or in the Rails credentials:

| Credential | Environment variable | |
|---|---|---|
| `package_name` | `GOOGLE_PLAY_PACKAGE_NAME` | The app's package name, or several separated by commas. Purchases of other apps are refused |
| `service_account` | `GOOGLE_PLAY_SERVICE_ACCOUNT` | The contents of the JSON key |
| `push_audience` | `GOOGLE_PLAY_PUSH_AUDIENCE` | See step 4 |
| `push_service_account_email` | `GOOGLE_PLAY_PUSH_SERVICE_ACCOUNT_EMAIL` | See step 4 |
| `accept_test_purchases` | `GOOGLE_PLAY_ACCEPT_TEST_PURCHASES` | See [Testing](#testing) |

4. Create a Cloud Pub/Sub topic with a push subscription to `https://example.com/pay/webhooks/google_play`. Enable authentication on it, and use its audience and service account for the two `push_` credentials. Pay refuses notifications without them. Then set the topic in the Play Console, under Monetization setup.

## Buying

Give the app the customer's account ID, and pass it to the purchase. It is how Pay knows who bought something.

```ruby
@user.set_payment_processor :google_play
@user.payment_processor.obfuscated_account_id #=> "7e3fb204-2dd8-4b43-…"
```

```kotlin
BillingFlowParams.newBuilder().setObfuscatedAccountId(accountId)
```

Then send the purchase token to the server, so the plan is on right away. Do the same with the result of `queryPurchasesAsync` when the app starts.

```ruby
@user.payment_processor.sync_subscription(params[:purchase_token])
@user.payment_processor.sync_product(params[:purchase_token]) # A one-time product
```

They raise `Pay::GooglePlay::Error` if the purchase belongs to another customer.

Pay acknowledges purchases. Google refunds the ones that aren't acknowledged within three days. If a one-time product can be bought again, the app still has to consume it.

## Subscriptions

`active?` is true exactly when Google says the customer should have the plan:

| Google | `status` | `active?` |
|---|---|---|
| Active | `active`, or `trialing` during a free trial | yes |
| Canceled | `active`, with `ends_at` | until `ends_at` |
| Grace period | `active` | yes |
| On hold | `past_due` | no |
| Paused | `paused` | no |
| Pending | `incomplete` | no |
| Expired | `canceled` | no |

```ruby
subscription.cancel                         # Stops the renewals
subscription.cancel_now!(refund: :prorated) # Ends it now and refunds the time that's left, or refund: :full
charge.refund!                              # The whole payment
```

Plan changes, pausing and resuming happen in the app or at `subscription.portal_url`, and raise `Pay::NotSupportedError` on the server. A plan change replaces the purchase token, so the subscription's `processor_id` changes.

Deleting an account stops its renewals, without a refund.

If your server missed notifications, ask for what changed from a recurring job:

```ruby
Pay::GooglePlay::Subscription.renewal_overdue.find_each(&:sync!)
```

## Testing

License testers, added in the Play Console, buy for free. Pay accepts their purchases outside production, and ignores them in production unless `accept_test_purchases` is `true`.
