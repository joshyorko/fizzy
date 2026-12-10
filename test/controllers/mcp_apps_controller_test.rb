require "test_helper"

class McpAppsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @read_token = fixture_access_token(:jasons_api_token)
    @write_token = fixture_access_token(:davids_api_token)
    @account_id = accounts(:'37s').external_account_id.to_s
  end

  test "well-known discovery and modern server/discover advertise io.modelcontextprotocol/ui extension" do
    untenanted { get mcp_discovery_path }

    assert_response :success
    assert_equal [ "text/html;profile=mcp-app" ],
      @response.parsed_body.dig("capabilities", "extensions", "io.modelcontextprotocol/ui", "mimeTypes")

    post_modern "server/discover"

    assert_response :success
    assert_equal [ "text/html;profile=mcp-app" ],
      @response.parsed_body.dig("result", "capabilities", "extensions", "io.modelcontextprotocol/ui", "mimeTypes")
  end

  test "legacy initialize negotiates io.modelcontextprotocol/ui only when client advertises it" do
    untenanted do
      post mcp_path,
        params: json_rpc("initialize", params: {
          protocolVersion: "2025-11-25",
          capabilities: {
            extensions: {
              "io.modelcontextprotocol/ui" => { mimeTypes: [ "text/html;profile=mcp-app" ] }
            }
          }
        }).to_json,
        headers: legacy_headers(@write_token)
    end

    assert_response :success
    assert_equal [ "text/html;profile=mcp-app" ],
      @response.parsed_body.dig("result", "capabilities", "extensions", "io.modelcontextprotocol/ui", "mimeTypes")

    untenanted do
      post mcp_path,
        params: json_rpc("initialize", params: {
          protocolVersion: "2025-11-25",
          capabilities: {}
        }).to_json,
        headers: legacy_headers(@write_token)
    end

    assert_response :success
    assert_nil @response.parsed_body.dig("result", "capabilities", "extensions")
  end

  test "modern tools/list and resources/list gate UI metadata on clientCapabilities" do
    post_modern "tools/list", client_capabilities: {}
    assert_response :success
    board_view_plain = @response.parsed_body.dig("result", "tools").find { |tool| tool["name"] == "board_view" }
    assert_not_nil board_view_plain
    assert_nil board_view_plain.dig("_meta", "ui")
    assert_nil board_view_plain.dig("_meta", "ui/resourceUri")

    post_modern "resources/list", client_capabilities: {}
    assert_response :success
    assert_not @response.parsed_body.dig("result", "resources").any? { |resource| resource["uri"] == Mcp::Apps::BOARD_VIEW_URI }

    ui_caps = { "extensions" => { "io.modelcontextprotocol/ui" => { "mimeTypes" => [ "text/html;profile=mcp-app" ] } } }
    post_modern "tools/list", client_capabilities: ui_caps
    assert_response :success
    tools = @response.parsed_body.dig("result", "tools")
    %w[ board_view card_show ].each do |name|
      tool = tools.find { |entry| entry["name"] == name }
      assert_equal Mcp::Apps::BOARD_VIEW_URI, tool.dig("_meta", "ui", "resourceUri")
      assert_equal Mcp::Apps::BOARD_VIEW_URI, tool.dig("_meta", "ui/resourceUri")
      assert_equal %w[ model app ], tool.dig("_meta", "ui", "visibility")
    end

    post_modern "resources/list", client_capabilities: ui_caps
    assert_response :success
    ui_resource = @response.parsed_body.dig("result", "resources").find { |resource| resource["uri"] == Mcp::Apps::BOARD_VIEW_URI }
    assert_not_nil ui_resource
    assert_equal "text/html;profile=mcp-app", ui_resource["mimeType"]
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "connectDomains")
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "resourceDomains")
  end

  test "legacy stateless tools/list and resources/list expose compatible UI metadata" do
    untenanted do
      post mcp_path, params: json_rpc("tools/list").to_json, headers: legacy_headers(@write_token)
    end

    assert_response :success
    board_view = @response.parsed_body.dig("result", "tools").find { |tool| tool["name"] == "board_view" }
    assert_equal Mcp::Apps::BOARD_VIEW_URI, board_view.dig("_meta", "ui", "resourceUri")
    assert_equal Mcp::Apps::BOARD_VIEW_URI, board_view.dig("_meta", "ui/resourceUri")

    untenanted do
      post mcp_path, params: json_rpc("resources/list").to_json, headers: legacy_headers(@write_token)
    end

    assert_response :success
    assert @response.parsed_body.dig("result", "resources").any? { |resource| resource["uri"] == Mcp::Apps::BOARD_VIEW_URI }
  end

  test "ui:// board-view resource is deterministic, self-contained, sandboxed, and free of unsafe DOM or network sinks" do
    post_modern "resources/read", uri: Mcp::Apps::BOARD_VIEW_URI
    assert_response :success

    result = @response.parsed_body.fetch("result")
    assert_equal "private", result["cacheScope"]
    assert_operator result["ttlMs"], :>, 0

    content = result.fetch("contents").first
    assert_equal Mcp::Apps::BOARD_VIEW_URI, content["uri"]
    assert_equal "text/html;profile=mcp-app", content["mimeType"]
    assert_equal [], content.dig("_meta", "ui", "csp", "connectDomains")
    assert_equal [], content.dig("_meta", "ui", "csp", "resourceDomains")
    assert_equal [], content.dig("_meta", "ui", "csp", "frameDomains")
    assert_equal [], content.dig("_meta", "ui", "csp", "baseUriDomains")
    assert_equal true, content.dig("_meta", "ui", "prefersBorder")

    html = content["text"]
    assert html.start_with?("<!DOCTYPE html>")
    assert_includes html, "ui/initialize"
    assert_includes html, "ui/notifications/initialized"
    assert_includes html, "ui/notifications/tool-result"
    assert_includes html, "ui/notifications/host-context-changed"
    assert_includes html, "ui/request-display-mode"
    assert_includes html, "ui/open-link"
    assert_includes html, "move_card"
    assert_includes html, "color-scheme"

    # Security invariants: no raw HTML injection sinks or direct network/credential access
    %w[ innerHTML outerHTML insertAdjacentHTML document.write eval( fetch( XMLHttpRequest WebSocket window.open ].each do |forbidden|
      assert_not_includes html, forbidden, "UI HTML must not contain forbidden sink #{forbidden}"
    end

    # Deterministic across reads
    post_modern "resources/read", uri: Mcp::Apps::BOARD_VIEW_URI
    assert_equal html, @response.parsed_body.dig("result", "contents", 0, "text")
  end

  test "board_view returns real system and workflow lanes with bounded data and readable text fallback" do
    cards(:logo).close(user: users(:david))
    cards(:text).postpone(user: users(:david))

    untenanted do
      post mcp_path,
        params: json_rpc("tools/call", params: {
          name: "board_view",
          arguments: { account_id: @account_id, board_id: boards(:writebook).id, limit: 2 }
        }).to_json,
        headers: legacy_headers(@write_token)
    end

    assert_response :success
    result = @response.parsed_body.fetch("result")
    assert_equal false, result["isError"]

    # Human-readable text fallback (not raw JSON dump)
    text = result.dig("content", 0, "text")
    assert_includes text, boards(:writebook).name
    assert_includes text, "Maybe?"
    assert_includes text, "Done"

    structured = result.fetch("structuredContent")
    assert_equal true, structured["can_write"]
    assert_equal true, structured["truncated"]
    assert_equal 2, structured["lanes"].sum { |lane| lane["cards"].size }
    assert_operator structured["total_cards"], :>, 2

    lane_names = structured["lanes"].pluck("name")
    assert_equal "Maybe?", lane_names.first
    assert_includes lane_names, "Not Now"
    assert_equal "Done", lane_names.last
    assert_includes lane_names, columns(:writebook_triage).name

    # No raw HTML description leaked into board_view cards
    structured["lanes"].flat_map { |lane| lane["cards"] }.each do |card|
      assert_not card.key?("description_html")
    end
  end

  test "board_view enforces board access, account binding, and read-only can_write flag" do
    # Jason cannot access Writebook board
    untenanted do
      post mcp_path,
        params: json_rpc("tools/call", params: {
          name: "board_view",
          arguments: { account_id: @account_id, board_id: boards(:writebook).id }
        }).to_json,
        headers: legacy_headers(@read_token)
    end
    assert_response :success
    assert_equal(-32004, @response.parsed_body.dig("error", "code"))

    # Read-only token on an accessible board reports can_write: false
    read_token = identities(:david).access_tokens.create!(description: "David RO", permission: "read").raw_token
    untenanted do
      post mcp_path,
        params: json_rpc("tools/call", params: {
          name: "board_view",
          arguments: { account_id: @account_id, board_id: boards(:writebook).id }
        }).to_json,
        headers: legacy_headers(read_token)
    end
    assert_response :success
    assert_equal false, @response.parsed_body.dig("result", "structuredContent", "can_write")
  end

  private
    def legacy_headers(token)
      { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json", "Authorization" => "Bearer #{token}" }
    end

    def json_rpc(method, params: {}, id: 1)
      { jsonrpc: "2.0", id: id, method: method, params: params }
    end

    def post_modern(method, client_capabilities: {}, **params)
      meta = {
        "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities" => client_capabilities
      }
      body = { jsonrpc: "2.0", id: 1, method: method, params: { _meta: meta }.merge(params) }
      headers = {
        "CONTENT_TYPE" => "application/json",
        "ACCEPT" => "application/json, text/event-stream",
        "Authorization" => "Bearer #{@write_token}",
        "MCP-Protocol-Version" => "2026-07-28",
        "Mcp-Method" => method,
        "Mcp-Name" => params[:name] || params[:uri]
      }.compact

      untenanted do
        post mcp_path, params: body.to_json, headers: headers
      end
    end
end
