require "test_helper"

class Oauth::AuthorizationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @client = Oauth::Client.create!(
      name: "ChatGPT",
      redirect_uris: [ "https://chat.openai.com/aip/plugin/oauth/callback" ],
      scopes: %w[ read write ],
      dynamically_registered: true
    )
    @verifier = "a" * 43
  end

  test "legacy authorize alias requires an existing session" do
    untenanted do
      get oauth_authorize_path, params: authorization_params
    end

    assert_redirected_to new_session_path(script_name: nil)
  end

  test "legacy authorize alias creates authorization code for in-app mcp resource" do
    sign_in_as :david

    untenanted do
      post oauth_authorize_path, params: authorization_params(account_id: accounts(:'37s').id)
    end

    assert_redirected_to %r{\Ahttps://chat\.openai\.com/aip/plugin/oauth/callback\?}
    callback = Rack::Utils.parse_query(URI.parse(response.location).query)
    assert callback["code"].present?
    assert_equal root_url(script_name: nil).delete_suffix("/"), callback["iss"]
    assert_equal authorization_params[:state], callback["state"]

    auth_code = Oauth::AuthorizationCode.parse(callback["code"])
    assert_equal mcp_url(script_name: nil), auth_code.audience
    assert_equal accounts(:'37s').id, auth_code.account_id
    assert_equal "read write", auth_code.scope
  end

  test "consent accepts in-app mcp resource with trailing slash" do
    sign_in_as :david

    untenanted do
      post oauth_authorize_path, params: authorization_params(
        resource: "#{mcp_url(script_name: nil)}/",
        account_id: accounts(:'37s').id
      )
    end

    assert_redirected_to %r{\Ahttps://chat\.openai\.com/aip/plugin/oauth/callback\?}
    callback = Rack::Utils.parse_query(URI.parse(response.location).query)
    auth_code = Oauth::AuthorizationCode.parse(callback["code"])
    assert_equal mcp_url(script_name: nil), auth_code.audience
  end

  test "consent accepts Codex loopback callback without resource parameter" do
    @client.update!(name: "Codex", redirect_uris: [ codex_redirect_uri ])
    sign_in_as :david

    untenanted do
      post oauth_authorize_path, params: authorization_params(resource: nil)
    end

    assert_redirected_to %r{\Ahttp://127\.0\.0\.1:14567/oauth/callback\?}
    callback = Rack::Utils.parse_query(URI.parse(response.location).query)
    auth_code = Oauth::AuthorizationCode.parse(callback["code"])
    assert_nil auth_code.audience
  end

  private
    def authorization_params(scope: "read write", resource: mcp_url(script_name: nil), account_id: nil)
      {
        response_type: "code",
        client_id: @client.client_id,
        redirect_uri: @client.redirect_uris.first,
        scope: scope,
        state: "abc123",
        resource: resource,
        account_id: account_id,
        code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier), padding: false),
        code_challenge_method: "S256"
      }.compact
    end

    def codex_redirect_uri
      "http://127.0.0.1:14567/oauth/callback"
    end
end
