require "test_helper"
require_relative "../test_helpers/mcp_confirmation_test_helper"

class McpConfirmationControllerTest < ActionDispatch::IntegrationTest
  include McpConfirmationTestHelper

  setup do
    @token = fixture_access_token(:davids_api_token)
    @account = accounts(:'37s')
    @board = boards(:writebook)
  end

  test "2026-07-28 elicitation confirms the exact request before dispatch" do
    arguments = {
      account_id: @account.external_account_id.to_s, board_id: @board.id,
      signed_id: "synthetic-signed-id", private_note: "private-canary"
    }
    result = mcp_confirmation_request("board_publish", arguments)

    assert_response :success
    input = result.dig("result", "inputRequests", "confirmation")
    assert_equal "input_required", result.dig("result", "resultType")
    assert_equal "elicitation/create", input["method"]
    assert_includes input.dig("params", "message"), @board.id
    assert_includes input.dig("params", "message"), "Publish board"
    assert_not_includes input.dig("params", "message"), "private-canary"
    assert_not_includes input.dig("params", "message"), "signed_id"
    assert_not @board.reload.published?

    reordered_arguments = {
      private_note: arguments[:private_note], signed_id: arguments[:signed_id],
      board_id: arguments[:board_id], account_id: arguments[:account_id]
    }
    confirmed = retry_mcp_confirmation("board_publish", reordered_arguments, result.dig("result", "requestState"))
    assert_equal true, confirmed.dig("result", "structuredContent", "published")
    assert @board.reload.published?

    replay = retry_mcp_confirmation("board_publish", reordered_arguments, result.dig("result", "requestState"))
    assert_equal(-32602, replay.dig("error", "code"))
  end

  test "OpenAI forms require both capabilities and cannot switch form protocols on retry" do
    arguments = { account_id: @account.id, board_id: @board.id }
    extensions = { "openai/elicitation" => { form: {} } }
    request = { name: "board_publish", arguments: arguments }
    missing = mcp_confirmation_post("tools/call", **request, client_capabilities: { extensions: extensions })
    assert_equal(-32602, missing.dig("error", "code"))

    capabilities = { elicitation: { form: {} }, extensions: extensions }
    challenge = mcp_confirmation_post("tools/call", **request, client_capabilities: capabilities).fetch("result")
    form = challenge.dig("inputRequests", "confirmation", "params")
    assert_equal({ "type" => "object", "properties" => {} }, form["requestedSchema"])
    assert_equal [ "confirmed" ], form.dig("_meta", "openai/elicitation", "requestedSchema", "required")
    answer = { requestState: challenge.fetch("requestState"),
      inputResponses: { confirmation: { action: "accept", content: { confirmed: true } } } }
    rejected = mcp_confirmation_post("tools/call", **request, **answer)
    assert_equal(-32602, rejected.dig("error", "code"))
    assert_not @board.reload.published?
    accepted = mcp_confirmation_post("tools/call", **request, **answer, client_capabilities: capabilities)
    assert_equal true, accepted.dig("result", "structuredContent", "published")
  end

  test "tampered state is rejected without dispatch" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)
    state = required.dig("result", "requestState")

    rejected = retry_mcp_confirmation("board_publish", arguments, "#{state}tampered")
    assert_equal(-32602, rejected.dig("error", "code"))
    assert_not @board.reload.published?
  end

  test "malformed state is rejected and missing elicitation on retry fails closed" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)

    malformed = retry_mcp_confirmation("board_publish", arguments, { invalid: true })
    assert_equal(-32602, malformed.dig("error", "code"))

    without_capability = mcp_confirmation_post("tools/call", name: "board_publish", arguments: arguments,
      requestState: required.dig("result", "requestState"),
      inputResponses: { confirmation: { action: "accept", content: { confirmed: true } } },
      client_capabilities: {})
    assert_equal(-32602, without_capability.dig("error", "code"))
    assert_not @board.reload.published?
  end

  test "expired state is rejected" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)
    travel Mcp::Confirmation::LIFETIME + 1.second do
      rejected = retry_mcp_confirmation("board_publish", arguments, required.dig("result", "requestState"))
      assert_equal(-32602, rejected.dig("error", "code"))
    end
    assert_not @board.reload.published?
  end

  test "issuing confirmation removes expired state" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    token = Identity::AccessToken.find_honored(@token)
    Mcp::Confirmation.create!(access_token_id: token.id, identity_id: token.identity_id,
      account_key: @account.external_account_id.to_s, tool_name: "board_publish",
      arguments_digest: "expired-state", expires_at: 1.second.ago)

    Mcp::Confirmation.issue!(access_token: token, account_id: @account.external_account_id.to_s,
      name: "board_publish", arguments: arguments)
    assert_equal 1, Mcp::Confirmation.count
  end

  test "decline consumes state and replay cannot dispatch" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)
    state = required.dig("result", "requestState")

    declined = retry_mcp_confirmation("board_publish", arguments, state, action: "decline")
    assert_equal true, declined.dig("result", "isError")
    replay = retry_mcp_confirmation("board_publish", arguments, state)
    assert_equal(-32602, replay.dig("error", "code"))
    assert_not @board.reload.published?
  end

  test "write scope is checked again on retry" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)
    Identity::AccessToken.find_honored(@token).update!(permission: "read")

    rejected = retry_mcp_confirmation("board_publish", arguments, required.dig("result", "requestState"))
    assert_equal true, rejected.dig("result", "isError")
    assert_match "Insufficient scope", rejected.dig("result", "content", 0, "text")
    assert_not @board.reload.published?
  end

  test "state cannot be replayed for another account target" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    required = mcp_confirmation_request("board_publish", arguments)
    arguments[:account_id] = (@account.external_account_id + 1).to_s

    rejected = retry_mcp_confirmation("board_publish", arguments, required.dig("result", "requestState"))
    assert_equal(-32602, rejected.dig("error", "code"))
    assert_not @board.reload.published?
  end

  test "legacy calls fail closed without elicitation" do
    arguments = { account_id: @account.external_account_id.to_s, board_id: @board.id }
    untenanted do
      post mcp_path, params: {
        jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "board_publish", arguments: arguments }
      }.to_json, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{@token}" }
    end

    assert_response :success
    assert_equal(-32602, response.parsed_body.dig("error", "code"))
    assert_not @board.reload.published?
    assert_equal 0, Mcp::Confirmation.count
  end
end
