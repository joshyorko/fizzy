module Mcp::Toolbox::Reviews
  def review_configure(arguments)
    with_review_board(arguments, %w[ enabled columns ]) do |board, user, _subscription|
      enabled = arguments.fetch("enabled", true)
      if enabled == false && !arguments.key?("columns")
        columns = nil
      elsif enabled == true && arguments["columns"].is_a?(Hash)
        columns = arguments.fetch("columns")
      else
        raise Mcp::Toolbox::Error.new("Supply the review columns or disable the queue", code: -32602)
      end
      subscription = Mcp::ReviewSubscription.configure!(token: @access_token, user:, board:, columns:)
      { enabled: subscription.present?, columns: subscription&.columns }
    end
  end

  def review_queue(arguments)
    with_review_board(arguments, %w[ page limit reviewed ]) do |board, user, subscription|
      reviewed = arguments.key?("reviewed") && boolean_argument(arguments, "reviewed")
      items = subscription ? subscription.items : Mcp::ReviewItem.none
      cards = user.accessible_cards.published.where(board_id: board.id)
      items = items.where(card_id: cards.select(:id))
      items = if reviewed
        items.reviewed.order(reviewed_at: :desc, id: :desc)
      else
        items.pending.joins(:card).merge(Card.active).where("cards.column_id = mcp_review_items.column_id").order(occurred_at: :desc, id: :desc)
      end
      items = items.preload(:reviewed_by, event: :creator, card: [ :assignees, :rich_text_description ])
      rows, page, next_page = paginate_relation(items, arguments)
      { enabled: subscription.present?, columns: subscription&.columns, items: rows.map { |item| review_item_hash(item) }, page:, next_page: }
    end
  end

  def review_reconcile(arguments)
    with_review_board(arguments, %w[ after ]) do |_board, _user, subscription|
      raise ActiveRecord::RecordNotFound unless subscription
      { next_event_id: subscription.reconcile!(after: optional_string_argument(arguments, "after")) }
    end
  end

  def review_record(arguments)
    with_review_board(arguments, %w[ item_id expected_revision action outcome blocker ]) do |_board, user, subscription|
      raise ActiveRecord::RecordNotFound unless subscription
      action = required_string_argument(arguments, "action")
      if action.in?(%w[ hand_back complete ]) && !self.class.tool_definition("move_card")
        raise Mcp::Toolbox::Forbidden
      end
      item = subscription.record(item_id: required_identifier_argument(arguments, "item_id"), actor: user,
        expected_revision: required_string_argument(arguments, "expected_revision"), action: action,
        outcome: required_string_argument(arguments, "outcome").strip, blocker: optional_string_argument(arguments, "blocker").to_s.strip)
      { receipt: review_receipt_hash(item) }
    end
  end

  private
    def pending_review_for(card, user)
      return unless Mcp::ReviewSubscription.enabled? && card.active_workflow_column
      return unless self.class.tool_definition("review_record") && self.class.tool_definition("move_card")

      subscription = Mcp::ReviewSubscription.for_grant(@access_token, card.board)
      if subscription && subscription.user_id == user.id
        item = subscription.items.pending.find_by(card: card, column_id: card.column_id)
        if item && subscription.latest_activity(card)&.id == item.event_id
          destination = card.board.columns.find_by(id: subscription.columns.fetch("in_progress"))
          { id: item.id, card_id: card.id, revision: card_revision(card), handoff: destination.name } if destination
        end
      end
    end

    def with_review_board(arguments, allowed)
      if (arguments.keys - %w[ account_id board_id ] - allowed).any?
        raise Mcp::Toolbox::Error.new("Unexpected review argument", code: -32602)
      end

      with_account(required_account_identifier(arguments)) do |_account, user|
        board = user.boards.find(required_identifier_argument(arguments, "board_id"))
        yield board, user, Mcp::ReviewSubscription.for_grant(@access_token, board)
      end
    end

    def review_item_hash(item)
      card = item.card
      {
        id: item.id, event_id: item.event_id, card_id: card.id, number: card.number, title: card.title,
        column_id: item.column_id, revision: card_revision(card),
        owners: card.assignees.select { it.active? && !it.system? }.map { user_summary_hash(it) },
        requested_decision: card.description.to_plain_text.squish.truncate(320).presence || card.title,
        evidence_url: card_url(Current.account, card), updated_at: item.occurred_at.utc.iso8601,
        activity: item.event.action.humanize, creator: user_summary_hash(item.event.creator),
        receipt: item.reviewed_at? ? review_receipt_hash(item) : nil
      }
    end

    def review_receipt_hash(item)
      { actor: user_summary_hash(item.reviewed_by), action: item.action, outcome: item.outcome,
        evidence_url: card_url(Current.account, item.card), blocker: item.blocker, recorded_at: item.reviewed_at.utc.iso8601 }
    end
end
