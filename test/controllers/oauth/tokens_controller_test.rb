require "test_helper"

class Oauth::TokensControllerTest < ActionDispatch::IntegrationTest
  setup do
    @client = Oauth::Client.create!(
      name: "ChatGPT",
      redirect_uris: [ "https://chat.openai.com/aip/plugin/oauth/callback" ],
      scopes: %w[ read write ],
      dynamically_registered: true
    )
    @verifier = "a" * 43
    @code_challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier), padding: false)
  end

  test "token exchange creates identity access token for in-app mcp resource" do
    code = generate_mcp_code

    assert_difference -> { identities(:david).access_tokens.count }, +1 do
      untenanted do
        post oauth_token_path, params: token_params(code: code)
      end
    end

    assert_response :success
    body = @response.parsed_body
    assert body["access_token"].present?
    assert body["refresh_token"].present?
    assert_equal "Bearer", body["token_type"]
    assert_equal "read write", body["scope"]
    assert_equal Identity::AccessToken::EXPIRES_IN.to_i, body["expires_in"]

    token = identities(:david).access_tokens.last
    assert token.write?
    assert_equal @client, token.oauth_client
    assert_equal mcp_resource, token.audience
    assert_equal accounts(:'37s').id, token.account_id
    assert token.expires_at.future?
  end

  test "token exchange accepts omitted resource parameter" do
    code = generate_mcp_code

    assert_difference -> { identities(:david).access_tokens.count }, +1 do
      untenanted do
        post oauth_token_path, params: token_params(code: code).except(:resource)
      end
    end

    assert_response :success
  end

  test "token exchange accepts in-app mcp resource parameter with trailing slash" do
    code = generate_mcp_code

    assert_difference -> { identities(:david).access_tokens.count }, +1 do
      untenanted do
        post oauth_token_path, params: token_params(code: code, resource: "#{mcp_resource}/")
      end
    end

    assert_response :success
    assert_equal mcp_resource, identities(:david).access_tokens.last.audience
  end

  private
    def mcp_resource
      "http://www.example.com/mcp"
    end

    def generate_mcp_code
      Oauth::AuthorizationCode.generate(
        client_id: @client.client_id,
        identity_id: identities(:david).id,
        code_challenge: @code_challenge,
        redirect_uri: @client.redirect_uris.first,
        scope: "read write",
        audience: mcp_resource,
        account_id: accounts(:'37s').id
      )
    end

    def token_params(code:, code_verifier: @verifier, resource: mcp_resource)
      {
        grant_type: "authorization_code",
        client_id: @client.client_id,
        code: code,
        redirect_uri: @client.redirect_uris.first,
        resource: resource,
        code_verifier: code_verifier
      }
    end
end
