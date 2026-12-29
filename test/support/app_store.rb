# Signs App Store data the way Apple does, with a root certificate made for the tests
module AppStoreHelpers
  BUNDLE_ID = "com.example.app"

  # The root, intermediate and leaf certificates, and the key that signs the data
  class Authority
    attr_reader :root, :intermediate, :leaf, :key

    def initialize(leaf_oid: Pay::AppStore::SignedData::LEAF_OID, intermediate_oid: Pay::AppStore::SignedData::INTERMEDIATE_OID, not_after: 5.years.from_now)
      root_key, intermediate_key, @key = Array.new(3) { OpenSSL::PKey::EC.generate("prime256v1") }
      @root = certificate("Test Root", root_key, ca: true)
      @intermediate = certificate("Test Intermediate", intermediate_key, issuer: @root, issuer_key: root_key, ca: true, oid: intermediate_oid)
      @leaf = certificate("Test Leaf", @key, issuer: @intermediate, issuer_key: intermediate_key, oid: leaf_oid, not_after: not_after)
    end

    def sign(payload, chain: [leaf, intermediate, root], key: self.key)
      JWT.encode(payload, key, "ES256", {x5c: chain.map { |certificate| Base64.strict_encode64(certificate.to_der) }})
    end

    private

    def certificate(name, key, issuer: nil, issuer_key: key, ca: false, oid: nil, not_after: 10.years.from_now)
      OpenSSL::X509::Certificate.new.tap do |certificate|
        certificate.version = 2
        certificate.serial = SecureRandom.random_number(2**64)
        certificate.subject = OpenSSL::X509::Name.new([["CN", name]])
        certificate.issuer = issuer ? issuer.subject : certificate.subject
        certificate.public_key = key
        certificate.not_before = 10.years.ago
        certificate.not_after = not_after

        extensions = OpenSSL::X509::ExtensionFactory.new(issuer || certificate, certificate)
        certificate.add_extension extensions.create_extension("basicConstraints", ca ? "CA:TRUE" : "CA:FALSE", true)
        certificate.add_extension extensions.create_extension("keyUsage", ca ? "keyCertSign,cRLSign" : "digitalSignature", true)
        certificate.add_extension extensions.create_extension("subjectKeyIdentifier", "hash")
        certificate.add_extension extensions.create_extension("authorityKeyIdentifier", "keyid:always")
        certificate.add_extension OpenSSL::X509::Extension.new(oid, OpenSSL::ASN1::Null.new(nil).to_der) if oid
        certificate.sign(issuer_key, OpenSSL::Digest.new("SHA256"))
      end
    end
  end

  def self.authority
    @authority ||= Authority.new
  end

  def setup_app_store(**credentials)
    Pay::AppStore::SignedData.stubs(:root_certificate).returns(AppStoreHelpers.authority.root)
    {bundle_id: BUNDLE_ID, accept_sandbox: "false"}.merge(credentials).each { |name, value| Pay::AppStore.stubs(name).returns(value) }
  end

  def app_store_sign(payload)
    AppStoreHelpers.authority.sign(payload)
  end

  def milliseconds(time)
    (time.to_f * 1000).to_i
  end

  def app_store_transaction(**attributes)
    {
      "transactionId" => "2000000000000001",
      "originalTransactionId" => "2000000000000001",
      "bundleId" => BUNDLE_ID,
      "productId" => "pro.monthly",
      "purchaseDate" => milliseconds(Time.current),
      "originalPurchaseDate" => milliseconds(Time.current),
      "expiresDate" => milliseconds(1.month.from_now),
      "quantity" => 1,
      "type" => "Auto-Renewable Subscription",
      "inAppOwnershipType" => "PURCHASED",
      "signedDate" => milliseconds(Time.current),
      "environment" => "Production",
      "price" => 9990,
      "currency" => "USD"
    }.merge(attributes.deep_stringify_keys).compact
  end

  def app_store_renewal(**attributes)
    {
      "originalTransactionId" => "2000000000000001",
      "autoRenewProductId" => "pro.monthly",
      "productId" => "pro.monthly",
      "autoRenewStatus" => 1,
      "signedDate" => milliseconds(Time.current),
      "environment" => "Production"
    }.merge(attributes.deep_stringify_keys).compact
  end

  def app_store_notification(type, status: 1, transaction: app_store_transaction, renewal: app_store_renewal, data: {}, **attributes)
    app_store_sign({
      "notificationType" => type,
      "notificationUUID" => SecureRandom.uuid,
      "version" => "2.0",
      "signedDate" => milliseconds(Time.current),
      "data" => {
        "bundleId" => BUNDLE_ID,
        "environment" => "Production",
        "status" => status,
        "signedTransactionInfo" => (app_store_sign(transaction) if transaction),
        "signedRenewalInfo" => (app_store_sign(renewal) if renewal)
      }.compact.merge(data.stringify_keys)
    }.merge(attributes.stringify_keys))
  end
end
