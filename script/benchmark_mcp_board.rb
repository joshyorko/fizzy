abort "Run with RAILS_ENV=test DATABASE_ADAPTER=sqlite" unless ENV.values_at("RAILS_ENV", "DATABASE_ADAPTER") == %w[ test sqlite ]
require "test_helper"

class McpBoardBenchmark < ActionDispatch::IntegrationTest
  RUNS = 7

  test "measure full and compact board reads" do
    @headers = {
      "Authorization" => "Bearer #{fixture_access_token(:davids_api_token)}",
      "MCP-Protocol-Version" => Mcp::Server::PROTOCOL_VERSION,
      "Mcp-Method" => "tools/call", "Mcp-Name" => "card_list"
    }
    travel_to Time.utc(2026, 12, 1, 12) do
      [ 16, 61 ].each do |size|
        board = populate_board(size)
        full = read_board(board, size, {})
        compact = read_board(board, size, projection: "compact")
        assert_equal full[:facts], compact[:facts]
        assert_operator compact[:bytes], :<, full[:bytes]
        samples = { full: [], compact: [] }
        RUNS.times do |run|
          modes = run.even? ? samples.keys : samples.keys.reverse
          modes.each do |mode|
            measurement = read_board(board, size, mode == :compact ? { projection: "compact" } : {})
            assert_equal full[:facts], measurement.delete(:facts)
            samples[mode] << measurement
          end
        end
        samples.each do |mode, runs|
          stats = runs.first.keys.to_h do |metric|
            values = runs.pluck(metric).sort
            [ metric, { min: values.first, median: values[RUNS / 2], max: values.last } ]
          end
          puts({ cards: size, mode: mode, runs: RUNS, stats: stats }.to_json)
        end
      end
    end
  end

  private
    def populate_board(size)
      Current.with(account: accounts(:"37s"), user: users(:david)) do
        board = Board.create!(name: "Review #{size}", creator: Current.user)
        lane = board.columns.create!(name: "Review", color: Color::COLORS.first.value)
        image = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg", content_type: "image/jpeg")
        html = %(<p>#{"A synthetic decision with supporting detail. " * 40}</p><action-text-attachment sgid="#{image.attachable_sgid}"></action-text-attachment>)
        size.times do |index|
          card = board.cards.create!(title: "Decision #{index}", description: html, status: "published", column: lane)
          card.steps.create!(content: "Check the evidence", completed: index.even?)
          card.steps.create!(content: "Send for review")
          card.gild if index % 4 == 0
          card.toggle_tag_with("review")
          card.toggle_assignment(Current.user)
          card.comments.create!(body: "Synthetic comment #{index}")
        end
        board
      end
    end

    def read_board(board, size, options)
      bytes = queries = requests = 0
      cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
      facts = []
      page = 1
      count = lambda do |*, payload|
        queries += 1 unless payload[:cached] || %w[ SCHEMA TRANSACTION ].include?(payload[:name])
      end
      elapsed = Benchmark.realtime do
        ActiveRecord::Base.uncached do
          ActiveSupport::Notifications.subscribed(count, "sql.active_record") do
            while page
              requests += 1
              assert_equal requests, page
              assert_operator requests, :<=, (size / 25.0).ceil
              args = { account_id: board.account_id, board_id: board.id, page: page, limit: 25 }.merge(options)
              payload = request_page(args)
              assert_equal options[:projection], payload["projection"] if options.key?(:projection)
              bytes += response.body.bytesize
              facts.concat(payload.fetch("cards").map { |card| triage_facts(card) })
              page = payload.fetch("next_page")
            end
          end
        end
      end
      assert_equal size, facts.size
      assert_equal size, facts.pluck("id").uniq.size
      cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
      { facts: facts, bytes: bytes, sql: queries, requests: requests, ms: (elapsed * 1_000).round(1), cpu_ms: (cpu * 1_000).round(1) }
    end

    def request_page(arguments)
      params = { name: "card_list", arguments: arguments, _meta: {
        "io.modelcontextprotocol/protocolVersion" => Mcp::Server::PROTOCOL_VERSION,
        "io.modelcontextprotocol/clientCapabilities" => {
          extensions: { Mcp::Apps::EXTENSION_ID => { mimeTypes: [ Mcp::Apps::MIME_TYPE ] } }
        }
      } }
      untenanted do
        post mcp_path, params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: params }, headers: @headers, as: :json
      end
      assert_response :success
      result = response.parsed_body.fetch("result")
      assert_equal false, result.fetch("isError")
      result.fetch("structuredContent")
    end

    def triage_facts(card)
      facts = card.slice("id", "number", "title", "status", "url", "assignees", "tags", "golden", "last_active_at")
      if card.key?("steps")
        facts.merge("board_id" => card.dig("board", "id"), "column_id" => card.dig("column", "id"),
          "step_count" => card["steps"].size, "completed_step_count" => card["steps"].count { it.fetch("completed") })
      else
        facts.merge(card.slice("board_id", "column_id", "step_count", "completed_step_count"))
      end
    end
end
