require "test_helper"

class McpReviewControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_review = ENV["FIZZY_MCP_REVIEW"]
    @previous_events = ENV["FIZZY_MCP_EVENTS"]
    ENV["FIZZY_MCP_REVIEW"] = nil
    ENV["FIZZY_MCP_EVENTS"] = nil
    @account = accounts(:'37s')
    @board = boards(:writebook)
    @card = cards(:logo)
    @token = fixture_access_token(:davids_api_token)
  end

  teardown do
    ENV["FIZZY_MCP_REVIEW"] = @previous_review
    ENV["FIZZY_MCP_EVENTS"] = @previous_events
  end

  test "review tools stay out of discovery unless explicitly enabled" do
    ENV["FIZZY_MCP_EVENTS"] = "true"

    names = tool_names

    assert_empty names & review_tool_names
    assert Mcp::Events.enabled?
    assert_equal(-32602, rpc("review_queue").dig("error", "code"))
    assert_equal(-32602, rpc("review_configure", columns: configured_columns).dig("error", "code"))
  end

  test "configuration, read-only queue rows and receipts use the authenticated actor" do
    enable_review
    configuration = configure_review
    event = create_event("card_triaged", creator: users(:kevin))
    Mcp::ReviewDeliveryJob.perform_now(event)

    queue = call_tool("review_queue", board_id: @board.id)
    item = queue.fetch("items").find { |row| row.fetch("card_id") == @card.id }

    assert_equal true, queue.fetch("enabled")
    assert_equal configured_columns, queue.fetch("columns")
    assert_equal({ "enabled" => true, "columns" => configured_columns }, configuration)
    assert_equal %w[enabled columns items page next_page].sort, queue.keys.sort
    assert_equal %w[id event_id card_id number title column_id revision owners requested_decision evidence_url updated_at activity creator receipt].sort, item.keys.sort
    assert_equal event.id, item.fetch("event_id")
    assert_equal @card.title, item.fetch("title")
    assert_equal @card.column_id, item.fetch("column_id")
    assert_nil item.fetch("receipt")

    before = [ @card.reload.column_id, @card.closed?, @card.comments.count ]
    receipt = call_tool("review_record", item_id: item.fetch("id"), expected_revision: item.fetch("revision"),
      action: "review", outcome: "Reviewed the current evidence.")
    replay = call_tool("review_record", item_id: item.fetch("id"), expected_revision: "stale-after-receipt",
      action: "review", outcome: "Reviewed the current evidence.")

    assert_equal receipt.fetch("receipt"), replay.fetch("receipt")
    assert_equal users(:david).id, receipt.dig("receipt", "actor", "id")
    assert_equal "review", receipt.dig("receipt", "action")
    assert_equal "Reviewed the current evidence.", receipt.dig("receipt", "outcome")
    assert_equal before, [ @card.reload.column_id, @card.closed?, @card.comments.count ]
    history = call_tool("review_queue", board_id: @board.id, reviewed: true)
    assert_equal receipt.fetch("receipt"), history.fetch("items").sole.fetch("receipt")
  end

  test "explicit completion closes once and a generated event cannot reopen review work" do
    enable_review
    configure_review
    event = create_event("card_triaged", creator: users(:kevin))
    subscription = Mcp::ReviewSubscription.for_grant(Identity::AccessToken.find_honored(@token), @board)
    subscription.receive(event)
    subscription.receive(event)
    item = call_tool("review_queue", board_id: @board.id).fetch("items").sole

    completion = { item_id: item.fetch("id"), expected_revision: item.fetch("revision"), action: "complete", outcome: "Approved and completed.", blocker: "" }
    receipt = call_tool("review_record", **completion)
    assert_equal receipt, call_tool("review_record", **completion)
    assert_equal 1, @card.events.where(action: "card_closed").count
    assert_equal(-32602, rpc("review_record", **completion.merge(outcome: "A different outcome")).dig("error", "code"))

    assert_equal "complete", receipt.dig("receipt", "action")
    assert @card.reload.closed?
    assert_equal 1, Mcp::ReviewItem.where(review_subscription: subscription, card: @card).count
    closed_event = @card.events.where(action: "card_closed").order(:id).last
    subscription.receive(closed_event)
    assert_empty Mcp::ReviewItem.pending.where(review_subscription: subscription)
    assert_equal 1, Mcp::ReviewItem.reviewed.where(review_subscription: subscription).count
  end

  test "another grant cannot see or claim a receipt or set its actor" do
    enable_review
    configure_review
    Mcp::ReviewSubscription.deliver(create_event("card_triaged", creator: users(:kevin)))
    item = call_tool("review_queue").fetch("items").sole
    decision = { item_id: item.fetch("id"), expected_revision: item.fetch("revision"), action: "review", outcome: "Checked" }
    assert_equal(-32602, rpc("review_record", **decision, actor: users(:kevin).id).dig("error", "code"))
    assert_equal(-32602, rpc("review_record", **decision, evidence_url: "https://example.org").dig("error", "code"))
    token = @token
    @token = identities(:kevin).access_tokens.create!(description: "Other reviewer", permission: "write").raw_token
    configure_review
    assert_empty call_tool("review_queue").fetch("items")
    assert_equal(-32004, rpc("review_record", **decision).dig("error", "code"))
    @token = token
    assert_equal users(:david).id, call_tool("review_record", **decision).dig("receipt", "actor", "id")
    assert_equal 1, Mcp::ReviewItem.reviewed.count
  end

  test "a newer lane or comment blocks action even before the delivery job runs" do
    enable_review
    configure_review
    Mcp::ReviewSubscription.deliver(create_event("card_triaged", creator: users(:kevin)))
    item = call_tool("review_queue").fetch("items").sole
    Current.with(user: users(:kevin)) { @card.comments.create!(body: "Hold for another review") }
    args = { item_id: item.fetch("id"), action: "complete", outcome: "Ready" }
    assert_equal(-32009, rpc("review_record", **args, expected_revision: @card.reload.updated_at.utc.iso8601(6)).dig("error", "code"))
    Current.with(user: users(:kevin)) { @card.triage_into(columns(:writebook_on_hold)) }
    assert_empty call_tool("review_queue").fetch("items")
    assert_equal(-32009, rpc("review_record", **args, expected_revision: item.fetch("revision")).dig("error", "code"))
    assert @card.reload.open?
    assert_empty Mcp::ReviewItem.reviewed
  end

  test "read-only clients cannot configure or act and column choices cannot escape a board" do
    enable_review
    assert_empty review_tool_names - tool_names
    assert_equal(-32602, rpc("review_configure", columns: configured_columns.merge("recheck" => configured_columns["waiting"])).dig("error", "code"))
    foreign = boards(:private).columns.create!(name: "Other", color: Color::COLORS.first.value)
    assert_equal(-32602, rpc("review_configure", columns: configured_columns.merge("decision" => foreign.id)).dig("error", "code"))
    @token = identities(:david).access_tokens.create!(description: "Reader", permission: "read").raw_token
    assert_equal [ "review_queue" ], tool_names & review_tool_names
    assert rpc("review_configure", columns: configured_columns).dig("result", "isError")
    assert rpc("review_record", action: "complete").dig("result", "isError")
    assert_empty Mcp::ReviewSubscription.all
  end

  test "late event delivery does not replace the latest item for a card" do
    enable_review
    configure_review
    older = create_event("card_triaged", creator: users(:kevin))
    newer = create_event("card_triaged", creator: users(:kevin))
    subscription = Mcp::ReviewSubscription.for_grant(Identity::AccessToken.find_honored(@token), @board)

    subscription.receive(newer)
    subscription.receive(older)
    subscription.receive(newer)
    items = call_tool("review_queue", board_id: @board.id).fetch("items")

    assert_equal [ newer.id ], items.pluck("event_id")
    assert_equal @card.reload.column_id, items.sole.fetch("column_id")
    assert_equal 1, Mcp::ReviewItem.pending.where(review_subscription: subscription, card: @card).count
  end

  test "hand back moves to the configured in-progress lane and stale actions fail" do
    enable_review
    configure_review
    event = create_event("card_triaged", creator: users(:kevin))
    subscription = Mcp::ReviewSubscription.for_grant(Identity::AccessToken.find_honored(@token), @board)
    subscription.receive(event)
    item = call_tool("review_queue", board_id: @board.id).fetch("items").sole

    error = rpc("review_record", item_id: item.fetch("id"), expected_revision: "stale-revision",
      action: "hand_back", outcome: "Needs more work.").fetch("error")

    assert_equal(-32009, error.fetch("code"))
    assert_not_equal columns(:writebook_in_progress).id, @card.reload.column_id
    receipt = call_tool("review_record", item_id: item.fetch("id"), expected_revision: item.fetch("revision"),
      action: "hand_back", outcome: "Needs more work.", blocker: "Missing evidence")
    assert_equal columns(:writebook_in_progress).id, @card.reload.column_id
    assert_equal "Missing evidence", receipt.dig("receipt", "blocker")
  end

  test "reconciliation finds committed events and stops after grant revocation" do
    enable_review
    configure_review
    event = create_event("card_triaged", creator: users(:kevin))

    reconciled = call_tool("review_reconcile", board_id: @board.id)
    assert_nil reconciled.fetch("next_event_id")
    assert_equal [ event.id ], call_tool("review_queue", board_id: @board.id).fetch("items").pluck("event_id")

    accesses(:writebook_david).destroy!
    denied = rpc("review_queue", board_id: @board.id).fetch("error")
    assert_equal(-32004, denied.fetch("code"))
    assert_equal 1, Mcp::ReviewItem.count
  end

  test "configuration and queue reject a board outside the authenticated account" do
    enable_review

    [ "review_configure", "review_queue", "review_reconcile" ].each do |tool|
      assert_equal(-32004, rpc(tool, account_id: accounts(:initech).external_account_id.to_s,
        board_id: boards(:miltons_wish_list).id).dig("error", "code"), tool)
    end
  end

  private
    def review_tool_names
      %w[ review_configure review_queue review_reconcile review_record ]
    end

    def tool_names
      rpc("tools/list").dig("result", "tools").pluck("name")
    end

    def enable_review
      ENV["FIZZY_MCP_REVIEW"] = "true"
    end

    def configured_columns
      {
        "decision" => columns(:writebook_triage).id,
        "recheck" => columns(:writebook_review).id,
        "waiting" => columns(:writebook_on_hold).id,
        "in_progress" => columns(:writebook_in_progress).id
      }
    end

    def configure_review
      call_tool("review_configure", board_id: @board.id, columns: configured_columns)
    end

    def create_event(action, creator:)
      Current.with(account: @account, user: creator) do
        @card.triage_into(columns(:writebook_triage))
        @card.events.where(action: action).reverse_chronologically.first!
      end
    end

    def rpc(name, **arguments)
      args = { account_id: @account.external_account_id.to_s, board_id: @board.id }.merge(arguments)
      untenanted do
        post mcp_path, params: { jsonrpc: "2.0", id: 1, method: name == "tools/list" ? name : "tools/call",
          params: name == "tools/list" ? {} : { name:, arguments: args } },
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
