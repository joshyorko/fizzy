module Mcp::Toolbox::Workflows
  def activity_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      events = user.accessible_events.activities.reverse_chronologically
      if board_id = optional_identifier_argument(arguments, "board_id").presence
        events = events.for_boards(user.boards.find(board_id).id)
      end
      events = events.for_creators(optional_identifier_argument(arguments, "creator_id"))
      events = events.where(board_id: filter_values(arguments, "board_ids")) if arguments.key?("board_ids")
      events = events.where(creator_id: filter_values(arguments, "creator_ids")) if arguments.key?("creator_ids")
      rows, page, next_page = paginate_relation(events.preloaded, arguments)
      { activities: rows.map { |event| activity_hash(account, event) }, page: page, next_page: next_page }
    end
  end

  def board_create(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      all_access = arguments.key?("all_access") && boolean_argument(arguments, "all_access")
      board = account.boards.create!(creator: user, name: required_string_argument(arguments, "name"), all_access: all_access)
      { board: board_hash(board) }
    end
  end

  def board_access_list(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      accesses = board.accesses.joins(:user).merge(User.active).includes(:user).order(:id)
      rows, page, next_page = paginate_relation(accesses, arguments)
      {
        accesses: rows.map { |access| { user: user_summary_hash(access.user), involvement: access.involvement } },
        page: page, next_page: next_page
      }
    end
  end

  def column_create(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      attributes = { name: required_string_argument(arguments, "name") }
      attributes[:color] = column_color_value(required_string_argument(arguments, "color")) if arguments.key?("color")
      { column: column_hash(board.columns.create!(attributes)) }
    end
  end

  def card_move_to_board(arguments)
    with_found_card(arguments) do |account, user, card|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      card.move_to(board) unless card.board == board
      { card: card_hash(account, card.reload), metadata: card_metadata(account, card) }
    end
  end

  def comment_update(arguments)
    with_locked_card(arguments) do |account, user, card|
      comment = card.comments.where(creator: user).find(required_identifier_argument(arguments, "comment_id"))
      comment.update!(body: rich_text(required_string_argument(arguments, "body"), card.board))
      { comment: comment_hash(account, comment.reload) }
    end
  end

  def card_watch(arguments)
    with_found_card(arguments) do |_account, user, card|
      if boolean_argument(arguments, "watching")
        card.watch_by(user)
      else
        card.unwatch_by(user)
      end
      { watching: card.watched_by?(user) }
    end
  end

  def card_pin(arguments)
    with_found_card(arguments) do |_account, user, card|
      if boolean_argument(arguments, "pinned")
        card.pin_by(user)
      elsif card.pinned_by?(user)
        card.unpin_by(user)
      end
      { pinned: card.pinned_by?(user) }
    end
  end

  def pin_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      cards = user.accessible_cards.published.joins(:pins).merge(user.pins.ordered).preloaded
      rows, page, next_page = paginate_relation(cards, arguments)
      { cards: rows.map { |card| card_hash(account, card) }, page: page, next_page: next_page }
    end
  end

  def step_list(arguments)
    with_found_card(arguments) do |_account, _user, card|
      { steps: step_hashes(card) }
    end
  end

  private
    def activity_hash(account, event)
      card = event.card
      url = if event.eventable.is_a?(Comment)
        @url_context.card_comment_url(card, event.eventable, script_name: account.slug)
      else
        card_url(account, card)
      end

      {
        id: event.id, action: event.action, created_at: event.created_at.utc.iso8601,
        board: board_hash(event.board), creator: user_summary_hash(event.creator),
        card_id: card.id, title: card.title, url: url
      }
    end

    def filter_values(arguments, key)
      values = string_array_argument(arguments[key], key)
      if values.size > 100 || values.any?(&:blank?)
        raise Mcp::Toolbox::Error.new("#{key} accepts up to 100 nonblank values", code: -32602)
      end
      values.uniq
    end

    def filter_card_sets(cards, arguments)
      cards = cards.active if arguments.key?("column_id") || arguments.key?("column_ids")
      { "board_ids" => :board_id, "column_ids" => :column_id, "card_ids" => :id, "creator_ids" => :creator_id }.each do |key, column|
        cards = cards.where(column => filter_values(arguments, key)) if arguments.key?(key)
      end
      cards = cards.assigned_to(filter_values(arguments, "assignee_ids")) if arguments.key?("assignee_ids")
      cards = cards.closed_by(filter_values(arguments, "closer_ids")) if arguments.key?("closer_ids")
      if arguments.key?("tag_ids")
        tag_ids = filter_values(arguments, "tag_ids")
        cards = tag_ids.empty? ? cards.none : tag_ids.reduce(cards) { |result, tag_id| result.tagged_with(tag_id) }
      end
      if arguments.key?("assignment_status")
        unless required_string_argument(arguments, "assignment_status") == "unassigned"
          raise Mcp::Toolbox::Error.new("assignment_status must be unassigned", code: -32602)
        end
        cards = cards.unassigned
      end
      cards
    end

    def filter_card_history(cards, arguments)
      if creator_id = optional_identifier_argument(arguments, "creator_id").presence
        cards = cards.where(creator_id: creator_id)
      end
      if closer_id = optional_identifier_argument(arguments, "closer_id").presence
        cards = cards.closed_by(closer_id)
      end
      if creation = time_window(arguments, "creation")
        cards = cards.where(created_at: creation)
      end
      if closure = time_window(arguments, "closure")
        cards = cards.closed_at_window(closure)
      end
      if stale_before = timestamp(arguments, "stale_before")
        cards = cards.where(last_active_at: ...stale_before)
      end

      %w[ created closed ].each do |prefix|
        after = timestamp(arguments, "#{prefix}_after")
        before = timestamp(arguments, "#{prefix}_before")
        next unless after || before

        if after && before && after >= before
          raise Mcp::Toolbox::Error.new("Invalid #{prefix} range", code: -32602)
        end

        window = after...before
        cards = prefix == "created" ? cards.where(created_at: window) : cards.closed_at_window(window)
      end
      cards
    end

    def time_window(arguments, key)
      if value = optional_string_argument(arguments, key)
        TimeWindowParser.parse(value) || raise(Mcp::Toolbox::Error.new("Invalid #{key} window", code: -32602))
      end
    end

    def timestamp(arguments, key)
      if value = optional_string_argument(arguments, key)
        Time.zone.rfc3339(value)
      end
    rescue ArgumentError
      raise Mcp::Toolbox::Error.new("#{key} must be an RFC 3339 timestamp", code: -32602)
    end
end
