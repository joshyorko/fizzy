module Mcp::Toolbox::Parity
  def board_delete(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      ensure_board_admin!(user, board)
      board.destroy!
      { deleted: true }
    end
  end

  def column_show(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      column = board.columns.find(required_identifier_argument(arguments, "column_id"))
      cards, page, next_page = paginate_relation(column.cards.active.latest.with_golden_first.preloaded, arguments)
      { column: column_hash(column), cards: cards.map { |card| card_hash(account, card) }, page: page, next_page: next_page }
    end
  end

  def column_reorder(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      column = board.columns.find(required_identifier_argument(arguments, "column_id"))
      case required_string_argument(arguments, "direction")
      when "left" then column.move_left
      when "right" then column.move_right
      else raise Mcp::Toolbox::Error.new("direction must be left or right", code: -32602)
      end
      { column: column_hash(column.reload) }
    end
  end

  def attachment_list(arguments)
    with_found_card(arguments) do |_account, _user, card|
      contents = [ card.description, *card.comments.map(&:body) ]
      blobs = contents.flat_map { |content| content.embeds.blobs.to_a }
      blobs << card.image.blob if card.image.attached?
      { attachments: blobs.uniq.map { |blob| attachment_hash(blob) } }
    end
  end

  def step_show(arguments)
    with_found_card(arguments) do |_account, _user, card|
      { step: step_hash(card.steps.find(required_identifier_argument(arguments, "step_id"))) }
    end
  end

  def comment_show(arguments)
    with_found_card(arguments) do |account, _user, card|
      { comment: comment_hash(account, card.comments.preloaded.find(required_identifier_argument(arguments, "comment_id"))) }
    end
  end

  def card_publish(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      card = user.accessible_cards.drafted.where(creator: user).find(required_identifier_argument(arguments, "card_id"))
      card.publish
      { card: card_hash(account, card.reload), metadata: card_metadata(account, card) }
    end
  end

  def card_reopen(arguments)
    with_found_card(arguments) do |account, user, card|
      card.reopen(user: user) if card.closed?
      reloaded = Card.preloaded.find(card.id)
      { card: card_hash(account, reloaded), metadata: card_metadata(account, reloaded) }
    end
  end

  def card_read_state(arguments)
    with_found_card(arguments) do |_account, user, card|
      read = boolean_argument(arguments, "read")
      read ? card.read_by(user) : card.unread_by(user)
      { read: read }
    end
  end

  def card_tag_remove(arguments)
    with_found_card(arguments) do |_account, _user, card|
      tag = card.account.tags.find(required_identifier_argument(arguments, "tag_id"))
      card.taggings.destroy_by(tag: tag)
      { tagged: card.taggings.exists?(tag: tag) }
    end
  end

  def card_image_assign(arguments)
    with_locked_card(arguments) do |_account, _user, card|
      signed_id = required_string_argument(arguments, "image_signed_id")
      blob = ActiveStorage::Blob.find_signed(signed_id)
      raise Mcp::Toolbox::Error.new("Image attachment is not available on this board", code: -32602) unless blob&.image? && !blob.attachments.exists? && allowed_attachment?(blob, card.board)
      card.update!(image: signed_id)
      { card: card_hash(card.account, card.reload), metadata: card_metadata(card.account, card) }
    end
  end

  def card_image_remove(arguments)
    with_locked_card(arguments) do |_account, _user, card|
      card.image.purge_later if card.image.attached?
      { deleted: true }
    end
  end

  def notification_tray(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      notifications = visible_notifications(user).includes(:creator, :card).order(updated_at: :desc)
      rows = notifications.unread.limit(100).to_a
      if rows.size < 100 && arguments.key?("include_read") && boolean_argument(arguments, "include_read")
        rows.concat(notifications.read.limit(100 - rows.size))
      end
      { unread_count: notifications.unread.count, notifications: rows.map { |notification| notification_hash(account, notification) } }
    end
  end

  def user_profile_show(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      { user: account_user_hash(user) }
    end
  end

  def user_profile_update(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      user = editable_user(user, arguments)
      user.update!(name: required_string_argument(arguments, "name"))
      { user: account_user_hash(user.reload) }
    end
  end

  def user_avatar_remove(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      user = editable_user(user, arguments)
      user.avatar.purge_later if user.avatar.attached?
      { deleted: true }
    end
  end

  def board_involvement(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      access = user.accesses.find_by!(board_id: required_identifier_argument(arguments, "board_id"))
      involvement = required_string_argument(arguments, "involvement")
      raise Mcp::Toolbox::Error.new("Invalid involvement", code: -32602) unless Access.involvements.key?(involvement)

      access.update!(involvement: involvement)
      { involvement: access.involvement }
    end
  end

  def account_settings_show(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      { account: account_hash(account, user), created_at: account.created_at.utc.iso8601, auto_postpone_period_in_days: account.entropy.auto_postpone_period_in_days }
    end
  end

  def user_show(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      member = account.users.active.find(required_identifier_argument(arguments, "user_id"))
      { user: account_user_hash(member) }
    end
  end

  def notification_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      notifications = visible_notifications(user).includes(:creator, :card).order(updated_at: :desc)
      notifications = notifications.unread if arguments.key?("unread") && boolean_argument(arguments, "unread")
      rows, page, next_page = paginate_relation(notifications, arguments)
      { notifications: rows.map { |notification| notification_hash(account, notification) }, page: page, next_page: next_page }
    end
  end

  def notification_mark_read(arguments)
    update_notification_read_state(arguments, read: true)
  end

  def notification_mark_unread(arguments)
    update_notification_read_state(arguments, read: false)
  end

  def notification_mark_all_read(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      notifications = visible_notifications(user).unread
      updated = notifications.count
      notifications.read_all
      { updated: updated }
    end
  end

  def reaction_list(arguments)
    with_found_card(arguments) do |_account, _user, card|
      reactable = reaction_target(card, arguments)
      { reactions: reactable.reactions.includes(:reacter).ordered.map { |reaction| reaction_hash(reaction) } }
    end
  end

  def reaction_create(arguments)
    with_found_card(arguments) do |_account, user, card|
      reactable = reaction_target(card, arguments)
      reaction = Current.with(user: user) { reactable.reactions.create!(content: required_string_argument(arguments, "content")) }
      { reaction: reaction_hash(reaction) }
    end
  end

  def reaction_delete(arguments)
    with_found_card(arguments) do |_account, user, card|
      reaction = reaction_target(card, arguments).reactions.find_by!(id: required_identifier_argument(arguments, "reaction_id"), reacter: user)
      reaction.destroy!
      { reaction: nil }
    end
  end

  def tag_create(arguments)
    with_found_card(arguments) do |_account, _user, card|
      title = normalized_tag_title(required_string_argument(arguments, "title")) || raise(Mcp::Toolbox::Error.new("title is required", code: -32602))
      tag = card.account.tags.find_or_create_by!(title: title)
      card.taggings.find_or_create_by!(tag: tag)
      { tag: tag_hash(tag) }
    end
  end

  def tag_update(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      raise ActiveRecord::RecordNotFound unless user.admin?
      tag = account.tags.find(required_identifier_argument(arguments, "tag_id"))
      title = normalized_tag_title(required_string_argument(arguments, "title")) || raise(Mcp::Toolbox::Error.new("title is required", code: -32602))
      tag.update!(title: title)
      { tag: tag_hash(tag) }
    end
  end

  def tag_delete(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      raise ActiveRecord::RecordNotFound unless user.admin?
      tag = account.tags.unused.find(required_identifier_argument(arguments, "tag_id"))
      tag.destroy!
      { tag: nil }
    end
  end

  def board_access_update(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      ensure_board_admin!(user, board)
      member = account.users.active.find(required_identifier_argument(arguments, "user_id"))
      action = required_string_argument(arguments, "access")
      raise Mcp::Toolbox::Error.new("access must be grant or revoke", code: -32602) unless action.in?(%w[ grant revoke ])

      if action == "grant"
        involvement = optional_string_argument(arguments, "involvement").presence || "access_only"
        raise Mcp::Toolbox::Error.new("involvement must be access_only or watching", code: -32602) unless involvement.in?(%w[ access_only watching ])
        board.accesses.find_or_create_by!(user: member).update!(involvement: involvement)
      else
        raise Mcp::Toolbox::Error.new("Cannot revoke individual access while all-account access is enabled", code: -32602) if board.all_access?
        raise Mcp::Toolbox::Error.new("Cannot remove yourself", code: -32602) if member == user
        board.accesses.find_by(user: member)&.destroy!
      end

      access = board.accesses.find_by(user: member)
      { board: board_hash(board), access: access && { user: user_summary_hash(member), involvement: access.involvement } }
    end
  end

  def board_update(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      ensure_board_admin!(user, board)
      attributes = {}
      attributes[:name] = required_string_argument(arguments, "name") if arguments.key?("name")
      if arguments.key?("auto_postpone_period_in_days")
        attributes[:auto_postpone_period_in_days] = integer_argument(arguments["auto_postpone_period_in_days"], "auto_postpone_period_in_days")
      end
      if arguments.key?("all_access")
        attributes[:all_access] = boolean_argument(arguments, "all_access")
      end
      attributes[:public_description] = rich_text(optional_string_argument(arguments, "public_description"), board) if arguments.key?("public_description")
      if attributes.empty? && !arguments.key?("user_ids")
        raise Mcp::Toolbox::Error.new("No board settings supplied", code: -32602)
      end
      board.with_lock do
        board.update!(attributes)
        if arguments.key?("user_ids")
          ids = string_array_argument(arguments["user_ids"], "user_ids").uniq
          members = board.account.users.active.where(id: ids).to_a
          if board.all_access? || !ids.include?(user.id) || members.map(&:id).sort != ids.sort
            raise Mcp::Toolbox::Error.new("Choose active members including yourself for a private board", code: -32602)
          end
          existing = board.users.to_a
          board.accesses.revise(granted: members - existing, revoked: existing - members)
        end
      end
      { board: board_hash(board), published: board.published? }
    end
  end

  def board_publish(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      ensure_board_admin!(user, board)
      board.publish
      { board: board_hash(board), published: board.published? }
    end
  end

  def board_unpublish(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      ensure_board_admin!(user, board)
      board.unpublish
      { board: board_hash(board), published: board.reload.published? }
    end
  end

  def user_preferences_show(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      preferences_hash(user)
    end
  end

  def user_preferences_update(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      attributes = {}
      if arguments.key?("timezone_name")
        timezone_name = required_string_argument(arguments, "timezone_name")
        raise Mcp::Toolbox::Error.new("timezone_name must be a valid IANA time zone", code: -32602) unless ActiveSupport::TimeZone[timezone_name]
        attributes[:timezone_name] = timezone_name
      end
      if arguments.key?("bundle_email_frequency")
        frequency = required_string_argument(arguments, "bundle_email_frequency")
        raise Mcp::Toolbox::Error.new("Invalid bundle_email_frequency", code: -32602) unless frequency.in?(User::Settings.bundle_email_frequencies.keys)
        attributes[:bundle_email_frequency] = frequency
      end
      raise Mcp::Toolbox::Error.new("No preferences supplied", code: -32602) if attributes.empty?
      user.settings.update!(attributes)
      preferences_hash(user)
    end
  end

  def step_delete(arguments)
    with_found_card(arguments) do |_account, _user, card|
      card.steps.find(required_identifier_argument(arguments, "step_id")).destroy!
      { deleted: true }
    end
  end

  def comment_delete(arguments)
    with_found_card(arguments) do |_account, user, card|
      card.comments.where(creator: user).find(required_identifier_argument(arguments, "comment_id")).destroy!
      { deleted: true }
    end
  end

  def column_delete(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      column = board.columns.find(required_identifier_argument(arguments, "column_id"))
      raise Mcp::Toolbox::Error.new("Move or remove the column's cards before deleting it", code: -32602) if column.cards.exists?
      column.destroy!
      { deleted: true }
    end
  end

  def card_delete(arguments)
    with_locked_card(arguments) do |_account, user, card|
      raise ActiveRecord::RecordNotFound unless user.can_administer_card?(card)
      card.destroy!
      { deleted: true }
    end
  end

  private
    def editable_user(user, arguments)
      return user unless arguments.key?("user_id")

      member = user.account.users.active.find(required_identifier_argument(arguments, "user_id"))
      raise ActiveRecord::RecordNotFound unless user.can_change?(member)
      member
    end

    def visible_notifications(user)
      user.notifications.where(card_id: user.accessible_cards.published.select(:id))
    end

    def update_notification_read_state(arguments, read:)
      with_account(required_account_identifier(arguments)) do |_account, user|
        notification = visible_notifications(user).find(required_identifier_argument(arguments, "notification_id"))
        read ? notification.read : notification.unread
        { updated: 1 }
      end
    end

    def reaction_target(card, arguments)
      if (comment_id = optional_identifier_argument(arguments, "comment_id")).present?
        card.comments.find(comment_id)
      else
        card
      end
    end

    def ensure_board_admin!(user, board)
      raise Mcp::Toolbox::Forbidden, "Board administration permission required" unless user.can_administer_board?(board)
    end

    def attachment_hash(blob)
      { filename: blob.filename.to_s, content_type: blob.content_type, byte_size: blob.byte_size, image: blob.image? }
    end

    def notification_hash(account, notification)
      { id: notification.id, read: notification.read?, created_at: notification.created_at.utc.iso8601,
        card: card_hash(account, notification.card), creator: user_summary_hash(notification.creator) }
    end

    def reaction_hash(reaction)
      { id: reaction.id, content: reaction.content, reacter: user_summary_hash(reaction.reacter), created_at: reaction.created_at.utc.iso8601 }
    end

    def preferences_hash(user)
      { timezone_name: user.settings.timezone_name.presence || "UTC", bundle_email_frequency: user.settings.bundle_email_frequency }
    end
end
