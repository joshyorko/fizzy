require "test_helper"

class McpEventsControllerTest < ActionDispatch::IntegrationTest
  URL = "https://receiver.example.test/callback/test"

  setup do
    @previous = ENV["FIZZY_MCP_EVENTS"]
    ENV["FIZZY_MCP_EVENTS"] = "true"
    @token = fixture_access_token(:davids_api_token)
    @card = cards(:logo)
    @args = { "account_id" => @card.account_id, "board_id" => @card.board_id, "card_id" => @card.id }
    @delivery = { mode: "webhook", url: URL, secret: "whsec_#{Base64.strict_encode64("a" * 32)}" }
    WebMock.disable_net_connect!
    stub_dns_resolution("93.184.215.14")
  end

  teardown do
    ENV["FIZZY_MCP_EVENTS"] = @previous
    WebMock.allow_net_connect!
  end

  test "modern discovery, signed verification, refresh, delivery and idempotent removal" do
    assert_equal({}, rpc("server/discover", {}).dig("result", "capabilities", "events"))
    received = []
    stub_request(:post, URL).to_return do |request|
      body = JSON.parse(request.body)
      received << body
      assert request.headers["Webhook-Signature"].start_with?("v1,")
      assert request.headers["X-Mcp-Subscription-Id"].start_with?("sub_")
      { status: 200, body: body.slice("challenge").to_json }
    end
    params = { name: "card.completed", arguments: @args, delivery: @delivery }
    result = rpc("events/subscribe", params).fetch("result")
    assert_equal "verification", received.first["type"]
    rotated = @delivery.merge(secret: "whsec_#{Base64.strict_encode64("b" * 32)}")
    refresh = rpc("events/subscribe", params.merge(delivery: rotated, arguments: @args.to_a.reverse.to_h, ttlMs: 4_000_000))
    assert_equal result["id"], refresh.dig("result", "id")
    assert_equal 1, Mcp::EventSubscription.count
    assert_equal Base64.strict_encode64("a" * 32), Mcp::EventSubscription.first.secrets["previous"]
    Current.with(account: @card.account, user: users(:david)) do
      perform_enqueued_jobs(only: [ Mcp::EventDeliveryJob, Mcp::WebhookJob ]) { @card.close }
    end
    assert_equal "card.completed", received.last["name"]
    assert_equal @card.id, received.last.dig("data", "card_id")
    assert_not_includes received.last.to_json, @card.title
    2.times do
      assert rpc("events/unsubscribe", params.merge(delivery: @delivery.except(:secret)))["result"]
    end
    assert_equal 0, Mcp::EventSubscription.count
  end

  test "scope, unknown filters, other tenants and private targets fail before callback verification" do
    params = { name: "card.created", arguments: @args, delivery: @delivery }
    assert_equal true, rpc("events/subscribe", params, token: fixture_access_token(:jasons_api_token)).dig("result", "isError")
    [ { "board_id" => boards(:private).id }, { "card_id" => boards(:miltons_wish_list).id },
      { "account_id" => accounts(:initech).id }, { "user_id" => users(:mike).id }, { "unexpected" => true } ].each do |change|
      assert rpc("events/subscribe", params.merge(arguments: @args.merge(change)))["error"]
    end
    assert_equal 0, Mcp::EventSubscription.count
  end

  test "redirects and wrong challenges cannot activate subscriptions" do
    stub_request(:post, URL).to_return({ status: 302, headers: { "Location" => "http://localhost/" } },
      { status: 200, body: { challenge: "wrong" }.to_json })
    2.times do
      response = rpc("events/subscribe", { name: "card.created", arguments: @args, delivery: @delivery })
      assert_equal(-32015, response.dig("error", "code"))
      assert_equal "challenge_failed", response.dig("error", "data", "reason")
    end
    assert_equal 0, Mcp::EventSubscription.count
  end

  test "queued retries recheck the exact grant and keep a stable event ID" do
    stub_request(:post, URL).to_return do |request|
      { status: 200, body: JSON.parse(request.body).slice("challenge").to_json }
    end
    rpc("events/subscribe", { name: "card.created", arguments: @args, delivery: @delivery })
    subscription = Mcp::EventSubscription.first
    arguments = [ subscription.id, "evt_stable", subscription.name, @args, Time.current ]
    Mcp::Events.expects(:send_webhook).once.returns(503)
    assert_enqueued_with(job: Mcp::WebhookJob, args: arguments) { Mcp::WebhookJob.perform_now(*arguments) }
    identities(:david).access_tokens.create!(description: "Other grant", permission: "write")
    Identity::AccessToken.find_honored(@token).destroy!
    Mcp::WebhookJob.perform_now(*arguments)
  end

  test "committed native changes deliver minimal events and respect revocation" do
    bodies = []
    stub_request(:post, URL).to_return do |request|
      body = JSON.parse(request.body)
      bodies << body unless body["challenge"]
      { status: 200, body: body.slice("challenge").to_json }
    end
    names = %w[ card.created card.moved card.assigned comment.created card.attachment_added ]
    names.each do |name|
      assert rpc("events/subscribe", { name: name, arguments: @args.except("card_id"), delivery: @delivery }).dig("result", "id")
    end
    Current.with(account: @card.account, user: users(:david)) do
      perform_enqueued_jobs(only: [ Mcp::EventDeliveryJob, Mcp::AttachmentDeliveryJob, Mcp::WebhookJob ]) do
        card = @card.board.cards.create!(title: "Synthetic", status: "published")
        card.triage_into(card.board.columns.sorted.first)
        card.toggle_assignment(users(:david))
        card.comments.create!(body: "<p>private comment canary</p>")
        Current.with(account: card.account, user: users(:david)) do
          blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg")
          card.reload.update!(image: blob)
        end
        assert card.reload.image.attached?
      end
    end
    assert_empty names - bodies.pluck("name")
    refute_match(/private comment canary|moon.jpg|https:|whsec_/, bodies.to_json)
    subscription = Mcp::EventSubscription.first
    accesses(:writebook_david).destroy!
    assert_no_difference -> { bodies.count } do
      Mcp::WebhookJob.perform_now(subscription.id, "held", subscription.name, @args, Time.current)
    end
  end

  private
    def rpc(method, params, token: @token)
      headers = { "Authorization" => "Bearer #{token}", "MCP-Protocol-Version" => Mcp::Server::PROTOCOL_VERSION, "Mcp-Method" => method }
      body = params.merge(_meta: { "io.modelcontextprotocol/protocolVersion" => Mcp::Server::PROTOCOL_VERSION,
        "io.modelcontextprotocol/clientCapabilities" => {} })
      untenanted { post mcp_path, params: { jsonrpc: "2.0", id: 1, method: method, params: body }, headers: headers, as: :json }
      assert_response :success
      response.parsed_body
    end
end
