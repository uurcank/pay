require "base64"
require "openssl"

module Pay
  module AppStore
    # Verifies the JSON Web Signatures Apple signs transactions, renewal info and notifications with.
    #
    # The certificates come with the data, so they prove nothing until they lead to Apple's root certificate,
    # which ships with Pay. The checks are the ones Apple's App Store Server Library makes with its online
    # checks off: a revoked certificate isn't looked up.
    module SignedData
      ALGORITHM = "ES256"

      # Marks the certificates Apple uses for the App Store. Apple's root signs others too.
      LEAF_OID = "1.2.840.113635.100.6.11.1"
      INTERMEDIATE_OID = "1.2.840.113635.100.6.2.1"

      def self.decode(signed_data)
        payload, header = ::JWT.decode(signed_data, nil, false)
        raise InvalidSignature, "App Store data must be signed with #{ALGORITHM}" unless header["alg"] == ALGORITHM

        # Certificates are replaced over time, so they have to have been valid when the data was signed
        signed_at = AppStore.time(payload["signedDate"]) || Time.current
        ::JWT.decode(signed_data, public_key(header["x5c"], signed_at), true, algorithm: ALGORITHM).first
      rescue ::JWT::DecodeError, OpenSSL::OpenSSLError, ArgumentError, TypeError
        raise InvalidSignature, "Unable to verify the App Store signature"
      end

      def self.public_key(chain, signed_at)
        raise InvalidSignature, "App Store data must come with 3 certificates" unless chain.is_a?(Array) && chain.size == 3

        leaf, intermediate = chain.first(2).map { |certificate| OpenSSL::X509::Certificate.new(Base64.strict_decode64(certificate)) }
        store = OpenSSL::X509::Store.new
        store.add_cert(root_certificate)
        store.flags = OpenSSL::X509::V_FLAG_X509_STRICT
        store.time = signed_at

        trusted = store.verify(leaf, [intermediate]) && store.chain.size == 3
        raise InvalidSignature, "The App Store certificates don't lead to Apple" unless trusted
        raise InvalidSignature, "The certificates aren't the App Store's" unless extension?(leaf, LEAF_OID) && extension?(intermediate, INTERMEDIATE_OID)

        leaf.public_key
      end

      # Apple Root CA - G3, from https://www.apple.com/certificateauthority/
      def self.root_certificate
        OpenSSL::X509::Certificate.new(File.binread(Engine.root.join("config", "certificates", "apple_root_ca_g3.cer")))
      end

      def self.extension?(certificate, oid)
        certificate.extensions.any? { |extension| extension.oid == oid }
      end
      private_class_method :extension?
    end
  end
end
