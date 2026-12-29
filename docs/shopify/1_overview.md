# Shopify

For Shopify apps. Shopify does the billing, and your app writes the plan the merchant approved to these records. Nothing here calls Shopify's API.

```ruby
@account.set_payment_processor :shopify
@account.payment_processor.subscribe(plan: "pro")
@account.payment_processor.subscribed? #=> true
```

`subscribe`, `cancel`, `swap` and `charge` only change the database, so never call them from a request the merchant controls without checking with Shopify first.
