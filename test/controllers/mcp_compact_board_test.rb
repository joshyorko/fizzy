require "test_helper"

class McpCompactBoardTest < ActionDispatch::IntegrationTest
  setup do
    @account = accounts(:'37s')
    @board = boards(:writebook)
    @user = users(:david)
    @token = fixture_access_token(:davids_api_token)
    @account_id = @account.external_account_id.to_s
  end

  test "default card list remains the full legacy response" do
    payload = call_tool("card_list", board_id: @board.id)

    assert_equal %w[cards next_page page], payload.keys.sort
    card = payload.fetch("cards").find { |row| row.fetch("id") == cards(:logo).id }
    assert_equal %w[assignees board column created_at description description_html golden id image last_active_at number revision status steps tags title url], card.keys.sort
    assert_equal cards(:logo).description.to_plain_text, card.fetch("description")
    assert_equal @board.id, card.dig("board", "id")
  end

  test "compact rows preserve triage facts and emit one board summary per board" do
    card = cards(:logo)
    other_board = nil
    Current.with(account: @account, user: @user) do
      card.gild unless card.golden?
      card.toggle_assignment(@user) unless card.assigned_to?(@user)
      tag = @account.tags.find_or_create_by!(title: "compact-review")
      card.taggings.find_or_create_by!(tag: tag)
      card.steps.create!(content: "One complete", completed: true)
      card.steps.create!(content: "One open", completed: false)
      other_board = Board.create!(name: "Compact synthetic board", creator: @user)
      other_board.cards.create!(creator: @user, title: "Second board card", status: "published")
    end

    filters = { board_ids: [ @board.id, other_board.id ], sorted_by: "oldest" }
    full = call_tool("card_list", **filters).fetch("cards").index_by { |row| row.fetch("id") }
    compact = call_tool("card_list", **filters, projection: "compact")

    assert_equal %w[boards cards next_page page projection], compact.keys.sort
    assert_equal "compact", compact.fetch("projection")
    assert_equal [ @board.id, other_board.id ].sort, compact.fetch("boards").pluck("id").sort
    assert_equal compact.fetch("boards").pluck("id").uniq, compact.fetch("boards").pluck("id")
    assert_equal %w[id name url], compact.fetch("boards").first.keys.sort
    compact.fetch("cards").each do |row|
      assert_equal %w[assignees board_id column_id completed_step_count created_at fingerprint golden id last_active_at number revision status step_count tags title url], row.keys.sort
      legacy = full.fetch(row.fetch("id"))
      assert_equal legacy.values_at("id", "number", "title", "url", "status", "golden", "created_at", "last_active_at", "revision"),
        row.values_at("id", "number", "title", "url", "status", "golden", "created_at", "last_active_at", "revision")
      assert_equal legacy.dig("board", "id"), row.fetch("board_id")
      assert_equal legacy.dig("column", "id").to_s, row.fetch("column_id").to_s
      assert_equal legacy.fetch("assignees").pluck("id", "name"), row.fetch("assignees").pluck("id", "name")
      assert_equal legacy.fetch("tags"), row.fetch("tags")
      assert_equal legacy.fetch("steps").size, row.fetch("step_count")
      assert_equal legacy.fetch("steps").count { |step| step.fetch("completed") }, row.fetch("completed_step_count")
      assert_kind_of String, row.fetch("fingerprint")
      assert row.fetch("fingerprint").present?
    end
  end

  test "compact projection applies the normal column and tag filters" do
    Current.with(account: @account, user: @user) do
      tag = @account.tags.find_or_create_by!(title: "compact-filter")
      cards(:logo).taggings.find_or_create_by!(tag: tag)
      cards(:text).taggings.find_or_create_by!(tag: tag)
    end

    rows = call_tool("card_list", board_id: @board.id, column_id: columns(:writebook_triage).id,
      tag: "#compact-filter", projection: "compact").fetch("cards")

    assert_equal [ cards(:logo).id ], rows.pluck("id")
    assert_equal columns(:writebook_triage).id, rows.sole.fetch("column_id")
    assert_includes rows.sole.fetch("tags"), "#compact-filter"
  end

  test "compact fingerprints change when visible related names change without touching the card" do
    card = cards(:logo)
    Current.with(account: @account, user: @user) do
      card.toggle_assignment(@user) unless card.assigned_to?(@user)
      tag = @account.tags.find_or_create_by!(title: "before-compact-rename")
      card.taggings.find_or_create_by!(tag: tag)
    end
    first = compact_row(card.id)
    revision = first.fetch("revision")

    Current.with(account: @account, user: @user) do
      @user.update!(name: "Compact reviewer renamed")
      @account.tags.find_by!(title: "before-compact-rename").update!(title: "after-compact-rename")
    end
    second = compact_row(card.id)

    assert_equal revision, second.fetch("revision")
    assert_not_equal first.fetch("fingerprint"), second.fetch("fingerprint")
    assert_includes second.fetch("assignees").pluck("name"), "Compact reviewer renamed"
    assert_includes second.fetch("tags"), "#after-compact-rename"
  end

  test "compact delta returns changed rows, current order, and only missing identifiers" do
    first_page = call_tool("card_list", board_id: @board.id, projection: "compact", limit: 2, page: 1)
    known = first_page.fetch("cards").map { |row| { id: row.fetch("id"), fingerprint: row.fetch("fingerprint") } }
    unchanged_id = known.first.fetch(:id)
    changed_id = known.last.fetch(:id)
    hidden_id = cards(:radio).id
    Current.with(account: @account, user: @user) { Card.find(changed_id).update!(title: "Changed compact title") }

    delta = call_tool("card_list", board_id: @board.id, projection: "compact", known: known + [ { id: hidden_id, fingerprint: "0" * 64 } ],
      limit: 2, page: 1)

    assert_equal %w[boards missing next_page order page projection cards].sort, delta.keys.sort
    assert_equal [ changed_id, unchanged_id ], delta.fetch("order")
    assert_equal [ changed_id ], delta.fetch("cards").pluck("id")
    assert_not_includes delta.fetch("cards").pluck("id"), unchanged_id
    assert_includes delta.fetch("missing"), hidden_id
    assert_equal [ hidden_id ], delta.fetch("missing").select { |id| id == hidden_id }
    assert_equal %w[id name url], delta.fetch("boards").sole.keys.sort
  end

  test "compact delta reports page exits and preserves pagination order" do
    page_one = call_tool("card_list", board_id: @board.id, projection: "compact", limit: 1, page: 1)
    old_id = page_one.fetch("cards").sole.fetch("id")
    known = page_one.fetch("cards").map { |row| { id: row.fetch("id"), fingerprint: row.fetch("fingerprint") } }

    page_two = call_tool("card_list", board_id: @board.id, projection: "compact", known: known, limit: 1, page: 2)

    assert_equal [ old_id ], page_two.fetch("missing")
    assert_equal page_two.fetch("cards").pluck("id"), page_two.fetch("order")
    assert_equal 3, page_two.fetch("next_page")
    assert_equal 2, page_two.fetch("page")
  end

  test "compact delta reports a row that leaves the filtered result" do
    column_id = columns(:writebook_triage).id
    initial = call_tool("card_list", board_id: @board.id, column_id: column_id, projection: "compact")
    leaving = initial.fetch("cards").first
    known = initial.fetch("cards").map { |row| { id: row.fetch("id"), fingerprint: row.fetch("fingerprint") } }
    destination = columns(:writebook_in_progress)
    Current.with(account: @account, user: @user) { Card.find(leaving.fetch("id")).update!(column: destination) }

    delta = call_tool("card_list", board_id: @board.id, column_id: column_id, projection: "compact", known: known)

    assert_includes delta.fetch("missing"), leaving.fetch("id")
    assert_not_includes delta.fetch("order"), leaving.fetch("id")
    assert_not_includes delta.fetch("cards").pluck("id"), leaving.fetch("id")
  end

  test "compact system lane has a null column and filtered queries do not expose inaccessible rows" do
    compact = call_tool("card_list", board_id: @board.id, projection: "compact")
    buy_domain = compact.fetch("cards").find { |row| row.fetch("id") == cards(:buy_domain).id }

    assert_nil buy_domain.fetch("column_id")
    assert_not_includes compact.fetch("cards").pluck("id"), cards(:radio).id
    assert_error(-32004, "card_list", board_id: boards(:private).id, projection: "compact")
  end

  test "a compact page does not fetch individual cards' descriptions or run a query per row" do
    call_tool("card_list", board_id: @board.id, projection: "compact")
    counts = [ 1, 5 ].map do |limit|
      sql = []
      log = ->(*, payload) { sql << payload[:sql] unless payload[:cached] || payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(log, "sql.active_record") do
        assert_equal limit, call_tool("card_list", board_id: @board.id, projection: "compact", limit: limit).fetch("cards").size
      end
      assert_not sql.any? { it.include?("action_text_rich_texts") }
      sql.length
    end
    assert_equal counts.first, counts.last
  end

  test "full compact and delta output schemas distinguish empty pages" do
    schema = Mcp::Toolbox.tool_definition("card_list").fetch(:outputSchema)
    [ {}, { projection: "compact" }, { projection: "compact", known: [] } ].each do |options|
      payload = call_tool("card_list", board_id: @board.id, tag: "no-results", **options)
      assert_empty payload.fetch("cards")
      matches = schema.fetch(:oneOf).select do |variant|
        variant.fetch(:required).sort == payload.keys.sort && variant.fetch(:additionalProperties) == false
      end
      assert_equal 1, matches.size
    end
  end

  test "compact projection rejects invalid and oversized known arguments" do
    assert_error(-32602, "card_list", projection: "expanded")
    assert_equal "compact", call_tool("card_list", projection: "compact", known: [], limit: 1).fetch("projection")
    assert_error(-32602, "card_list", known: [ { id: cards(:logo).id, fingerprint: "opaque" } ])
    assert_error(-32602, "card_list", projection: "compact", known: [ { id: cards(:logo).id } ])
    assert_error(-32602, "card_list", projection: "compact", known: [ { id: cards(:logo).id, fingerprint: "0" * 64 } ] * 2)
    too_many = 51.times.map { { id: ActiveRecord::Type::Uuid.generate, fingerprint: "0" * 64 } }
    assert_error(-32602, "card_list", projection: "compact", known: too_many)
  end

  private
    def compact_row(card_id)
      call_tool("card_list", board_id: @board.id, projection: "compact").fetch("cards").find { |row| row.fetch("id") == card_id }
    end

    def rpc(name, **arguments)
      params = { name: name, arguments: { account_id: @account_id }.merge(arguments) }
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

    def assert_error(code, name, **arguments)
      result = rpc(name, **arguments)
      assert_equal code, result.dig("error", "code"), name
      result.fetch("error")
    end
end
