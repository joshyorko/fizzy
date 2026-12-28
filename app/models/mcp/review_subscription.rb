class Mcp::ReviewSubscription < ApplicationRecord
  self.table_name = "mcp_review_subscriptions"

  COLUMNS = %w[decision recheck waiting in_progress].freeze

  belongs_to :account
  belongs_to :user
  belongs_to :board
  belongs_to :access_token, class_name: "Identity::AccessToken"
  has_many :items, class_name: "Mcp::ReviewItem", foreign_key: :review_subscription_id, dependent: :delete_all

  scope :active, -> { where(disabled_at: nil) }

  def self.enabled?
    ENV["FIZZY_MCP_REVIEW"] == "true"
  end

  def self.for_grant(token, board)
    if enabled? && token&.persisted?
      active.find_by(access_token: token, account_id: board.account_id, board: board)&.then do |subscription|
        subscription if subscription.authorized?
      end
    end
  end

  def self.configure!(token:, user:, board:, columns:)
    return unless enabled?
    raise Mcp::Toolbox::Forbidden if Mcp::Toolbox.read_only_mode?

    token.with_lock do
      subscription = lock.find_or_initialize_by(access_token: token, board: board, account: board.account)
      subscription.user = user
      raise Mcp::Toolbox::Forbidden unless subscription.grant_valid?
      if columns.nil?
        subscription.disable if subscription.persisted?
        return nil
      end

      unless valid_columns?(board, columns)
        raise Mcp::Toolbox::Error.new("Choose four distinct columns on this board", code: -32602)
      end

      if subscription.new_record? || subscription.disabled_at? || subscription.columns != columns.stringify_keys
        subscription.items.pending.update_all(superseded_at: Time.current) if subscription.persisted?
        last = board.events.reverse_chronologically.first
        subscription.update!(columns: columns.stringify_keys, disabled_at: nil, activated_at: Time.current, activation_event_id: last&.id)
      end
      subscription
    end
  end

  def self.valid_columns?(board, value)
    return false unless value.is_a?(Hash) && value.stringify_keys.keys.sort == COLUMNS.sort
    return false unless value.values.all? { |id| id.is_a?(String) && id.match?(/\A[0-9a-z]{25}\z/) }

    board.columns.where(id: value.values).count == COLUMNS.length
  end
  private_class_method :valid_columns?

  def self.deliver(event)
    if enabled? && !Mcp::Toolbox.read_only_mode? && Mcp::Events::EVENT_NAMES.key?(event.action.to_s)
      active.where(account_id: event.account_id, board_id: event.board_id).find_each do |subscription|
        subscription.receive(event)
      end
    end
  end

  def disable
    with_lock do
      items.pending.update_all(superseded_at: Time.current)
      update!(disabled_at: Time.current)
    end
  end

  def authorized?
    self.class.enabled? && !disabled_at? && grant_valid?
  end

  def grant_valid?
    token = Identity::AccessToken.active.find_by(id: access_token_id)
    member = User.active.find_by(id: user_id, account_id: account_id)
    token && member && token.honored? && token.write? && !token.delegated? && token.identity_id == member.identity_id &&
      (!token.account_bound? || token.account_id == account_id) && Account.active.exists?(id: account_id) &&
      member.boards.exists?(id: board_id, account_id: account_id)
  end

  def receive(event)
    with_lock do
      next unless authorized? && !Mcp::Toolbox.read_only_mode?
      next unless eligible_events.exists?(id: event.id)

      ingest(event)
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def reconcile!(after: nil, limit: 50)
    raise ArgumentError unless limit.is_a?(Integer) && limit.between?(1, 50)

    with_lock do
      raise Mcp::Toolbox::Forbidden unless authorized? && !Mcp::Toolbox.read_only_mode?

      events = eligible_events
      events = following(events, events.find(after)) if after.present?
      batch = events.order(:created_at, :id).limit(limit + 1).to_a
      batch.first(limit).each { |event| ingest(event) }
      batch[limit - 1].id if batch.size > limit
    end
  end

  def latest_activity(card)
    events = Event.where(account_id:, board_id:, action: Mcp::Events::EVENT_NAMES.keys)
    own = events.where(eventable: card)
    comments = events.where(eventable_type: "Comment", eventable_id: card.comments.select(:id))
    own.or(comments).reverse_chronologically.first
  end

  def record(item_id:, actor:, expected_revision:, action:, outcome:, blocker:)
    unless action.in?(%w[ review hand_back complete ]) && outcome.present? && outcome.length <= 500 && blocker.length <= 500
      raise Mcp::Toolbox::Error.new("Invalid review action or receipt", code: -32602)
    end

    with_lock do
      raise Mcp::Toolbox::Forbidden unless authorized? && actor.id == user_id && !Mcp::Toolbox.read_only_mode?

      item = items.lock.find(item_id)
      card = actor.accessible_cards.published.where(board_id: board_id).lock.find(item.card_id)
      if item.reviewed_at?
        unless item.action == action && item.outcome == outcome && item.blocker == blocker && item.reviewed_by_id == actor.id
          raise Mcp::Toolbox::Error.new("This activity already has a different receipt", code: -32602)
        end
      else
        revision = card.updated_at.utc.iso8601(6)
        if item.superseded_at? || revision != expected_revision || !item.column_id || item.column_id != card.active_workflow_column&.id ||
            latest_activity(card)&.id != item.event_id
          raise Mcp::Toolbox::Conflict.new("Refresh the queue before taking action", data: { type: "revision_conflict", current_revision: revision })
        end
        case action
        when "hand_back"
          card.triage_into(board.columns.find(columns.fetch("in_progress")))
        when "complete"
          card.close(user: actor)
        end
        item.update!(reviewed_by: actor, reviewed_at: Time.current, action:, outcome:, blocker:)
      end
      item
    end
  end

  private
    def eligible_events
      events = Event.where(account_id:, board_id:, action: Mcp::Events::EVENT_NAMES.keys).where(created_at: activated_at..)
      boundary = Event.find_by(id: activation_event_id) if activation_event_id
      boundary ? following(events, boundary) : events
    end

    def following(events, cursor)
      newer = events.where.not(created_at: ..cursor.created_at)
      newer.or(events.where(created_at: cursor.created_at).where.not(id: ..cursor.id))
    end

    def ingest(event)
      return if items.exists?(event_id: event.id)

      card = user.accessible_cards.published.where(account_id:, board_id:).lock.find_by(id: event.eventable&.card&.id)
      return unless card && latest_activity(card)&.id == event.id

      items.pending.where(card_id: card.id).update_all(superseded_at: Time.current)
      if event.creator_id != user_id && columns.values.include?(card.active_workflow_column&.id)
        items.create!(event:, card:, column_id: card.column_id, occurred_at: event.created_at)
      end
    end
end
