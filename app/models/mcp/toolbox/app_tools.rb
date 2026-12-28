module Mcp::Toolbox::AppTools
  def fizzy_launch(_arguments)
    memberships = each_account
    if memberships.one?
      account, @last_user = memberships.first
      @last_account_id = account.id
    end
    accounts = memberships.map do |account, _user|
      { id: account.id, external_account_id: account.external_account_id.to_s, name: account.name }
    end
    { accounts: accounts, values: workspace_values, origin: Mcp::Apps.origin }
  end

  def fizzy_open(arguments)
    url = required_string_argument(arguments, "url")
    path = url.delete_prefix(Mcp::Apps.origin)
    route = %r{\A/(\d+)/(boards|cards)/([a-z0-9]+)\z}.match(path)
    raise Mcp::Toolbox::Error.new("Invalid Fizzy link", code: -32602) unless route && url == Mcp::Apps.origin + path

    with_account(route[1]) do |account, user|
      raise ActiveRecord::RecordNotFound unless account.external_account_id.to_s == route[1]
      if route[2] == "boards"
        raise ActiveRecord::RecordNotFound unless user.boards.find(route[3]).id == route[3]
      else
        raise ActiveRecord::RecordNotFound unless route[3].match?(/\A[1-9]\d*\z/)
        find_card_for_user(user, route[3])
      end
    end
    fizzy_launch({}).merge(path: path)
  end

  def fizzy_mentions(arguments)
    query = optional_string_argument(arguments, "query")
    raise Mcp::Toolbox::Error.new("Invalid search text", code: -32602) unless query && query.length <= 200
    account_id = account_identifier(arguments)
    board_id = optional_identifier_argument(arguments, "board_id")
    if board_id.present? && account_id.blank?
      raise Mcp::Toolbox::Error.new("account_id is required with board_id", code: -32602)
    end

    memberships = account_id.present? ? [ with_account(account_id) { |account, user| [ account, user ] } ] : each_account
    number = /\A#?([1-9]\d{0,17})\z/.match(query.strip)&.[](1)
    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.strip.downcase, "!")}%"
    items = []
    memberships.each do |account, user|
      with_current(account, user) do
        boards = board_id.present? ? user.boards.where(id: board_id) : user.boards
        cards = user.accessible_cards.published.where(board_id: boards.select(:id)).preload(:board)
        if number
          cards = cards.where(number: number.to_i)
        else
          boards.where("lower(boards.name) LIKE ? ESCAPE '!'", pattern).alphabetically.limit(5).each do |board|
            items << workspace_link(account, "boards", board.id, board.name, account.name)
          end
          cards = cards.where("lower(cards.title) LIKE ? ESCAPE '!'", pattern).latest
        end
        cards.limit(10).each do |card|
          items << workspace_link(account, "cards", card.id, "##{card.number} #{card.title}", "#{card.board.name} · #{account.name}")
        end
      end
      break if items.size >= 10
    end
    items = items.first(10)
    duplicates = items.map { |item| item[:name] }.tally
    items.each do |item|
      item[:name] += " (#{item[:uri].last(8)})" if duplicates[item[:name]] > 1
    end
    { items: items }
  end

  def fizzy_preferences(_arguments)
    values = workspace_values
    account_choices, board_choices = workspace_choices
    fields = {
      account_id: { type: "string", title: "Account", description: "Choose an accessible account or leave empty to choose on launch.", enum: [ "", *account_choices.keys ] },
      board_id: { type: "string", title: "Board", description: "Choose an accessible board in the selected account.", enum: [ "", *board_choices.keys ] },
      compact: { type: "boolean", title: "Compact cards" }
    }
    {
      schema: { type: "object", properties: fields },
      values: values.merge("account_id" => account_choices.key(values["account_id"]) || "", "board_id" => board_choices.key(values["board_id"]) || ""),
      layout: [ { kind: "group", title: "Workspace", items: fields.keys.map { |key| { kind: "property", property: key.to_s } } } ]
    }
  end

  def fizzy_preferences_update(arguments)
    patch = arguments["set"]
    unless patch.is_a?(Hash) && patch.any? && (patch.keys - %w[ account_id board_id compact ]).empty? &&
        patch.except("compact").values.all? { |v| v.is_a?(String) } && [ true, false ].include?(patch.fetch("compact", false))
      raise Mcp::Toolbox::Error.new("Invalid settings", code: -32602)
    end

    settings = workspace_settings
    settings.with_lock do
      current = workspace_values(settings)
      accounts, boards = workspace_choices
      values = current.merge(patch)
      values["account_id"] = accounts.fetch(values["account_id"], values["account_id"])
      values["board_id"] = boards.fetch(values["board_id"], values["board_id"])
      values["board_id"] = "" if current["account_id"] != values["account_id"] && !patch.key?("board_id")
      validate_workspace(values)
      settings.update!(fizzy_app_preferences: values)
      { values: fizzy_preferences({}).fetch(:values) }
    end
  end

  private
    def workspace_link(account, kind, id, title, description)
      { type: "resource_link", uri: "fizzy://accounts/#{account.id}/#{kind}/#{id}", name: "#{title} · #{description}",
        title: title, description: description, mimeType: "application/json" }
    end

    def workspace_settings
      user = each_account.min_by { |account, _| account.id }&.last
      raise ActiveRecord::RecordNotFound unless user
      user.settings
    end

    def workspace_choices
      accounts, boards = {}, {}
      each_account.each do |account, user|
        label = "#{account.name} (#{account.external_account_id})"
        accounts[label] = account.id
        choices = user.boards.alphabetically.pluck(:name, :id)
        duplicates = choices.map(&:first).tally
        choices.each do |name, id|
          board = duplicates[name] > 1 ? "#{name} (#{id.last(8)})" : name
          boards["#{board} · #{label}"] = id
        end
      end
      [ accounts, boards ]
    end

    def workspace_values(settings = workspace_settings)
      defaults = { "account_id" => "", "board_id" => "", "compact" => false }
      values = defaults.merge(settings.fizzy_app_preferences || {})
      validate_workspace(values)
      values
    rescue ActiveRecord::RecordNotFound
      defaults
    end

    def validate_workspace(values)
      return if values["account_id"].empty? && values["board_id"].empty?

      account, user = each_account.find { |a, _| [ a.id, a.external_account_id.to_s ].include?(values["account_id"]) }
      raise ActiveRecord::RecordNotFound unless user
      values["account_id"] = account.id
      if values["board_id"].present?
        raise ActiveRecord::RecordNotFound unless user.boards.find_by!(id: values["board_id"], account_id: account.id).id == values["board_id"]
      end
    end
end
