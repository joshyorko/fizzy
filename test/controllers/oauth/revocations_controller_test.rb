require "test_helper"

class Oauth::RevocationsControllerTest < ActionDispatch::IntegrationTest
  test "legacy revoke alias destroys known access token" do
    client = Oauth::Client.create!(
      name: "ChatGPT",
      redirect_uris: [ "https://chat.openai.com/aip/plugin/oauth/callback" ],
      scopes: %w[ read ],
      dynamically_registered: true
    )
    token = identities(:david).access_tokens.create!(description: "ChatGPT", permission: "read", oauth_client: client)

    assert_difference -> { Identity::AccessToken.count }, -1 do
      untenanted do
        post oauth_revoke_path, params: { token: token.raw_token, client_id: client.client_id }
      end
    end

    assert_response :success
  end

  test "legacy revoke alias returns ok for unknown token" do
    assert_no_difference -> { Identity::AccessToken.count } do
      untenanted do
        post oauth_revoke_path, params: { token: "unknown" }
      end
    end

    assert_response :success
  end
end
