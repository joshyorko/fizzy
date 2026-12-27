require "base64"
require "digest"
require "json"
require "net/http"
require "openssl"
require "resolv"
require "securerandom"

class Mcp::Events
  DEFAULT_TTL = 30.days
  MIN_TTL = 1.hour
  MAX_TTL = 90.days
  EVENT_NAMES = {
    "card_published" => "card.created", "card_title_changed" => "card.updated",
    "card_board_changed" => "card.moved", "card_triaged" => "card.moved", "card_sent_back_to_triage" => "card.moved",
    "card_postponed" => "card.moved", "card_auto_postponed" => "card.moved",
    "card_assigned" => "card.assigned", "card_unassigned" => "card.assigned",
    "card_closed" => "card.completed", "card_reopened" => "card.updated",
    "comment_created" => "comment.created"
  }.freeze
  SUPPORTED_EVENT_NAMES = (EVENT_NAMES.values + [ "card.attachment_added" ]).uniq.freeze

  def self.enabled?
    ENV["FIZZY_MCP_EVENTS"] == "true"
  end

  def self.list(access_token:, params: {})
    raise Mcp::Toolbox::Error.new("MCP Events are disabled", code: -32601) unless enabled?
    accounts = accounts_for(access_token)
    boards = Board.joins(:accesses).where(account_id: accounts.map(&:id), accesses: { user_id: access_token.identity.users.active.select(:id) })
    events = SUPPORTED_EVENT_NAMES.map do |name|
      {
        name: name,
        description: description_for(name),
        delivery: [ "webhook" ],
        inputSchema: input_schema,
        payloadSchema: payload_schema
      }
    end
    { events: (boards.exists? ? events : []) }
  end

  def self.subscribe(access_token:, params:)
    raise Mcp::Toolbox::Error.new("MCP Events are disabled", code: -32601) unless enabled?
    enforce_write_scope(access_token)
    name = params["name"]
    arguments = params.fetch("arguments", {})
    delivery = params["delivery"] || {}
    raise Mcp::Toolbox::Error.new("Invalid event subscription", code: -32602) unless arguments.is_a?(Hash) && delivery.is_a?(Hash) && arguments.all? { |key, value| %w[account_id board_id card_id user_id].include?(key) && value.is_a?(String) && value.present? }
    account = account_for(access_token, arguments["account_id"])
    user = user_for(access_token, account)
    if params.key?("ttlMs") && !params["ttlMs"].nil? && (!params["ttlMs"].is_a?(Integer) || params["ttlMs"].negative?)
      raise Mcp::Toolbox::Error.new("ttlMs must be a non-negative integer or null", code: -32602)
    end
    raise Mcp::Toolbox::Error.new("Invalid event subscription", code: -32602) unless SUPPORTED_EVENT_NAMES.include?(name) && delivery["mode"] == "webhook"
    board, card = authorized_board!(account, user, arguments)
    url = validate_url!(delivery["url"])
    secret = validate_secret!(delivery["secret"])
    subscription_id = subscription_id_for(access_token.identity_id, access_token.id, account.id, url, name, arguments)
    subscription = Mcp::EventSubscription.find_or_initialize_by(subscription_id:)
    subscription.assign_attributes(account:, identity: access_token.identity, access_token_id: access_token.id,
      board:, card_id: card&.id, user_id: arguments["user_id"], name:, arguments:, delivery_url: url)
    if subscription.new_record? || subscription.expires_at <= Time.current
      subscription.activated_at = Time.current
      subscription.secrets = {}
    end
    keys = subscription.secrets
    current = Base64.strict_encode64(secret)
    if keys["current"] != current
      subscription.secrets = { "current" => current, "previous" => keys["current"], "rotate_until" => 15.minutes.from_now.iso8601 }
    end
    verification_key = Digest::SHA256.hexdigest([ access_token.id, account.id, url, current ].join("\0"))
    Rails.cache.fetch("mcp-events-callback:#{verification_key}", expires_in: 5.minutes) do
      verify_callback!(subscription, secret)
      true
    end
    subscription.expires_at = expiration(params)
    subscription.save!
    { id: subscription.subscription_id, refreshBefore: subscription.expires_at.utc.iso8601, cursor: nil, truncated: false }
  rescue ActiveRecord::RecordNotUnique
    raise Mcp::Toolbox::Error.new("Concurrent subscription refresh, retry", code: -32602)
  end

  def self.unsubscribe(access_token:, params:)
    raise Mcp::Toolbox::Error.new("MCP Events are disabled", code: -32601) unless enabled?
    arguments = params.fetch("arguments", {})
    delivery = params["delivery"] || {}
    unless arguments.is_a?(Hash) && delivery.is_a?(Hash) && delivery["mode"] == "webhook" && SUPPORTED_EVENT_NAMES.include?(params["name"])
      raise Mcp::Toolbox::Error.new("Invalid event subscription", code: -32602)
    end
    account = account_for(access_token, arguments["account_id"])
    user_for(access_token, account)
    subscription_id = subscription_id_for(access_token.identity_id, access_token.id, account.id, validate_url!(delivery["url"]), params["name"], arguments)
    subscription = Mcp::EventSubscription.find_by(account:, identity: access_token.identity, subscription_id:)
    subscription&.destroy!
    {}
  end

  def self.deliver(event)
    name = EVENT_NAMES[event.action]
    return unless name && enabled?
    card = event.card
    return unless card&.published? && card.board_id == event.board_id
    data = { account_id: event.account.external_account_id.to_s, board_id: event.board_id, card_id: card&.id, event_id: event.id, user_id: event.creator_id }
    data[:action] = event.action.to_s
    data[:comment_id] = event.eventable_id if name == "comment.created"
    if name == "card.assigned"
      data[:assignee_ids] = Array(event.particulars&.dig("assignee_ids"))
    end
    Mcp::EventSubscription.active.where(account_id: event.account_id, name: name).find_each do |subscription|
      next unless subscription.authorized_now? && subscription.visible_on?(event.board_id) && matches?(subscription, event)
      deliver_to(subscription, event, data)
    end
  end

  def self.attachment_added(card:, attachment_id:, creator_id:, occurred_at:)
    return unless enabled? && card.published?
    name = "card.attachment_added"
    data = { account_id: card.account.external_account_id.to_s, board_id: card.board_id, card_id: card.id, attachment_id:, user_id: creator_id }
    Mcp::EventSubscription.active.where(account_id: card.account_id, name: name).find_each do |subscription|
      next unless subscription.authorized_now? && subscription.visible_on?(card.board_id) && (!subscription.board_id || subscription.board_id == card.board_id) && (!subscription.card_id || subscription.card_id == card.id) && (!subscription.user_id || subscription.user_id == creator_id)
      deliver_payload(subscription, "evt_attachment_#{attachment_id}", name, data, occurred_at)
    end
  end

  private_class_method def self.enforce_write_scope(token)
    raise Mcp::Toolbox::Forbidden unless token.write? && !Mcp::Toolbox.read_only_mode?
  end

  private_class_method def self.accounts_for(token)
    users = token.identity.users_with_active_accounts.active
    users = users.where(account_id: token.account_id) if token.account_id.present?
    users.includes(:account).map(&:account).uniq
  end

  private_class_method def self.account_for(token, requested_id = nil)
    accounts = accounts_for(token)
    account = if requested_id.present?
      accounts.find { |candidate| [ candidate.external_account_id.to_s, candidate.id ].include?(requested_id) }
    elsif accounts.one?
      accounts.first
    end
    raise Mcp::Toolbox::Error.new("account_id is required for identities with access to multiple accounts", code: -32602) unless account
    account
  end

  private_class_method def self.user_for(token, account)
    token.identity.users.active.find_by!(account_id: account.id)
  end

  private_class_method def self.authorized_board!(account, user, arguments)
    card = if arguments["card_id"].present?
      id = arguments["card_id"]
      scope = user.accessible_cards.published
      id.match?(/\A[0-9]+\z/) ? scope.find_by!(number: id) : scope.find(id)
    end
    account.users.active.find(arguments["user_id"]) if arguments["user_id"]
    board_id = arguments["board_id"] || card&.board_id
    board = Board.find_by!(id: board_id, account_id: account.id) if board_id
    raise ActiveRecord::RecordNotFound if board && !board.accessible_to?(user)
    raise ActiveRecord::RecordNotFound if card && board && card.board_id != board.id
    [ board, card ]
  end

  private_class_method def self.validate_url!(value)
    uri = URI.parse(value.to_s)
    raise Invalid.new("Callback endpoint must use HTTPS", -32015, { reason: "invalid_url" }) unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.port == 443 && uri.userinfo.nil? && uri.fragment.nil?
    uri.to_s
  rescue URI::InvalidURIError
    raise Invalid.new("Callback endpoint must use HTTPS", -32015, { reason: "invalid_url" })
  end

  private_class_method def self.validate_secret!(value)
    encoded = value.to_s.delete_prefix("whsec_")
    secret = Base64.strict_decode64(encoded)
    raise ArgumentError unless value.to_s.start_with?("whsec_") && secret.bytesize.between?(24, 64)
    secret
  rescue ArgumentError
    raise Mcp::Toolbox::Error.new("Invalid webhook signing secret", code: -32602)
  end

  private_class_method def self.expiration(params)
    ttl_ms = params["ttlMs"]
    seconds = ttl_ms.nil? ? DEFAULT_TTL.to_i : ttl_ms.to_i / 1000
    [ [ seconds, MIN_TTL.to_i ].max, MAX_TTL.to_i ].min.seconds.from_now
  end

  private_class_method def self.subscription_id_for(identity_id, grant_id, account_id, url, name, arguments)
    key = Rails.application.key_generator.generate_key("mcp_event_subscription_id", 32)
    digest = OpenSSL::HMAC.hexdigest("SHA256", key, [ identity_id, grant_id, account_id, url, name, arguments.sort.to_h ].to_json)
    "sub_#{digest}"
  end

  private_class_method def self.input_schema
    { type: "object", properties: { account_id: { type: "string" }, board_id: { type: "string" }, card_id: { type: "string" }, user_id: { type: "string" } }, additionalProperties: false }
  end

  private_class_method def self.payload_schema
    { type: "object", properties: { account_id: { type: "string" }, board_id: { type: "string" }, card_id: { type: "string" }, event_id: { type: "string" }, user_id: { type: "string" }, assignee_ids: { type: "array", items: { type: "string" } }, title: { type: "string" }, comment_id: { type: "string" }, attachment_id: { type: "string" }, action: { type: "string" } }, required: %w[account_id board_id], additionalProperties: false }
  end

  private_class_method def self.description_for(name)
    "A Fizzy #{name.tr('.', ' ')} event visible to the authenticated account."
  end

  private_class_method def self.matches?(subscription, event)
    assignee_ids = Array(event.particulars&.dig("assignee_ids"))
    (!subscription.board_id || subscription.board_id == event.board_id) && (!subscription.card_id || subscription.card_id == event.card.id) && (!subscription.user_id || subscription.user_id == event.creator_id || assignee_ids.include?(subscription.user_id))
  end

  private_class_method def self.verify_callback!(subscription, secret)
    now = Time.current
    challenge = SecureRandom.urlsafe_base64(32)
    body = { type: "verification", challenge: challenge }.to_json
    event_id = "msg_verification_#{SecureRandom.uuid}"
    status, response = post(subscription.delivery_url, body, event_id, { "current" => Base64.strict_encode64(secret) }, subscription.subscription_id, now)
    echo = JSON.parse(response) if status.between?(200, 299) && response.bytesize <= 4096
    valid = echo.is_a?(Hash) && echo["challenge"].is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(echo["challenge"], challenge)
    raise Invalid.new("Callback challenge verification failed", -32015, { reason: "challenge_failed" }) unless valid
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Timeout::Error
    raise Invalid.new("Callback verification timed out", -32015, { reason: "timeout" })
  rescue JSON::ParserError, KeyError, TypeError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse
    raise Invalid.new("Callback challenge verification failed", -32015, { reason: "challenge_failed" })
  end

  private_class_method def self.deliver_to(subscription, event, data)
    deliver_payload(subscription, "evt_#{event.id}", subscription.name, data, event.created_at)
  end

  private_class_method def self.deliver_payload(subscription, event_id, name, data, occurred_at)
    return if subscription.activated_at > occurred_at
    Mcp::WebhookJob.perform_later(subscription.id, event_id, name, data.compact.stringify_keys, occurred_at)
  end

  def self.send_webhook(subscription, payload)
    post(subscription.delivery_url, payload.to_json, payload.fetch(:eventId), subscription.secrets, subscription.subscription_id, Time.current).first
  end

  private_class_method def self.post(url, body, event_id, secret, subscription_id, timestamp)
    raise Mcp::Toolbox::Error.new("Event payload exceeds 256 KiB", code: -32602) if body.bytesize > 256 * 1024
    uri = URI(validate_url!(url))
    address = Surfguard.resolve_public_ip(uri.to_s, policy: Rails.configuration.x.outbound_policy.iana_special_use)
    raise Invalid.new("Callback destination is not public", -32015, { reason: "invalid_url" }) if address.blank?
    signed_at = timestamp.to_i.to_s
    secrets = secret.is_a?(Hash) ? secret : { "current" => secret }
    signatures = [ secrets["current"] ]
    if secrets["previous"].present? && secrets["rotate_until"].present?
      signatures << secrets["previous"] if Time.iso8601(secrets["rotate_until"]) > Time.current
    end
    signatures = signatures.compact.map do |key|
      signing_key = Base64.strict_decode64(key)
      "v1,#{Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", signing_key, "#{event_id}.#{signed_at}.#{body}"))}"
    end
    request = Net::HTTP::Post.new(uri)
    request["Content-Type"] = "application/json"
    request["webhook-id"] = event_id
    request["webhook-timestamp"] = signed_at
    request["webhook-signature"] = signatures.join(" ")
    request["X-MCP-Subscription-Id"] = subscription_id
    request.body = body
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.ipaddr = address
    http.max_retries = 0
    http.open_timeout = 5
    http.read_timeout = 10
    http.write_timeout = 10
    response_body = +"".b
    response = Timeout.timeout(15) do
      http.start do |connection|
        connection.request(request) do |received|
          received.read_body do |chunk|
            raise IOError if response_body.bytesize + chunk.bytesize > 4096
            response_body << chunk
          end
          received
        end
      end
    end
    [ response.code.to_i, response_body.byteslice(0, 4097) || "" ]
  rescue Surfguard::Unresolvable, Resolv::ResolvError
    raise Invalid.new("Callback hostname could not be resolved", -32015, { reason: "invalid_url" })
  end

  class Invalid < Mcp::Toolbox::Error
    attr_reader :code, :data
    def initialize(message, code, data)
      super(message, code: code)
      @data = data
    end
  end
end
