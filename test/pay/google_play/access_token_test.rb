require "test_helper"

class Pay::GooglePlay::AccessTokenTest < ActiveSupport::TestCase
  setup { @key = OpenSSL::PKey::RSA.new(2048).to_pem }

  test "an access token is fetched once an hour for each service account" do
    request = stub_request(:post, "https://www.googleapis.com/oauth2/v4/token").to_return_json({body: {access_token: "first", expires_in: 3600}}, {body: {access_token: "second", expires_in: 3600}}, {body: {access_token: "third", expires_in: 3600}})

    account "one@example.org"
    assert_equal %w[first first], Array.new(2) { Pay::GooglePlay.access_token }
    account "two@example.org"
    assert_equal "second", Pay::GooglePlay.access_token

    travel 51.minutes
    assert_equal "third", Pay::GooglePlay.access_token
    assert_requested request, times: 3
  end

  test "a missing or wrong service account is a Pay error" do
    Pay::GooglePlay.stubs(:service_account).returns(nil)
    assert_raises(Pay::GooglePlay::Error) { Pay::GooglePlay.access_token }

    Pay::GooglePlay.stubs(:service_account).returns("not json")
    assert_raises(Pay::GooglePlay::Error) { Pay::GooglePlay.access_token }

    account "refused@example.org"
    stub_request(:post, "https://www.googleapis.com/oauth2/v4/token").to_return_json(status: 401, body: {error: "invalid_client"})
    assert_raises(Pay::GooglePlay::Error) { Pay::GooglePlay.access_token }
  end

  private

  def account(email)
    Pay::GooglePlay.stubs(:service_account).returns({type: "service_account", client_email: email, private_key: @key, private_key_id: "1", token_uri: "https://oauth2.googleapis.com/token"}.to_json)
  end
end
