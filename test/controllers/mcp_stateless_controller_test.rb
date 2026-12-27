require "test_helper"

class McpStatelessControllerTest < ActionDispatch::IntegrationTest
  setup do
    @token = fixture_access_token(:davids_api_token)
  end

  test "discovery needs no initialization or name header" do
    post_request "server/discover"

    assert_response :success
    result = response.parsed_body.fetch("result")
    assert_includes result["supportedVersions"], "2026-07-28"
    assert_equal "complete", result["resultType"]
    assert_equal "fizzy", result.dig("_meta", "io.modelcontextprotocol/serverInfo", "name")
    assert_equal "private", result["cacheScope"]
    assert_operator result["ttlMs"], :>=, 0
    assert_nil response.headers["Mcp-Session-Id"]
  end

  test "requests run through independent server instances" do
    token = Identity::AccessToken.find_honored(@token)
    servers = Array.new(2) do
      Mcp::Server.new(access_token: token, url_context: self, protocol_version: "2026-07-28")
    end
    Mcp::Server.expects(:new).twice.returns(*servers)

    post_request "tools/call", name: "account_list", arguments: {}
    assert_response :success
    assert_kind_of Array, response.parsed_body.dig("result", "structuredContent", "accounts")

    post_request "tools/call", name: "identity_show", arguments: {}
    assert_response :success
    assert_equal identities(:david).email_address, response.parsed_body.dig("result", "structuredContent", "email_address")
    assert_not_same servers.first, servers.last
  end

  test "catalogs are sorted and authorization private" do
    post_request "tools/list"
    assert_response :success
    result = response.parsed_body.fetch("result")
    names = result.fetch("tools").pluck("name")
    assert_equal names.sort, names
    assert_equal "private", result["cacheScope"]
    assert_equal "complete", result["resultType"]
    assert_operator result["ttlMs"], :>, 0

    post_request "resources/list"
    assert_response :success
    result = response.parsed_body.fetch("result")
    uris = result.fetch("resources").pluck("uri")
    assert_equal uris.sort, uris
    assert_equal "private", result["cacheScope"]
    assert_equal 0, result["ttlMs"]
  end

  test "resource reads use URI headers and immediately stale private caching" do
    post_request "resources/read", uri: "fizzy://accounts"
    assert_response :success
    result = response.parsed_body.fetch("result")
    assert_equal "fizzy://accounts", result.dig("contents", 0, "uri")
    assert_equal "private", result["cacheScope"]
    assert_equal 0, result["ttlMs"]
  end

  test "encoded name headers are decoded before matching" do
    post_request "tools/call", { name: "identity_show", arguments: {} },
      headers: { "Mcp-Name" => "=?base64?#{Base64.strict_encode64('identity_show')}?=" }
    assert_response :success
    assert_equal identities(:david).id, response.parsed_body.dig("result", "structuredContent", "id")
  end

  test "missing or mismatched routing headers cannot execute a write" do
    [ { "Mcp-Method" => nil }, { "Mcp-Method" => "tools/list" },
      { "Mcp-Name" => nil }, { "Mcp-Name" => "account_list" },
      { "Mcp-Name" => "=?base64?invalid!?=" } ].each do |headers|
      assert_no_difference "Card.count" do
        post_request "tools/call", {
          name: "card_create",
          arguments: { account_id: accounts(:"37s").external_account_id.to_s, board_id: boards(:writebook).id, title: "Must not run" }
        }, headers: headers
      end
      assert_response :bad_request
      assert_equal(-32020, response.parsed_body.dig("error", "code"))
    end
  end

  test "modern body metadata cannot bypass missing or legacy version headers" do
    [ nil, "2025-11-25" ].each do |version|
      post_request "tools/list", {}, headers: { "MCP-Protocol-Version" => version }
      assert_response :bad_request
      assert_equal(-32020, response.parsed_body.dig("error", "code"))
    end
  end

  test "body protocol version must match the header" do
    post_request "tools/list", { _meta: metadata.merge("io.modelcontextprotocol/protocolVersion" => "2025-11-25") }
    assert_response :bad_request
    assert_equal(-32020, response.parsed_body.dig("error", "code"))
  end

  test "client capabilities must be declared on each modern request" do
    [ nil, [], "tools", false ].each do |capabilities|
      post_request "tools/list", { _meta: metadata.merge("io.modelcontextprotocol/clientCapabilities" => capabilities) }
      assert_response :bad_request
      assert_equal(-32602, response.parsed_body.dig("error", "code"))
    end
  end

  test "modern requests require protocol version metadata" do
    post_request "tools/list", { _meta: metadata.except("io.modelcontextprotocol/protocolVersion") }
    assert_response :bad_request
    assert_equal(-32602, response.parsed_body.dig("error", "code"))
  end

  test "invalid modern request IDs cannot execute writes" do
    [ {}, false, [], nil ].each do |id|
      params = { name: "card_create", arguments: {
        account_id: accounts(:"37s").external_account_id.to_s, board_id: boards(:writebook).id, title: "Must not run"
      } }
      assert_no_difference "Card.count" do
        untenanted do
          post mcp_path, params: request_body("tools/call", params).merge(id: id).to_json,
            headers: request_headers("tools/call", params)
        end
      end
      assert_response :bad_request
      assert_equal(-32600, response.parsed_body.dig("error", "code"))
      assert_nil response.parsed_body["id"]
      assert_not response.parsed_body.key?("id")
    end
  end

  test "modern tool calls require a request ID" do
    params = { name: "card_create", arguments: {
      account_id: accounts(:"37s").external_account_id.to_s, board_id: boards(:writebook).id, title: "Must not run"
    } }
    assert_no_difference "Card.count" do
      untenanted do
        post mcp_path, params: request_body("tools/call", params).except(:id).to_json,
          headers: request_headers("tools/call", params)
      end
    end
    assert_response :bad_request
    assert_equal(-32600, response.parsed_body.dig("error", "code"))
    assert_not response.parsed_body.key?("id")
  end

  test "unsupported version errors advertise supported versions" do
    post_request "tools/list", {}, headers: { "MCP-Protocol-Version" => "2099-01-01" }
    assert_response :bad_request
    error = response.parsed_body.fetch("error")
    assert_equal(-32022, error["code"])
    assert_equal "2099-01-01", error.dig("data", "requested")
    assert_includes error.dig("data", "supported"), "2026-07-28"
  end

  test "unknown and removed modern methods return 404" do
    %w[ unknown ping initialize ].each do |method|
      post_request method
      assert_response :not_found
      assert_equal(-32601, response.parsed_body.dig("error", "code"))
    end
  end

  test "modern requests reject batch bodies and malformed params" do
    [ [], [ request_body("tools/list") ], request_body("tools/list").merge(params: []) ].each do |message|
      untenanted { post mcp_path, params: message.to_json, headers: request_headers("tools/list", {}) }
      assert_response :bad_request
    end
  end

  test "modern missing resources use invalid params" do
    [
      "fizzy://missing",
      "fizzy://accounts/#{accounts(:'37s').id}/boards/nonexistent-board-id",
      "fizzy://accounts/#{accounts(:'37s').id}/cards/nonexistent-card-id"
    ].each do |uri|
      post_request "resources/read", uri: uri
      assert_response :success
      assert_equal(-32602, response.parsed_body.dig("error", "code"), "Expected -32602 for #{uri}")
    end
  end

  test "untrusted browser origins are rejected" do
    post_request "tools/list", {}, headers: { "Origin" => "https://attacker.example" }
    assert_response :forbidden
  end

  test "read tokens still cannot write with modern metadata" do
    @token = fixture_access_token(:jasons_api_token)
    post_request "tools/call", name: "card_create", arguments: {}
    assert_response :success
    result = response.parsed_body.fetch("result")
    assert_equal true, result["isError"]
    assert_equal "complete", result["resultType"]
    assert_match "insufficient_scope", result.dig("_meta", "mcp/www_authenticate")
  end

  test "modern file input is advertised without UI negotiation and respects disabled tools" do
    post_request "tools/list"
    upload = response.parsed_body.dig("result", "tools").find { it["name"] == "attachment_create" }
    assert_equal [ "file" ], upload.dig("_meta", "openai/fileParams")

    previous = ENV["FIZZY_MCP_DISABLED_TOOLS"]
    ENV["FIZZY_MCP_DISABLED_TOOLS"] = "attachment_create"
    assert_no_difference "ActiveStorage::Blob.count" do
      post_request "tools/call", name: "attachment_create", arguments: {
        account_id: accounts(:"37s").id, board_id: boards(:writebook).id, content_base64: "YQ=="
      }
      assert_equal(-32602, response.parsed_body.dig("error", "code"))
    end
  ensure
    ENV["FIZZY_MCP_DISABLED_TOOLS"] = previous
  end

  test "modern read token catalog omits write tools and stays private" do
    @token = fixture_access_token(:jasons_api_token)
    post_request "tools/list"
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]

    result = response.parsed_body.fetch("result")
    assert_equal "private", result["cacheScope"]
    names = result.fetch("tools").pluck("name")
    assert_equal names.sort, names
    assert_includes names, "board_list"
    Mcp::Toolbox::WRITE_TOOLS.each do |write_tool|
      assert_not_includes names, write_tool
    end
  end

  test "modern notifications without request id return 202 accepted" do
    body = {
      jsonrpc: "2.0",
      method: "notifications/cancelled",
      params: { _meta: metadata, requestId: 42 }
    }
    untenanted do
      post mcp_path, params: body.to_json, headers: request_headers("notifications/cancelled", {})
    end

    assert_response :accepted
  end

  test "invalid utf8 in base64 encoded Mcp-Name header is rejected cleanly" do
    invalid_utf8 = Base64.strict_encode64("\xff\xfe".b)
    post_request "tools/call", { name: "identity_show", arguments: {} },
      headers: { "Mcp-Name" => "=?base64?#{invalid_utf8}?=" }

    assert_response :bad_request
    assert_equal(-32020, response.parsed_body.dig("error", "code"))
  end

  test "SEP-2243 custom tool parameter headers are validated when declared" do
    Mcp::Toolbox.stubs(:header_parameters_for).with("board_list").returns([
      { path: [ "account_id" ], header: "Mcp-Param-Account", type: "string" },
      { path: [ "limit" ], header: "Mcp-Param-Limit", type: "integer" }
    ])

    account_slug = accounts(:"37s").external_account_id.to_s

    # Missing required Mcp-Param-Account when argument is present -> 400 -32020
    post_request "tools/call", { name: "board_list", arguments: { account_id: account_slug, limit: 5 } }
    assert_response :bad_request
    assert_equal(-32020, response.parsed_body.dig("error", "code"))

    # Mismatched header value -> 400 -32020
    post_request "tools/call", { name: "board_list", arguments: { account_id: account_slug, limit: 5 } },
      headers: { "Mcp-Param-Account" => "wrong", "Mcp-Param-Limit" => "5" }
    assert_response :bad_request
    assert_equal(-32020, response.parsed_body.dig("error", "code"))

    # Header sent when argument omitted -> 400 -32020
    post_request "tools/call", { name: "board_list", arguments: { account_id: account_slug } },
      headers: { "Mcp-Param-Account" => account_slug, "Mcp-Param-Limit" => "5" }
    assert_response :bad_request
    assert_equal(-32020, response.parsed_body.dig("error", "code"))

    # Matching headers (including base64 encoded string) -> 200 OK
    encoded_account = "=?base64?#{Base64.strict_encode64(account_slug)}?="
    post_request "tools/call", { name: "board_list", arguments: { account_id: account_slug, limit: 5 } },
      headers: { "Mcp-Param-Account" => encoded_account, "Mcp-Param-Limit" => "5" }
    assert_response :success
    assert_kind_of Array, response.parsed_body.dig("result", "structuredContent", "boards")
  end

  private
    def metadata
      { "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities" => {} }
    end

    def request_body(method, params = {})
      { jsonrpc: "2.0", id: 1, method: method, params: { _meta: metadata }.merge(params) }
    end

    def request_headers(method, params)
      { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json, text/event-stream",
        "Authorization" => "Bearer #{@token}", "MCP-Protocol-Version" => "2026-07-28",
        "Mcp-Method" => method, "Mcp-Name" => params[:name] || params[:uri] }.compact
    end

    def post_request(method, params = {}, headers: {}, **arguments)
      params = params.merge(arguments)
      untenanted do
        post mcp_path, params: request_body(method, params).to_json,
          headers: request_headers(method, params).merge(headers)
      end
    end
end
