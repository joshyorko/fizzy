require "test_helper"
require_relative "../test_helpers/mcp_review_test_helper"

class McpAppsControllerTest < ActionDispatch::IntegrationTest
  include McpReviewTestHelper

  setup do
    @write_token = fixture_access_token(:davids_api_token)
    @read_token = fixture_access_token(:jasons_api_token)
    @account_id = accounts(:"37s").external_account_id.to_s
  end

  test "discovery and modern server/discover advertise io.modelcontextprotocol/ui extension" do
    untenanted { get mcp_discovery_path }
    assert_response :success
    assert_equal [ "text/html;profile=mcp-app" ],
      response.parsed_body.dig("capabilities", "extensions", "io.modelcontextprotocol/ui", "mimeTypes")

    post_modern "server/discover", token: @write_token, ui: true
    assert_response :success
    assert_equal [ "text/html;profile=mcp-app" ],
      response.parsed_body.dig("result", "capabilities", "extensions", "io.modelcontextprotocol/ui", "mimeTypes")
  end

  test "modern headless clients omit ui metadata and ui resources while keeping structured fallback" do
    post_modern "tools/list", token: @write_token, ui: false
    assert_response :success
    tools = response.parsed_body.dig("result", "tools")
    tools.each do |tool|
      assert_nil tool.dig("_meta", "ui"), "Headless client should not receive _meta.ui for #{tool['name']}"
    end

    post_modern "resources/list", token: @write_token, ui: false
    assert_response :success
    uris = response.parsed_body.dig("result", "resources").pluck("uri")
    assert_not_includes uris, Mcp::Apps::BOARD_APP_URI

    post_modern "tools/call",
      params: { name: "card_show", arguments: { account_id: @account_id, card_id: cards(:logo).id } },
      token: @write_token,
      ui: false
    assert_response :success
    result = response.parsed_body.fetch("result")
    assert result.dig("content", 0, "text").present?
    assert_equal cards(:logo).title, result.dig("structuredContent", "card", "title")
  end

  test "modern ui-capable clients negotiate ui metadata and read static csp-protected html bundle" do
    post_modern "tools/list", token: @write_token, ui: true
    assert_response :success
    tools = response.parsed_body.dig("result", "tools")

    Mcp::Apps::UI_TOOLS.each do |tool_name|
      tool = tools.find { |entry| entry["name"] == tool_name }
      assert_equal Mcp::Apps::BOARD_APP_URI, tool.dig("_meta", "ui", "resourceUri")
      assert_equal Mcp::Apps::BOARD_APP_URI, tool.dig("_meta", "openai/outputTemplate")
      assert_equal %w[ model app ], tool.dig("_meta", "ui", "visibility")
    end

    post_modern "resources/list", token: @write_token, ui: true
    assert_response :success
    ui_resource = response.parsed_body.dig("result", "resources").find { |entry| entry["uri"] == Mcp::Apps::BOARD_APP_URI }
    assert_not_nil ui_resource
    assert_equal Mcp::Apps::MIME_TYPE, ui_resource["mimeType"]
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "connectDomains")
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "resourceDomains")
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "frameDomains")
    assert_equal [], ui_resource.dig("_meta", "ui", "csp", "baseUriDomains")

    post_modern "resources/read", params: { uri: Mcp::Apps::BOARD_APP_URI }, token: @write_token, ui: true
    assert_response :success
    result = response.parsed_body.fetch("result")
    assert_equal "public", result["cacheScope"]
    assert_operator result["ttlMs"], :>, 0

    content = result.dig("contents", 0)
    assert_equal Mcp::Apps::BOARD_APP_URI, content["uri"]
    assert_equal Mcp::Apps::MIME_TYPE, content["mimeType"]
    assert_equal [], content.dig("_meta", "ui", "csp", "connectDomains")
    assert_equal true, content.dig("_meta", "ui", "prefersBorder")

    html = content["text"]
    assert_includes html, "<!DOCTYPE html>"
    assert_includes html, "Content-Security-Policy"
    assert_includes html, "ui/initialize"
    assert_includes html, "ui/notifications/tool-result"
    assert_includes html, "ui/request-display-mode"

    # Zero private data or tokens in cached UI bundle
    assert_not_includes html, @write_token
    assert_not_includes html, identities(:david).email_address
    assert_not_includes html, accounts(:"37s").name
    assert_not_includes html, boards(:writebook).name
  end

  test "tool results advertise read-only vs read-write capability metadata for ui" do
    david_read_token = identities(:david).access_tokens.create!(description: "David read-only", permission: "read").raw_token

    post_modern "tools/call",
      params: { name: "card_show", arguments: { account_id: @account_id, card_id: cards(:logo).id } },
      token: david_read_token,
      ui: true
    assert_response :success
    assert_equal false, response.parsed_body.dig("result", "_meta", "fizzy/capabilities", "write")
    assert_equal accounts(:"37s").id, response.parsed_body.dig("result", "_meta", "fizzy/context", "account_id")

    post_modern "tools/call",
      params: { name: "card_show", arguments: { account_id: @account_id, card_id: cards(:logo).id } },
      token: @write_token,
      ui: true
    assert_response :success
    assert_equal true, response.parsed_body.dig("result", "_meta", "fizzy/capabilities", "write")
  end

  test "card show finds the grant's exact pending item beyond the first queue page" do
    with_pending_review do |subscription|
      card = cards(:logo)
      item = subscription.items.pending.sole
      Current.with(user: users(:kevin)) do
        25.times do |index|
          other = card.board.cards.create!(title: "Newer request #{index}", creator: Current.user, status: "published")
          other.triage_into(columns(:writebook_review))
          subscription.receive(other.events.reverse_chronologically.first)
        end
      end
      post_modern "tools/call", params: { name: "review_queue", arguments: { account_id: @account_id, board_id: card.board_id } },
        token: @write_token, ui: true
      queue = response.parsed_body.dig("result", "structuredContent")
      assert_equal 2, queue.fetch("next_page")
      assert_not_includes queue.fetch("items").pluck("id"), item.id

      assert_equal({ "id" => item.id, "card_id" => card.id, "revision" => card.reload.updated_at.utc.iso8601(6),
        "handoff" => columns(:writebook_in_progress).name }, pending_review(card))
      assert_not_includes response.parsed_body.fetch("result").except("_meta").to_json, item.id
      assert_nil pending_review(cards(:layout))
      assert_nil pending_review(card, ui: false)
      other_grant = identities(:david).access_tokens.create!(description: "Other grant", permission: "write")
      assert_nil pending_review(card, token: other_grant.raw_token)
      Current.with(user: users(:kevin)) { card.update!(title: "New evidence") }
      assert_nil pending_review(card), "Undelivered newer activity invalidates the previous item"
      subscription.receive(subscription.latest_activity(card))
      replacement = pending_review(card)
      assert_not_equal item.id, replacement.fetch("id")
      post_modern "tools/call", token: @write_token, ui: true, params: { name: "review_record", arguments: {
        account_id: @account_id, board_id: card.board_id, item_id: item.id, expected_revision: replacement.fetch("revision"),
        action: "complete", outcome: "Stale approval"
      } }
      assert_equal(-32009, response.parsed_body.dig("error", "code"))
      assert_equal replacement, pending_review(card)
      assert card.reload.open?
    end
  end

  test "card show omits review controls when disabled, read only, reviewed or closed" do
    prior = ENV["FIZZY_MCP_READ_ONLY"]
    with_pending_review do |subscription|
      card = cards(:logo)
      ENV["FIZZY_MCP_REVIEW"] = nil
      assert_nil pending_review(card)
      ENV["FIZZY_MCP_REVIEW"] = "true"
      ENV["FIZZY_MCP_READ_ONLY"] = "true"
      assert_nil pending_review(card)
      ENV["FIZZY_MCP_READ_ONLY"] = prior
      item = subscription.items.pending.sole
      subscription.record(item_id: item.id, actor: users(:david), expected_revision: card.reload.updated_at.utc.iso8601(6),
        action: "review", outcome: "Checked", blocker: "")
      assert_nil pending_review(card)
      Current.with(user: users(:kevin)) { card.triage_into(columns(:writebook_on_hold)) }
      subscription.reconcile!
      assert pending_review(card)
      Current.with(user: users(:kevin)) { card.close }
      assert_nil pending_review(card)
    end
  ensure
    ENV["FIZZY_MCP_READ_ONLY"] = prior
  end

  test "canonical edit data is private to writable UI calls and follows server read-only mode" do
    card = cards(:logo)
    card.update!(description: "<p>Keep <strong>formatting</strong></p>")
    params = { name: "card_show", arguments: { account_id: @account_id, card_id: card.id } }
    previous = ENV["FIZZY_MCP_READ_ONLY"]

    post_modern "tools/call", params: params, token: @write_token, ui: true
    result = response.parsed_body.fetch("result")
    assert_equal card.reload.description.body.to_html, result.dig("_meta", "fizzy/editHtml")
    assert_not_includes result.except("_meta").to_json, "fizzy/editHtml"

    post_modern "tools/call", params: params, token: @write_token, ui: false
    assert_nil response.parsed_body.dig("result", "_meta", "fizzy/editHtml")

    ENV["FIZZY_MCP_READ_ONLY"] = "true"
    post_modern "tools/call", params: params, token: @write_token, ui: true
    meta = response.parsed_body.fetch("result").fetch("_meta")
    assert_equal false, meta.dig("fizzy/capabilities", "write")
    assert_nil meta["fizzy/editHtml"]
  ensure
    ENV["FIZZY_MCP_READ_ONLY"] = previous
  end

  test "the workspace returns its own fullscreen resource, drawn with Fizzy's stylesheets and nothing external" do
    post_modern "resources/read", params: { uri: Mcp::Apps::LAUNCH_URI }, token: @write_token, ui: true
    assert_response :success

    content = response.parsed_body.dig("result", "contents", 0)
    assert_equal Mcp::Apps::LAUNCH_URI, content["uri"]
    assert_equal "fullscreen", content.dig("_meta", "openai/ui", "preferredDisplayMode")
    assert_includes content["text"], ".cards__expander"
    assert_includes content["text"], ".icon--golden-ticket"
    assert_no_match(/@import|url\((?!"data:image\/)/, content["text"])
  end

  test "card details reach only the widget, for the cards in the result" do
    params = { name: "card_list", arguments: { account_id: @account_id, board_id: boards(:writebook).id } }
    post_modern "tools/call", params: params, token: @write_token, ui: true
    result = response.parsed_body.fetch("result")
    details = result.dig("_meta", "fizzy/cards")
    assert_equal result.dig("structuredContent", "cards").pluck("id").sort, details.keys.sort

    logo = details.fetch(cards(:logo).id)
    assert_equal({ "id" => cards(:logo).creator.id, "name" => cards(:logo).creator.name }, logo["creator"])
    assert_equal cards(:logo).comments.by_user.count, logo["comments"]
    assert_nil logo["stamp"]
    assert_equal cards(:shipping).closed_by.familiar_name, details.dig(cards(:shipping).id, "stamp", "by")
    assert_not_includes result.except("_meta").to_json, "fizzy/cards"

    post_modern "tools/call", params: params, token: @write_token, ui: false
    assert_nil response.parsed_body.dig("result", "_meta", "fizzy/cards")
  end

  test "listing more cards does not count comments card by card" do
    params = { name: "card_list", arguments: { account_id: @account_id, board_id: boards(:writebook).id } }
    assert_queries_match(/COUNT.*"?comments"?.*GROUP BY/im, count: 1) do
      post_modern "tools/call", params: params, token: @write_token, ui: true
    end
  end

  test "Fizzy's own pages never load the widget's stylesheet" do
    sign_in_as :david
    get board_path(boards(:writebook))
    assert_response :success
    assert_no_match(/board_app/, response.body)
  end

  test "unknown ui resource uri fails cleanly on modern and legacy protocols" do
    post_modern "resources/read", params: { uri: "ui://fizzy/does-not-exist" }, token: @write_token, ui: true
    assert_response :success
    assert_equal(-32602, response.parsed_body.dig("error", "code"))

    untenanted do
      post mcp_path,
        params: { jsonrpc: "2.0", id: 1, method: "resources/read", params: { uri: "ui://fizzy/does-not-exist" } }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json", "Authorization" => "Bearer #{@write_token}" }
    end
    assert_response :success
    assert_equal(-32004, response.parsed_body.dig("error", "code"))
  end

  private
    def pending_review(card, token: @write_token, ui: true)
      post_modern("tools/call", params: { name: "card_show", arguments: { account_id: @account_id, card_id: card.id } }, token:, ui:)
      response.parsed_body.fetch("result").fetch("_meta")["fizzy/pendingReview"]
    end

    def post_modern(method, params: {}, token:, ui: false)
      capabilities = ui ? { "extensions" => { Mcp::Apps::EXTENSION_ID => { "mimeTypes" => [ Mcp::Apps::MIME_TYPE ] } } } : {}
      body = {
        jsonrpc: "2.0",
        id: 1,
        method: method,
        params: {
          _meta: {
            "io.modelcontextprotocol/protocolVersion" => Mcp::Server::PROTOCOL_VERSION,
            "io.modelcontextprotocol/clientCapabilities" => capabilities
          }
        }.merge(params)
      }
      headers = {
        "CONTENT_TYPE" => "application/json",
        "ACCEPT" => "application/json, text/event-stream",
        "Authorization" => "Bearer #{token}",
        "MCP-Protocol-Version" => Mcp::Server::PROTOCOL_VERSION,
        "Mcp-Method" => method,
        "Mcp-Name" => params[:name] || params[:uri]
      }.compact

      untenanted { post mcp_path, params: body.to_json, headers: headers }
    end
end
