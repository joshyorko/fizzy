require "test_helper"

class McpConcurrentWritesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "only one actor can commit against the same observed revision" do
    card = cards(:logo)
    david = fixture_access_token(:davids_api_token)
    kevin = identities(:kevin).access_tokens.create!(description: "Second actor", permission: "write").raw_token
    args = { account_id: card.account_id, card_id: card.id }
    revision = call_as(david, "card_show", args).dig("result", "structuredContent", "card", "revision")
    assert revision
    outcomes = together(david, kevin) do |token, i|
      call_as(token, "card_update", args.merge(title: "Concurrent edit #{i}", expected_revision: revision))
    end
    assert_equal [ -32009 ], outcomes.filter_map { it.dig("error", "code") }
    assert_equal [ card.reload.title ], outcomes.filter_map { it.dig("result", "structuredContent", "card", "title") }
  end

  test "simultaneous duplicate creates converge on the same record" do
    david = fixture_access_token(:davids_api_token)
    board = boards(:writebook)
    args = { account_id: board.account_id, board_id: board.id, idempotency_key: "race", title: "Concurrent create" }
    outcomes = together(david, david) { |token| call_as(token, "card_create", args) }
    ids = outcomes.map { it.dig("result", "structuredContent", "card", "id") }
    assert_equal 1, board.cards.where(title: args[:title]).count
    assert_equal [ board.cards.find_by!(title: args[:title]).id ], ids.uniq
  end

  test "simultaneous completion retries write one receipt and one closure" do
    prior = ENV["FIZZY_MCP_REVIEW"]
    ENV["FIZZY_MCP_REVIEW"] = "true"
    token = fixture_access_token(:davids_api_token)
    card = cards(:logo)
    scope = { board_id: card.board_id, account_id: card.account_id }
    lanes = { decision: columns(:writebook_review).id, recheck: columns(:writebook_triage).id,
      waiting: columns(:writebook_on_hold).id, in_progress: columns(:writebook_in_progress).id }
    assert call_as(token, "review_configure", scope.merge(columns: lanes)).dig("result", "structuredContent", "enabled")
    Current.with(user: users(:kevin)) { card.triage_into(columns(:writebook_review)) }
    call_as(token, "review_reconcile", scope)
    item = call_as(token, "review_queue", scope).dig("result", "structuredContent", "items").sole
    decision = scope.merge(item_id: item.fetch("id"), expected_revision: item.fetch("revision"), action: "complete", outcome: "Checked")
    results = together(token, token) { |key| call_as(key, "review_record", decision) }
    receipts = results.map { it.dig("result", "structuredContent", "receipt") }
    assert_equal users(:david).id, receipts.uniq.sole.dig("actor", "id")
    assert_equal 1, Mcp::ReviewItem.reviewed.where(card: card).count
    assert_equal 1, card.events.where(action: "card_closed").count
  ensure
    ENV["FIZZY_MCP_REVIEW"] = prior
  end

  private
    def together(*tokens, &work)
      barrier = Concurrent::CyclicBarrier.new(tokens.size)
      threads = tokens.each_with_index.map do |token, index|
        Thread.new do
          raise "Writers did not reach the barrier" unless barrier.wait(5)
          work.call(token, index)
        end
      end
      threads.map(&:value)
    ensure
      threads.each(&:join)
    end

    def call_as(token, name, arguments)
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: arguments } },
        headers: { "Authorization" => "Bearer #{token}" }, as: :json
      session.response.parsed_body
    end
end
