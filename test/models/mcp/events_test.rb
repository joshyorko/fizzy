require "test_helper"

class Mcp::EventsTest < ActiveSupport::TestCase
  class FakeResponse
    attr_reader :code

    def initialize(code = "200")
      @code = code
    end

    def read_body
      yield "{}"
    end
  end

  class FakeHttp
    attr_accessor :use_ssl, :verify_mode, :ipaddr, :max_retries, :open_timeout, :read_timeout, :write_timeout
    attr_reader :last_request

    def start
      yield self
    end

    def request(request)
      @last_request = request
      response = FakeResponse.new
      yield response if block_given?
      response
    end
  end

  test "callback signatures include both encrypted rotation secrets during the grace window" do
    http = FakeHttp.new
    current = Base64.strict_encode64("c" * 32)
    previous = Base64.strict_encode64("p" * 32)
    secrets = { "current" => current, "previous" => previous, "rotate_until" => 5.minutes.from_now.iso8601 }

    stub_dns_resolution("8.8.8.8")
    Net::HTTP.stubs(:new).returns(http)
    Mcp::Events.send(:post, "https://hooks.example.test/events", "{}", "evt_stable", secrets, "sub_stable", Time.at(1_800_000_000))

    expected = [ "c" * 32, "p" * 32 ].map do |key|
      "v1,#{Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "evt_stable.1800000000.{}"))}"
    end
    assert_equal expected.join(" "), http.last_request["webhook-signature"]
    assert_equal "evt_stable", http.last_request["webhook-id"]
  end

  test "callback rejects private destinations before opening a connection" do
    stub_dns_resolution("127.0.0.1")
      error = assert_raises(Mcp::Events::Invalid) do
        Mcp::Events.send(:post, "https://hooks.example.test/events", "{}", "evt_stable", { "current" => Base64.strict_encode64("s" * 32) }, "sub_stable", Time.current)
      end
    assert_equal({ reason: "invalid_url" }, error.data)
  end

  test "subscription IDs canonicalize argument key order and bind callback and identity" do
    first = Mcp::Events.send(:subscription_id_for, "identity", "client", "account", "https://one.example/events", "comment.created", { "board_id" => "board", "card_id" => "card" })
    reordered = Mcp::Events.send(:subscription_id_for, "identity", "client", "account", "https://one.example/events", "comment.created", { "card_id" => "card", "board_id" => "board" })
    different_endpoint = Mcp::Events.send(:subscription_id_for, "identity", "client", "account", "https://two.example/events", "comment.created", { "board_id" => "board", "card_id" => "card" })
    different_identity = Mcp::Events.send(:subscription_id_for, "other", "client", "account", "https://one.example/events", "comment.created", { "board_id" => "board", "card_id" => "card" })
    different_client = Mcp::Events.send(:subscription_id_for, "identity", "other-client", "account", "https://one.example/events", "comment.created", { "board_id" => "board", "card_id" => "card" })

    assert_equal first, reordered
    refute_equal first, different_endpoint
    refute_equal first, different_identity
    refute_equal first, different_client
  end

  test "callback URLs and signing secrets are encrypted at rest" do
    subscription = Mcp::EventSubscription.new
    secret = Base64.strict_encode64("s" * 32)
    subscription.delivery_url = "https://receiver.example.test/callback"
    subscription.secrets = { "current" => secret, "previous" => Base64.strict_encode64("p" * 32) }

    refute_includes subscription.delivery_url_payload, "receiver.example.test"
    refute_includes subscription.secrets_payload, secret
    assert_equal "https://receiver.example.test/callback", subscription.delivery_url
    assert_equal secret, subscription.signing_secret
  end
end
