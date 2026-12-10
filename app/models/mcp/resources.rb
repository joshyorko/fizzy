class Mcp::Resources
  class Error < Mcp::Toolbox::Error
  end

  def initialize(access_token:, url_context:)
    @access_token = access_token
    @identity = access_token.identity
    @url_context = url_context
  end

  def list(include_ui: false)
    items = [
      resource("fizzy://accounts", "Accounts", "Accessible Fizzy accounts")
    ] + each_account.flat_map { |account, user| account_resources(account, user) }

    include_ui ? items + Mcp::Apps.resource_definitions : items
  end

  def read(uri)
    raise Error.new("Unsupported resource URI", code: -32602) unless uri.is_a?(String) && uri.present?

    if Mcp::Apps.ui_uri?(uri)
      Mcp::Apps.read(uri)
    else
      payload = payload_for(uri)

      {
        contents: [
          {
            uri: uri,
            mimeType: "application/json",
            text: JSON.pretty_generate(payload)
          }
        ]
      }
    end
  end

  private
    def account_resources(account, user)
      account_overview = [
        resource("fizzy://accounts/#{account.id}/overview", "#{account.name} overview", "Account boards and recent cards")
      ]
      board_resources = user.boards.ordered_by_recently_accessed.limit(25).map do |board|
        resource("fizzy://accounts/#{account.id}/boards/#{board.id}", board.name, "Board summary")
      end
      card_resources = user.accessible_cards.published.latest.limit(25).map do |card|
        resource("fizzy://accounts/#{account.id}/cards/#{card.id}", card.title, "Card summary")
      end

      account_overview + board_resources + card_resources
    end

    def resource(uri, name, description)
      {
        uri: uri,
        name: name,
        description: description,
        mimeType: "application/json"
      }
    end

    def payload_for(uri)
      segments = uri_segments(uri)

      case segments
      in [ "accounts" ]
        { accounts: each_account.map { |account, user| account_hash(account, user) } }
      in [ "accounts", account_id, "overview" ]
        with_account(account_id) { |account, user| overview_hash(account, user) }
      in [ "accounts", account_id, "boards", board_id ]
        with_account(account_id) { |_account, user| board_resource_hash(find_board_for_user(user, board_id)) }
      in [ "accounts", account_id, "cards", card_id ]
        with_account(account_id) { |account, user| card_resource_hash(account, find_card_for_user(user, card_id)) }
      else
        raise Error.new("Resource not found", code: -32004)
      end
    end

    def uri_segments(uri)
      raise Error.new("Unsupported resource URI", code: -32602) unless uri.start_with?("fizzy://")

      uri.delete_prefix("fizzy://").split("/").reject(&:blank?)
    end

    def overview_hash(account, user)
      {
        account: account_hash(account, user),
        boards: user.boards.ordered_by_recently_accessed.includes(:columns).limit(25).map { |board| board_hash(board) },
        recent_cards: user.accessible_cards.published.preloaded.latest.limit(25).map { |card| card_summary_hash(account, card) }
      }
    end

    def board_resource_hash(board)
      {
        board: board_hash(board),
        columns: board.columns.sorted.map { |column| column_hash(column) },
        system_columns: Board.system_column_names,
        recent_cards: board.cards.published.preloaded.latest.limit(25).map { |card| card_summary_hash(board.account, card) }
      }
    end

    def card_resource_hash(account, card)
      {
        card: card_summary_hash(account, card).merge(
          description: card.description.to_plain_text.truncate(1_000),
          tags: card.tags.alphabetically.map(&:hashtag),
          golden: card.golden?,
          assignees: card.assignees.active.alphabetically.map { |assignee| { id: assignee.id, name: assignee.name } },
          steps: card.steps.order(:created_at, :id).map { |step| { id: step.id, content: step.content, completed: step.completed? } }
        )
      }
    end

    def account_hash(account, user)
      {
        id: account.id,
        external_account_id: account.external_account_id.to_s,
        name: account.name,
        slug: account.slug,
        role: user.role
      }
    end

    def board_hash(board)
      {
        id: board.id,
        name: board.name,
        uri: "fizzy://accounts/#{board.account_id}/boards/#{board.id}",
        columns_count: board.columns.size
      }
    end

    def column_hash(column)
      {
        id: column.id,
        name: column.name
      }
    end

    def card_summary_hash(account, card)
      {
        id: card.id,
        number: card.number,
        title: card.title,
        uri: "fizzy://accounts/#{account.id}/cards/#{card.id}",
        url: @url_context.card_url(card, script_name: account.slug),
        board_id: card.board_id,
        column_id: card.active_workflow_column&.id,
        status: card.board_column_name
      }
    end

    def find_board_for_user(user, board_id)
      user.boards.includes(:columns).find_by(id: board_id) || raise(Error.new("Resource not found", code: -32004))
    end

    def find_card_for_user(user, identifier)
      relation = user.accessible_cards.published.preloaded
      card = if identifier.to_s.match?(/\A\d+\z/)
        relation.find_by(number: identifier.to_i)
      else
        relation.find_by(id: identifier)
      end

      card || raise(Error.new("Resource not found", code: -32004))
    end

    def with_account(identifier)
      raw_identifier = identifier.to_s.delete_prefix("/")
      scope = accessible_accounts
      account = if raw_identifier.match?(/\A\d+\z/)
        scope.find_by(external_account_id: raw_identifier.to_i) || scope.find_by(id: raw_identifier)
      else
        scope.find_by(id: raw_identifier)
      end
      user = @identity.users.active.find_by(account: account)

      if account && user
        Current.with(account: account, identity: @identity, user: user) { yield account, user }
      else
        raise Error.new("Resource not found", code: -32004)
      end
    end

    def each_account
      users = @identity.users_with_active_accounts.active.includes(:account)
      users = users.where(account_id: @access_token.account_id) if @access_token.account_bound?
      users.map { |user| [ user.account, user ] }
    end

    def accessible_accounts
      if @access_token.account_bound?
        @identity.accounts.active.where(id: @access_token.account_id)
      else
        @identity.accounts.active
      end
    end
end
