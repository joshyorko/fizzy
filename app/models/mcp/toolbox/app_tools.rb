module Mcp::Toolbox::AppTools
  def fizzy_launch(_arguments)
    accounts = each_account.map do |account, _user|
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
    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.strip.downcase, "!")}%"
    items = []
    each_account.each do |account, user|
      with_current(account, user) do
        boards = user.boards.where("lower(boards.name) LIKE ? ESCAPE '!'", pattern).alphabetically.limit(5)
        cards = user.accessible_cards.published.where("lower(cards.title) LIKE ? ESCAPE '!'", pattern).latest.limit(10)
        boards.each { |board| items << workspace_link(account, "boards", board.id, board.name) }
        cards.each { |card| items << workspace_link(account, "cards", card.id, "##{card.number} #{card.title}") }
      end
      break if items.size >= 10
    end
    { items: items.first(10) }
  end

  def fizzy_preferences(_arguments)
    fields = {
      account_id: { type: "string", title: "Account ID", description: "Leave empty to choose on launch." },
      board_id: { type: "string", title: "Board ID", description: "An accessible board in this account." },
      compact: { type: "boolean", title: "Compact cards" }
    }
    {
      schema: { type: "object", properties: fields }, values: workspace_values,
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
      values = current.merge(patch)
      values["board_id"] = "" if current["account_id"] != values["account_id"] && !patch.key?("board_id")
      validate_workspace(values)
      settings.update!(fizzy_app_preferences: values)
      { values: values }
    end
  end

  private
    def workspace_link(account, kind, id, title)
      { type: "resource_link", uri: "fizzy://accounts/#{account.id}/#{kind}/#{id}", name: title, mimeType: "application/json" }
    end

    def workspace_settings
      user = each_account.min_by { |account, _| account.id }&.last
      raise ActiveRecord::RecordNotFound unless user
      user.settings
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
        raise ActiveRecord::RecordNotFound unless user.boards.find(values["board_id"]).id == values["board_id"]
      end
    end
end
