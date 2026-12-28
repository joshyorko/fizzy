require "test_helper"

class McpWritesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @token = fixture_access_token(:davids_api_token)
    @account = accounts(:'37s')
    @board = boards(:writebook)
    @card = cards(:logo)
  end

  test "card revisions reject stale edits, moves and checklist changes with recovery data" do
    step = @card.steps.create!(content: "Synthetic revision step")
    revision = call_tool("card_show", card_id: @card.id).dig("card", "revision")
    @token = identities(:kevin).access_tokens.create!(description: "Concurrent writer", permission: "write").raw_token
    updated = travel 1.second do
      call_tool("card_update", card_id: @card.id, title: "Changed by another operator", expected_revision: revision)
    end
    current_revision = updated.dig("card", "revision")
    assert_not_equal revision, current_revision

    @token = fixture_access_token(:davids_api_token)
    [
      [ "card_update", { title: "Stale edit" } ],
      [ "move_card", { target: "done" } ],
      [ "step_update", { step_id: step.id, completed: true } ]
    ].each do |tool, changes|
      error = rpc(tool, card_id: @card.id, **changes, expected_revision: revision).fetch("error")
      assert_equal(-32009, error.fetch("code"), tool)
      assert_equal "revision_conflict", error.dig("data", "type")
      assert_equal current_revision, error.dig("data", "current_revision")
      assert_includes error.dig("data", "recovery"), "Read the card again"
    end
  end

  test "move and undo use the revision returned by each move" do
    before = call_tool("card_show", card_id: @card.id).dig("card", "revision")
    moved = call_tool("move_card", card_id: @card.id, target: "done", expected_revision: before)
    moved_revision = moved.dig("card", "revision")
    assert_equal call_tool("card_show", card_id: @card.id).dig("card", "revision"), moved_revision
    undone = call_tool("move_card", card_id: @card.id, target: "review", expected_revision: moved_revision)

    assert_not_equal before, moved_revision
    assert_not_equal moved_revision, undone.dig("card", "revision")
  end

  test "create and comment retries return one resource per actor and reject key reuse" do
    attributes = { board_id: @board.id, title: "Idempotent card", idempotency_key: "same-create" }
    card = call_tool("card_create", **attributes).fetch("card")
    replay = call_tool("card_create", **attributes).fetch("card")
    assert_equal card.fetch("id"), replay.fetch("id")
    assert_equal card.fetch("revision"), replay.fetch("revision")
    assert_equal 1, @board.cards.where(title: "Idempotent card").count

    comment_args = { card_id: card.fetch("id"), body: "One comment", idempotency_key: "same-comment" }
    comment = call_tool("comment_create", **comment_args).fetch("comment")
    replayed_comment = call_tool("comment_create", **comment_args).fetch("comment")
    assert_equal comment.fetch("id"), replayed_comment.fetch("id")
    assert_equal 1, Card.find(card.fetch("id")).comments.where(creator: users(:david)).count

    error = rpc("comment_create", **comment_args.merge(body: "Different comment")).fetch("error")
    assert_equal(-32602, error.fetch("code"))
    assert_includes error.fetch("message"), "already used with different input"
    assert_equal 1, Card.find(card.fetch("id")).comments.where(creator: users(:david)).count
    assert_not_includes Mcp::WriteReceipt.last.attributes.to_json, "One comment"
  end

  test "idempotency keys are scoped by authenticated actor and replay checks current access" do
    attributes = { board_id: @board.id, title: "Actor scoped card", idempotency_key: "actor-key" }
    first = call_tool("card_create", **attributes).fetch("card")

    @token = identities(:kevin).access_tokens.create!(description: "Second actor", permission: "write").raw_token
    second = call_tool("card_create", **attributes).fetch("card")
    assert_not_equal first.fetch("id"), second.fetch("id")

    accesses(:writebook_kevin).destroy!
    error = rpc("card_create", **attributes).fetch("error")
    assert_equal(-32004, error.fetch("code"))
  end

  private
    def rpc(name, **arguments)
      params = { name: name, arguments: { account_id: @account.id }.merge(arguments) }
      untenanted do
        post mcp_path, params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: params },
          headers: { "Authorization" => "Bearer #{@token}" }, as: :json
      end
      assert_response :success
      response.parsed_body
    end

    def call_tool(name, **arguments)
      result = rpc(name, **arguments)
      assert_nil result["error"], result["error"].inspect
      result.fetch("result").fetch("structuredContent")
    end
end
