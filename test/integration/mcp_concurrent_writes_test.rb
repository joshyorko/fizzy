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
