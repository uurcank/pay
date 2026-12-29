require "test_helper"

class Pay::AppStore::SignedDataTest < ActiveSupport::TestCase
  include AppStoreHelpers

  setup { setup_app_store }

  test "decodes data that leads to Apple's certificate" do
    assert_equal "2000000000000001", Pay::AppStore.decode_transaction(app_store_sign(app_store_transaction))["transactionId"]
  end

  test "the certificate that ships with Pay is Apple Root CA - G3" do
    Pay::AppStore::SignedData.unstub(:root_certificate)
    certificate = Pay::AppStore::SignedData.root_certificate

    assert_equal "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179", Digest::SHA256.hexdigest(certificate.to_der)
  end

  test "refuses data signed with certificates of someone else" do
    refuse AppStoreHelpers::Authority.new.sign(app_store_transaction)
  end

  test "refuses Apple's certificates with data that another key signed" do
    refuse AppStoreHelpers.authority.sign(app_store_transaction, key: OpenSSL::PKey::EC.generate("prime256v1"))
  end

  test "refuses a payload that was changed after it was signed" do
    header, _, signature = app_store_sign(app_store_transaction).split(".")
    payload = Base64.urlsafe_encode64(app_store_transaction(productId: "business.yearly").to_json, padding: false)

    refuse [header, payload, signature].join(".")
  end

  test "refuses unsigned data and other algorithms" do
    refuse JWT.encode(app_store_transaction, nil, "none")
    refuse JWT.encode(app_store_transaction, "secret", "HS256", {x5c: []})
    refuse nil
    refuse "not a token"
  end

  test "refuses data without the full chain" do
    authority = AppStoreHelpers.authority
    refuse authority.sign(app_store_transaction, chain: [authority.leaf])
    refuse authority.sign(app_store_transaction, chain: [authority.leaf, authority.root, authority.root])
    refuse JWT.encode(app_store_transaction, authority.key, "ES256")
  end

  test "refuses certificates that Apple made for something else" do
    [{leaf_oid: nil}, {intermediate_oid: nil}].each do |options|
      authority = AppStoreHelpers::Authority.new(**options)
      Pay::AppStore::SignedData.stubs(:root_certificate).returns(authority.root)
      refuse authority.sign(app_store_transaction)
    end
  end

  test "a certificate has to have been valid when the data was signed, not now" do
    authority = AppStoreHelpers::Authority.new(not_after: 1.year.ago)
    Pay::AppStore::SignedData.stubs(:root_certificate).returns(authority.root)

    refuse authority.sign(app_store_transaction)
    assert Pay::AppStore.decode_transaction(authority.sign(app_store_transaction(signedDate: milliseconds(2.years.ago))))
  end

  test "refuses purchases of other apps" do
    refuse app_store_sign(app_store_transaction(bundleId: "com.example.other"))
  end

  test "accepts purchases of each app in the list" do
    Pay::AppStore.stubs(:bundle_id).returns("com.example.app, com.example.other")
    assert Pay::AppStore.decode_transaction(app_store_sign(app_store_transaction(bundleId: "com.example.other")))
  end

  test "refuses every purchase when no app is set" do
    Pay::AppStore.stubs(:bundle_id).returns(nil)
    refuse app_store_sign(app_store_transaction)
  end

  test "sandbox purchases are free, so they are refused unless they are allowed" do
    sandbox = app_store_sign(app_store_transaction(environment: "Sandbox"))
    refuse sandbox

    Pay::AppStore.stubs(:accept_sandbox).returns("true")
    assert Pay::AppStore.decode_transaction(sandbox)
  end

  test "refuses purchases of the Xcode test environment" do
    Pay::AppStore.stubs(:accept_sandbox).returns("true")
    refuse app_store_sign(app_store_transaction(environment: "Xcode"))
  end

  test "sandbox purchases are allowed by default outside production" do
    Pay::AppStore.stubs(:accept_sandbox).returns(nil)
    assert Pay::AppStore.accept_sandbox?

    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    refute Pay::AppStore.accept_sandbox?
  end

  private

  def refuse(signed_transaction)
    assert_raises(Pay::AppStore::InvalidSignature) { Pay::AppStore.decode_transaction(signed_transaction) }
  end
end
