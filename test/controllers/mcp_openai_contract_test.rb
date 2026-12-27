require "test_helper"

class McpOpenaiContractTest < ActionDispatch::IntegrationTest
  setup do
    @account = accounts(:"37s")
    @board = boards(:writebook)
    @token = fixture_access_token(:davids_api_token)
  end

  test "both protocol generations resolve entrypoints, composer search and native settings" do
    [ false, true ].each do |modern|
      discovery = request_mcp(modern ? "server/discover" : "initialize", {}, modern: modern).fetch("result")
      extensions = discovery.fetch("capabilities").fetch("extensions")
      tools = request_mcp("tools/list", {}, modern: modern).fetch("result").fetch("tools").index_by { it["name"] }
      launch = tools.fetch("fizzy_launch")
      assert_equal true, launch.dig("annotations", "readOnlyHint")
      assert_empty launch.dig("inputSchema", "required")
      assert_equal %w[ global thread ], launch.dig("_meta", "openai/ui", "entrypoints").pluck("type").sort
      assert tools.key?(extensions.fetch("openai/mentions").fetch("searchTool"))
      settings = extensions.fetch("openai/settings")
      assert tools.fetch(settings.fetch("readTool")).dig("annotations", "readOnlyHint")
      assert_not tools.fetch(settings.fetch("updateTool")).dig("annotations", "readOnlyHint")
      assert_equal [ @account.id ], call("fizzy_launch", {}, modern: modern).fetch("accounts").pluck("id")
    end
  end

  test "only the workspace launch and link tools render widgets among the ChatGPT helpers" do
    previous = ENV["BASE_URL"]
    ENV["BASE_URL"] = "https://fizzy.example.org"

    [ false, true ].each do |modern|
      tools = request_mcp("tools/list", {}, modern: modern).fetch("result").fetch("tools").index_by { it["name"] }
      assert_equal [ "deepLink" ], tools.fetch("fizzy_open").dig("_meta", "openai/ui", "entrypoints").pluck("type")

      %w[ fizzy_launch fizzy_open ].each do |name|
        tool = tools.fetch(name)
        assert tool.dig("annotations", "readOnlyHint"), name
        assert_equal %w[ model app ], tool.dig("_meta", "ui", "visibility"), name
        assert_equal Mcp::Apps::LAUNCH_URI, tool.dig("_meta", "ui", "resourceUri"), name
        assert_equal Mcp::Apps::LAUNCH_URI, tool.dig("_meta", "openai/outputTemplate"), name
      end

      %w[ fizzy_mentions fizzy_preferences fizzy_preferences_update ].each do |name|
        meta = tools.fetch(name).fetch("_meta")
        assert_equal [ "app" ], meta.dig("ui", "visibility"), name
        assert_nil meta.dig("ui", "resourceUri"), name
        assert_nil meta["openai/outputTemplate"], name
      end
    end
  ensure
    ENV["BASE_URL"] = previous
  end

  test "account-bound search returns readable scoped resources and never crosses memberships" do
    other = accounts(:initech)
    member = other.users.create!(name: "Synthetic", identity: identities(:david), role: "member", verified_at: Time.current)
    foreign = boards(:miltons_wish_list)
    foreign.accesses.find_or_create_by!(user: member)
    client = Oauth::Client.create!(name: "Synthetic host", redirect_uris: [ "https://example.org/callback" ], scopes: %w[ read write ])
    @token = identities(:david).access_tokens.create!(description: "Scoped", permission: "write",
      oauth_client: client, audience: mcp_url(script_name: nil), account: @account).raw_token

    extensions = request_mcp("server/discover").dig("result", "capabilities", "extensions")
    search = extensions.fetch("openai/mentions").fetch("searchTool")
    assert_equal [ @account.id ], call("fizzy_launch").fetch("accounts").pluck("id")
    assert_empty call(search, { query: foreign.name }).fetch("items")
    assert_empty call(search, { query: boards(:private).name }).fetch("items")
    [ [ @board.name, "boards", @board.id ], [ cards(:logo).title, "cards", cards(:logo).id ] ].each do |query, kind, id|
      uri = "fizzy://accounts/#{@account.id}/#{kind}/#{id}"
      link = call(search, { query: query }).fetch("items").find { it["uri"] == uri }
      assert_equal "resource_link", link.fetch("type")
      assert_equal uri, request_mcp("resources/read", { uri: uri }).dig("result", "contents", 0, "uri")
    end
    settings = extensions.fetch("openai/settings")
    update = settings.fetch("updateTool")
    invalid = request_mcp("tools/call", { name: update, arguments: { set: { account_id: other.id, board_id: foreign.id } } })
    assert invalid["error"] || invalid.dig("result", "isError")
    call(update, { set: { compact: true } })
    assert_equal true, call(settings.fetch("readTool")).dig("values", "compact")
    accesses(:writebook_david).destroy!
    assert_empty call(search, { query: @board.name }).fetch("items")
    assert request_mcp("resources/read", { uri: "fizzy://accounts/#{@account.id}/boards/#{@board.id}" })["error"]
  end

  test "desktop routing checks the configured origin and actual board access" do
    previous = ENV["BASE_URL"]
    ENV["BASE_URL"] = "https://fizzy.example.org"
    path = "/#{@account.external_account_id}/boards/#{@board.id}"
    assert_equal path, call("fizzy_open", { url: ENV["BASE_URL"] + path }).fetch("path")
    [ "https://fizzy.example.org.evil.example#{path}", "https://fizzy.example.org@evil.example#{path}",
      "https://fizzy.example.org#{path}#unsafe", "https://fizzy.example.org#{path}/../cards/1",
      "https://fizzy.example.org/#{@account.external_account_id}/boards/#{boards(:private).id}" ].each do |url|
      assert request_mcp("tools/call", { name: "fizzy_open", arguments: { url: url } })["error"]
    end
  ensure
    ENV["BASE_URL"] = previous
  end

  private
    def call(name, arguments = {}, modern: true)
      rpc = request_mcp("tools/call", { name: name, arguments: arguments }, modern: modern)
      assert_nil rpc["error"], rpc["error"].inspect
      rpc.fetch("result").fetch("structuredContent")
    end

    def request_mcp(method, params = {}, modern: true)
      version = modern ? Mcp::Server::PROTOCOL_VERSION : Mcp::Server::LEGACY_PROTOCOL_VERSION
      headers = { "Authorization" => "Bearer #{@token}", "MCP-Protocol-Version" => version }
      if modern
        headers["Mcp-Method"] = method
        headers["Mcp-Name"] = params[:name] || params[:uri] if params[:name] || params[:uri]
        params = params.merge(_meta: {
          "io.modelcontextprotocol/protocolVersion" => version,
          "io.modelcontextprotocol/clientCapabilities" => {
            extensions: { Mcp::Apps::EXTENSION_ID => { mimeTypes: [ Mcp::Apps::MIME_TYPE ] } }
          }
        })
      elsif method == "initialize"
        params = { protocolVersion: version, capabilities: {} }
      end
      untenanted do
        post mcp_path, params: { jsonrpc: "2.0", id: 1, method: method, params: params }, headers: headers, as: :json
      end
      assert_response :success
      response.parsed_body
    end
end
