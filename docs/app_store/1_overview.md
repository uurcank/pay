# App Store

Sell subscriptions and one-time purchases inside an iPhone, iPad or Mac app with Apple's in-app purchase.

The purchase happens in the app, with StoreKit 2. Pay verifies it on the server, keeps the subscription up to date from Apple's notifications, and records each payment as a charge.

Requires the `jwt` gem.

## Setup

1. Create the products in App Store Connect. The product ID becomes the `processor_plan`.
2. Set the credentials, in the environment or in the Rails credentials:

| Credential | Environment variable | |
|---|---|---|
| `bundle_id` | `APP_STORE_BUNDLE_ID` | Required. The app's bundle ID, or several separated by commas. Purchases of other apps are refused |
| `issuer_id` | `APP_STORE_ISSUER_ID` | From App Store Connect › Users and Access › Integrations › In-App Purchase |
| `key_id` | `APP_STORE_KEY_ID` | The ID of an In-App Purchase key made on that page |
| `private_key` | `APP_STORE_PRIVATE_KEY` | The contents of that key's `.p8` file |
| `accept_sandbox` | `APP_STORE_ACCEPT_SANDBOX` | See [Testing](#testing) |

Signed purchases and notifications work with only the bundle ID. The key lets Pay ask Apple for the current state, which `sync!`, restored purchases and refunds of earlier periods use, so set it in production.

3. In App Store Connect, set the app's server notification URL to `https://example.com/pay/webhooks/app_store`, version 2.

## Buying

Give the app the customer's account token, and pass it to the purchase. It is how Pay knows who bought something.

```ruby
@user.set_payment_processor :app_store
@user.payment_processor.app_account_token #=> "7e3fb204-2dd8-4b43-…"
```

```swift
let result = try await product.purchase(options: [.appAccountToken(token)])
```

Then send the signed transaction to the server, so the plan is on right away. Do the same for each transaction in `Transaction.currentEntitlements` when the customer restores purchases.

```swift
if case .success(let verification) = result {
  await api.send(verification.jwsRepresentation)
  await verification.unsafePayloadValue.finish()
}
```

```ruby
@user.payment_processor.sync_transaction(params[:signed_transaction])
#=> #<Pay::AppStore::Subscription> or #<Pay::AppStore::Charge>
```

It raises `Pay::AppStore::Error` if Apple didn't sign the transaction, or if the purchase belongs to another customer.

## Subscriptions

`active?` is true exactly when Apple says the customer should have the plan:

| Apple | `status` | `active?` |
|---|---|---|
| Active | `active`, or `trialing` during a free trial | yes |
| Auto-renew turned off | `active`, with `ends_at` | until `ends_at` |
| Billing grace period | `active` | yes |
| Billing retry period | `past_due` | no |
| Expired, refunded or revoked | `canceled` | no |

Only the customer can cancel, resume or change an App Store subscription, in the app or at `payment_processor.portal_url`. The methods for that raise `Pay::NotSupportedError`.

> [!IMPORTANT]
> Deleting an account doesn't stop Apple from charging. Tell customers to cancel first, and link to `portal_url`.

If your server was down for longer than Apple's retries, ask for what was missed from a recurring job:

```ruby
Pay::AppStore::Subscription.renewal_overdue.find_each(&:sync!)
```

## Charges

Amounts are the price the customer paid. Apple's fee isn't taken off, so use Apple's reports for accounting. Only Apple can refund; Pay records refunds when they happen. Pay doesn't send receipts, because Apple does.

## Testing

Sandbox purchases are free. TestFlight builds and App Review make them, on your production server. Pay accepts them outside production, and refuses them in production unless `accept_sandbox` is `true`. Set it to `true` for App Review and TestFlight, and look at `subscription.environment` if they should be treated differently.
