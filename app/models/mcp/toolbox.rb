class Mcp::Toolbox
  class Error < StandardError
    attr_reader :code

    def initialize(message, code: -32000)
      @code = code
      super(message)
    end
  end

  class Forbidden < Error
    def initialize(message = "Insufficient scope")
      super(message, code: -32003)
    end
  end

  COLUMN_COLOR_OPTIONS = Color::COLORS.map { |color| "#{color.name} (#{color.value})" }.join(", ")

  class << self
    def tool_definitions(include_ui: true)
      all_tool_definitions.reject do |tool|
        tool_disabled?(tool[:name]) || (read_only_mode? && write_tool_definition?(tool))
      end.map { |tool| include_ui ? with_ui_meta(tool) : tool }
    end

    def write_tool_name?(name)
      definition = all_tool_definitions.find { |tool| tool[:name] == name }
      definition.present? && write_tool_definition?(definition)
    end

    private
      def all_tool_definitions
        [
        read_tool("search", "Search cards", "Use this when the user wants to find Fizzy cards by text.", {
          query: string_schema("Search terms")
        }, required: [ "query" ]),
        read_tool("fetch", "Fetch card", "Use this when the user wants the full details for one Fizzy card found by search.", {
          id: string_schema("Card id returned by search")
        }, required: [ "id" ]),
        read_tool("identity_show", "Show identity", "Use this when the user asks which Fizzy identity is connected.", {}),
        read_tool("account_list", "List accounts", "Use this when the user needs to choose or confirm a Fizzy account.", {}),
        read_tool("board_list", "List boards", "Use this when the user wants to see accessible Fizzy boards in an account.", {
          account_id: string_schema("Account id or account slug"),
          limit: integer_schema("Maximum results"),
          cursor: cursor_schema
        }, required: [ "account_id" ]),
        read_tool("board_show", "Show board", "Use this when the user wants details and active workflow columns for one Fizzy board.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id")
        }, required: [ "account_id", "board_id" ]),
        read_tool("board_view", "View board", "Use this when the user wants an interactive or summarized kanban view of a Fizzy board with its real workflow columns, system columns (Maybe?, Not Now, Done), and bounded recent cards.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id"),
          limit: integer_schema("Maximum cards to include across lanes (default 50, max 100)", maximum: 100)
        }, required: [ "account_id", "board_id" ]),
        read_tool("user_list", "List users", "Use this when the user wants active people in a Fizzy account or on a specific board (for example before assigning a card).", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Optional board id to list only active users with access to that board"),
          limit: integer_schema("Maximum results"),
          cursor: cursor_schema
        }, required: [ "account_id" ]),
        read_tool("column_list", "List columns", "Use this when the user wants the active workflow columns on a Fizzy board. System columns such as Maybe?, Not Now, and Done are not user-created workflow columns.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id")
        }, required: [ "account_id", "board_id" ]),
        write_tool("column_update", "Update column", "Use this when the user wants to rename an active Fizzy workflow column or change its color. Use column_list first if you know the column name but not the id. System columns such as Maybe?, Not Now, and Done do not have editable colors.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id"),
          column_id: string_schema("Column id"),
          name: string_schema("Column name"),
          color: column_color_schema
        }, required: [ "account_id", "board_id", "column_id" ], idempotent: true),
        read_tool("card_list", "List cards", "Use this when the user wants accessible cards in an account, board, or active workflow column.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id"),
          column_id: string_schema("Column id"),
          limit: integer_schema("Maximum results"),
          cursor: cursor_schema
        }, required: [ "account_id" ]),
        read_tool("card_show", "Show card", "Use this when the user wants details for one Fizzy card.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number")
        }, required: [ "card_id" ]),
        write_tool("card_create", "Create card", "Use this when the user wants a new published card on a Fizzy board.", {
          account_id: string_schema("Account id or account slug"),
          board_id: string_schema("Board id"),
          column_id: string_schema("Column id"),
          title: string_schema("Card title"),
          description: rich_text_schema("Card description"),
          tag_titles: array_schema("Tag titles to apply, with or without leading #. Use #agent-instructions, #move-to-done, #close-on-complete, or #move-to-<column> for agent workflow cards."),
          steps: array_schema("Checklist step contents to create on the card. Existing matching steps are not duplicated."),
          golden: boolean_schema("Whether to mark the card with Fizzy's native golden marker.")
        }, required: [ "account_id", "board_id", "title" ]),
        write_tool("card_update", "Update card", "Use this when the user wants to edit a Fizzy card's title, description, active workflow column, tags, checklist steps, or golden marker.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          title: string_schema("Card title"),
          description: rich_text_schema("Card description"),
          column_id: string_schema("Column id"),
          tag_titles: array_schema("Tag titles to apply, with or without leading #. Use #agent-instructions, #move-to-done, #close-on-complete, or #move-to-<column> for agent workflow cards."),
          steps: array_schema("Checklist step contents to create on the card. Existing matching steps are not duplicated."),
          golden: boolean_schema("Whether to mark the card with Fizzy's native golden marker.")
        }, required: [ "card_id" ], destructive: true),
        write_tool("card_assign", "Assign card", "Use this when the user wants to idempotently assign or unassign a person on a Fizzy card. Omit user_id to assign or unassign the authenticated user.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          user_id: string_schema("Active board user id to assign or unassign; defaults to the authenticated user"),
          assigned: boolean_schema("Set true (default) to ensure assigned, or false to ensure unassigned")
        }, required: [ "card_id" ], idempotent: true),
        write_tool("move_card", "Move card", "Use this when the user wants to move a Fizzy card. Use target \"done\", \"not_now\", or \"maybe\" for Fizzy system columns; use column_id or an active workflow column name for ordinary board columns.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          target: string_schema("Move target: done, not_now, maybe, backlog, next, or exact active workflow column name"),
          destination: string_schema("Alias for target, accepted for compatibility"),
          column_id: string_schema("Column id. When present, this takes precedence over target.")
        }, required: [ "card_id" ], idempotent: true),
        write_tool("step_create", "Create checklist step", "Use this when the user wants to add a checklist step to a Fizzy card.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          content: string_schema("Checklist step text"),
          completed: boolean_schema("Whether the step starts completed (default false)")
        }, required: [ "card_id", "content" ]),
        write_tool("step_update", "Update checklist step", "Use this when the user wants to edit a checklist step's text or mark it completed/incomplete on a Fizzy card.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          step_id: string_schema("Step id"),
          content: string_schema("Updated checklist step text"),
          completed: boolean_schema("Whether the step is completed")
        }, required: [ "card_id", "step_id" ], idempotent: true),
        read_tool("comment_list", "List comments", "Use this when the user wants comments on a Fizzy card.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          limit: integer_schema("Maximum results"),
          cursor: cursor_schema
        }, required: [ "card_id" ]),
        write_tool("comment_create", "Create comment", "Use this when the user wants to add a comment to a Fizzy card.", {
          account_id: string_schema("Account id or account slug"),
          card_id: string_schema("Card id or card number"),
          body: rich_text_schema("Comment body")
        }, required: [ "card_id", "body" ])
        ]
      end

      def with_ui_meta(definition)
        if ui_meta = Mcp::Apps.tool_meta_for(definition[:name])
          definition.merge(_meta: definition[:_meta].merge(ui_meta))
        else
          definition
        end
      end

      def read_only_mode?
        ActiveModel::Type::Boolean.new.cast(ENV["FIZZY_MCP_READ_ONLY"]) == true
      end

      def write_tool_definition?(definition)
        !definition.dig(:annotations, :readOnlyHint)
      end

      def disabled_tool_names
        ENV.fetch("FIZZY_MCP_DISABLED_TOOLS", "").split(",").map(&:strip).reject(&:blank?)
      end

      def tool_disabled?(name)
        name.in?(disabled_tool_names) || "_#{name}".in?(disabled_tool_names)
      end

      def read_tool(name, title, description, properties, required: [])
        tool(name, title, description, properties, required: required, scopes: [ "read" ], read_only: true, idempotent: true)
      end

      def write_tool(name, title, description, properties, required: [], destructive: false, idempotent: false)
        tool(name, title, description, properties, required: required, scopes: [ "read", "write" ], read_only: false, destructive: destructive, idempotent: idempotent)
      end

      def tool(name, title, description, properties, required:, scopes:, read_only:, destructive: false, idempotent: false)
        security_schemes = [ { type: "oauth2", scopes: scopes } ]
        input_schema = {
          type: "object",
          properties: properties,
          required: required
        }

        {
          name: name,
          title: title,
          description: description,
          inputSchema: input_schema,
          outputSchema: output_schema_for(name),
          annotations: { readOnlyHint: read_only, destructiveHint: destructive, idempotentHint: idempotent, openWorldHint: false },
          securitySchemes: security_schemes,
          _meta: { securitySchemes: security_schemes }
        }
      end

      def string_schema(description)
        { type: "string", description: description }
      end

      def cursor_schema
        string_schema("Opaque pagination cursor returned by a previous page")
      end

      def rich_text_schema(description)
        string_schema("#{description} as sanitized Action Text HTML. Plain text is accepted, but send HTML for lists, links, bold, italics, or paragraphs.")
      end

      def array_schema(description)
        { type: "array", description: description, items: { type: "string" } }
      end

      def column_color_schema
        {
          type: "string",
          description: "Column color. Send one of these color names or CSS values: #{COLUMN_COLOR_OPTIONS}."
        }
      end

      def boolean_schema(description)
        { type: "boolean", description: description }
      end

      def integer_schema(description, maximum: 50)
        { type: "integer", description: description, minimum: 1, maximum: maximum }
      end

      def output_schema_for(name)
        case name
        when "search"
          object_schema(results: array_of_schema(search_result_schema))
        when "fetch"
          object_schema({
            id: string_schema("Card id"),
            title: string_schema("Card title"),
            text: string_schema("Plain-text card description"),
            html: string_schema("HTML card description"),
            url: string_schema("Canonical card URL"),
            metadata: card_metadata_schema
          })
        when "identity_show"
          object_schema({
            id: string_schema("Identity id"),
            email_address: string_schema("Identity email address")
          })
        when "account_list"
          object_schema(accounts: array_of_schema(account_schema))
        when "board_list"
          paginated_output_schema(:boards, board_schema)
        when "board_show"
          object_schema({
            board: board_schema,
            columns: array_of_schema(column_schema),
            system_columns: system_columns_schema
          })
        when "board_view"
          object_schema({
            account: object_schema({
              id: string_schema("Account id"),
              external_account_id: string_schema("External account id"),
              name: string_schema("Account name")
            }),
            board: board_schema,
            columns: array_of_schema(column_schema),
            system_columns: system_columns_schema,
            lanes: array_of_schema(board_lane_schema),
            total_cards: { type: "integer", description: "Total published cards on this board" },
            truncated: boolean_schema("Whether the board has more cards than the bounded limit"),
            can_write: boolean_schema("Advisory flag indicating whether the current token has write permission")
          })
        when "user_list"
          paginated_output_schema(:users, user_schema)
        when "column_list"
          object_schema({
            columns: array_of_schema(column_schema),
            system_columns: system_columns_schema
          })
        when "column_update"
          object_schema(column: column_schema)
        when "card_list"
          paginated_output_schema(:cards, card_schema)
        when "card_show"
          object_schema({
            card: card_schema,
            text: string_schema("Plain-text card description"),
            metadata: card_metadata_schema
          })
        when "card_create", "card_update", "move_card"
          object_schema({
            card: card_schema,
            metadata: card_metadata_schema
          })
        when "card_assign"
          object_schema({
            card: card_schema,
            assignees: array_of_schema(assignee_schema),
            assigned: boolean_schema("Whether the target user is assigned to the card after the call")
          })
        when "step_create", "step_update"
          object_schema({
            step: step_schema,
            card: card_schema
          })
        when "comment_list"
          paginated_output_schema(:comments, comment_schema)
        when "comment_create"
          object_schema(comment: comment_schema)
        else
          raise ArgumentError, "Missing output schema for #{name}"
        end
      end

      def object_schema(properties = nil, required: nil, **keyword_properties)
        properties ||= keyword_properties

        {
          type: "object",
          properties: properties,
          required: required || properties.keys.map(&:to_s)
        }
      end

      def array_of_schema(item_schema)
        { type: "array", items: item_schema }
      end

      def nullable_schema(schema)
        schema.merge(type: [ schema.fetch(:type), "null" ])
      end

      def paginated_output_schema(collection_key, item_schema)
        object_schema({
          collection_key => array_of_schema(item_schema),
          next_cursor: nullable_schema(string_schema("Opaque cursor for the next page, or null when no more results exist")),
          has_more: boolean_schema("Whether more results are available")
        })
      end

      def board_lane_schema
        object_schema({
          key: string_schema("Lane key (maybe, not_now, done, or column id)"),
          name: string_schema("Display name of the column or system lane"),
          kind: string_schema("Lane kind: system or workflow"),
          column_id: nullable_schema(string_schema("Active workflow column id, or null for system lanes")),
          color: nullable_schema(string_schema("Workflow column CSS color variable, or null for system lanes")),
          cards: array_of_schema(board_view_card_schema)
        })
      end

      def board_view_card_schema
        object_schema({
          id: string_schema("Card id"),
          number: { type: "integer", description: "Card number" },
          title: string_schema("Card title"),
          status: string_schema("User-visible card column or status"),
          description: string_schema("Bounded plain-text card description"),
          url: string_schema("Card URL"),
          column: nullable_schema(column_schema),
          tags: array_of_schema(string_schema("Tag title with leading #")),
          golden: boolean_schema("Whether the card is marked golden"),
          assignees: array_of_schema(assignee_schema),
          steps: array_of_schema(step_schema),
          last_active_at: timestamp_schema("Card last activity timestamp")
        })
      end

      def user_schema
        object_schema({
          id: string_schema("User id"),
          name: string_schema("User name"),
          role: string_schema("User role")
        })
      end

      def assignee_schema
        object_schema({
          id: string_schema("User id"),
          name: string_schema("User name")
        })
      end

      def system_columns_schema
        array_of_schema(string_schema("Fizzy system column name shown automatically by the board UI"))
      end

      def account_schema
        object_schema({
          id: string_schema("Account id"),
          external_account_id: string_schema("External account id"),
          name: string_schema("Account name"),
          slug: string_schema("Account URL slug"),
          user: object_schema({
            id: string_schema("User id"),
            name: string_schema("User name"),
            role: string_schema("User role")
          })
        })
      end

      def board_schema
        object_schema({
          id: string_schema("Board id"),
          name: string_schema("Board name"),
          all_access: boolean_schema("Whether all account users can access the board"),
          url: string_schema("Board URL"),
          created_at: timestamp_schema("Board creation timestamp"),
          auto_postpone_period_in_days: { type: "integer", description: "Auto-postpone period in days" }
        })
      end

      def column_schema
        object_schema({
          id: string_schema("Column id"),
          name: string_schema("Column name"),
          color: string_schema("Column color"),
          created_at: timestamp_schema("Column creation timestamp")
        })
      end

      def card_schema
        object_schema({
          id: string_schema("Card id"),
          number: { type: "integer", description: "Card number" },
          title: string_schema("Card title"),
          status: string_schema("User-visible card column or status"),
          description: string_schema("Plain-text card description"),
          description_html: string_schema("HTML card description"),
          url: string_schema("Card URL"),
          board: board_schema,
          column: nullable_schema(column_schema),
          tags: array_of_schema(string_schema("Tag title with leading #")),
          golden: boolean_schema("Whether the card is marked golden"),
          assignees: array_of_schema(assignee_schema),
          steps: array_of_schema(step_schema),
          created_at: timestamp_schema("Card creation timestamp"),
          last_active_at: timestamp_schema("Card last activity timestamp")
        })
      end

      def step_schema
        object_schema({
          id: string_schema("Step id"),
          content: string_schema("Step content"),
          completed: boolean_schema("Whether the step is completed")
        })
      end

      def card_metadata_schema
        object_schema({
          account_id: string_schema("Account id"),
          external_account_id: string_schema("External account id"),
          account_name: string_schema("Account name"),
          board_id: string_schema("Board id"),
          board_name: string_schema("Board name"),
          card_number: { type: "integer", description: "Card number" },
          status: string_schema("User-visible card column or status"),
          tags: array_of_schema(string_schema("Tag title with leading #")),
          golden: boolean_schema("Whether the card is marked golden")
        })
      end

      def search_result_schema
        object_schema({
          id: string_schema("Card id"),
          title: string_schema("Card title"),
          url: string_schema("Card URL"),
          metadata: card_metadata_schema
        })
      end

      def comment_schema
        object_schema({
          id: string_schema("Comment id"),
          body: string_schema("Plain-text comment body"),
          body_html: string_schema("HTML comment body"),
          creator: object_schema({
            id: string_schema("Comment creator id"),
            name: string_schema("Comment creator name")
          }),
          card_id: string_schema("Card id"),
          url: string_schema("Comment URL"),
          created_at: timestamp_schema("Comment creation timestamp"),
          updated_at: timestamp_schema("Comment update timestamp")
        })
      end

      def timestamp_schema(description)
        { type: "string", description: description, format: "date-time" }
      end
  end

  def initialize(access_token:, url_context:)
    @access_token = access_token
    @identity = access_token.identity
    @url_context = url_context
  end

  def call(name, arguments)
    raise Error.new("Unknown tool", code: -32602) unless tool_name?(name)
    raise Forbidden if write_tool?(name) && !@access_token.write?
    raise Error.new("Invalid arguments", code: -32602) unless arguments.is_a?(Hash)

    payload = public_send(name, arguments)
    if name == "board_view"
      result(payload, text: format_board_view_text(payload))
    else
      result(payload)
    end
  end

  def search(arguments)
    query = required_argument(arguments, "query")
    limit = limit_for(arguments)

    cards = if account_identifier(arguments).present?
      with_account(account_identifier(arguments)) { |account, user| search_cards(user, query, limit) }
    else
      each_account.flat_map { |account, user| with_current(account, user) { search_cards(user, query, limit) } }.first(limit)
    end

    {
      results: cards.map { |account, card| search_result_hash(account, card) }
    }
  end

  def fetch(arguments)
    account, _user, card = find_card(arguments.merge("card_id" => required_argument(arguments, "id")))

    {
      id: card.id,
      title: card.title,
      text: card.description.to_plain_text,
      html: card.description.to_s,
      url: card_url(account, card),
      metadata: card_metadata(account, card)
    }
  end

  def identity_show(_arguments)
    {
      id: @identity.id,
      email_address: @identity.email_address
    }
  end

  def account_list(_arguments)
    {
      accounts: each_account.map { |account, user| account_hash(account, user) }
    }
  end

  def board_list(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      paginate(user.boards.ordered_by_recently_accessed.includes(:creator), arguments, :boards) do |board|
        board_hash(board)
      end
    end
  end

  def board_show(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_argument(arguments, "board_id"))

      {
        board: board_hash(board),
        columns: board.columns.sorted.map { |column| column_hash(column) },
        system_columns: Board.system_column_names
      }
    end
  end

  def board_view(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      board = user.boards.find(required_argument(arguments, "board_id"))
      columns = board.columns.sorted.to_a
      limit = limit_for(arguments, default: 50, maximum: 100)
      total_cards = board.cards.published.count
      cards = board.cards.published.preloaded.latest.limit(limit).to_a

      {
        account: {
          id: account.id,
          external_account_id: account.external_account_id.to_s,
          name: account.name
        },
        board: board_hash(board),
        columns: columns.map { |column| column_hash(column) },
        system_columns: Board.system_column_names,
        lanes: board_lanes(account, columns, cards),
        total_cards: total_cards,
        truncated: total_cards > cards.size,
        can_write: @access_token.write?
      }
    end
  end

  def user_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      scope = if (board_id = optional_string_argument(arguments, "board_id")).present?
        user.boards.find(board_id).users.active
      else
        account.users.active
      end

      paginate(scope.alphabetically.order(:id), arguments, :users) do |member|
        user_hash(member)
      end
    end
  end

  def column_list(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_argument(arguments, "board_id"))

      {
        columns: board.columns.sorted.map { |column| column_hash(column) },
        system_columns: Board.system_column_names
      }
    end
  end

  def column_update(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_argument(arguments, "board_id"))
      column = board.columns.find(required_argument(arguments, "column_id"))
      attributes = column_update_attributes(arguments)

      column.update!(attributes)

      {
        column: column_hash(column.reload)
      }
    end
  end

  def card_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      cards = user.accessible_cards.published.preloaded.latest
      if (board_id = optional_string_argument(arguments, "board_id")).present?
        cards = cards.where(board_id: board_id)
      end
      if (column_id = optional_string_argument(arguments, "column_id")).present?
        cards = cards.where(column_id: column_id)
      end

      paginate(cards, arguments, :cards) { |card| card_hash(account, card) }
    end
  end

  def card_show(arguments)
    account, _user, card = find_card(arguments)

    {
      card: card_hash(account, card),
      text: card.description.to_plain_text,
      metadata: card_metadata(account, card)
    }
  end

  def card_create(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      board = user.boards.find(required_argument(arguments, "board_id"))
      attributes = {
        title: required_argument(arguments, "title"),
        description: optional_string_argument(arguments, "description", allow_blank: true),
        creator: user,
        status: "published"
      }

      if (column_id = optional_string_argument(arguments, "column_id")).present?
        attributes[:column] = board.columns.find(column_id)
      end
      card = nil

      Card.transaction do
        card = board.cards.create!(attributes)
        apply_card_workflow(card, arguments)
      end

      {
        card: card_hash(account, card.reload),
        metadata: card_metadata(account, card)
      }
    end
  end

  def card_update(arguments)
    with_found_card(arguments) do |account, _user, card|
      attributes = card_update_attributes(arguments)

      Card.transaction do
        card.update!(attributes) if attributes.present?
        if arguments.key?("column_id")
          move_card_to_column_argument(card, optional_string_argument(arguments, "column_id", allow_nil: true, allow_blank: true))
        end
        apply_card_workflow(card, arguments)
      end

      {
        card: card_hash(account, card.reload),
        metadata: card_metadata(account, card)
      }
    end
  end

  def card_assign(arguments)
    with_found_card(arguments) do |account, user, card|
      target_user_id = optional_string_argument(arguments, "user_id")
      target_user = if target_user_id.present?
        card.board.users.active.find_by(id: target_user_id) || raise(Error.new("User not found on board", code: -32004))
      else
        user
      end
      should_assign = arguments.key?("assigned") ? optional_boolean_argument(arguments, "assigned") : true

      if should_assign && !card.assigned_to?(target_user)
        card.toggle_assignment(target_user)
      elsif !should_assign && card.assigned_to?(target_user)
        card.toggle_assignment(target_user)
      end

      reloaded = card.board.cards.preloaded.find(card.id)

      {
        card: card_hash(account, reloaded),
        assignees: assignee_hashes(reloaded),
        assigned: reloaded.assigned_to?(target_user)
      }
    end
  end

  def move_card(arguments)
    with_found_card(arguments) do |account, user, card|
      column_id = optional_string_argument(arguments, "column_id", allow_nil: true, allow_blank: true)
      target = move_target(arguments)

      if column_id.blank? && (system_column_name = Board.system_column_name_for(target))
        move_card_to_system_column(card, system_column_name, user)
      else
        column = move_target_column(card, column_id, target)
        card.triage_into(column)
      end

      {
        card: card_hash(account, card.reload),
        metadata: card_metadata(account, card)
      }
    end
  end

  def step_create(arguments)
    with_found_card(arguments) do |account, _user, card|
      content = required_argument(arguments, "content").strip
      raise Error.new("content is required", code: -32602) if content.blank?

      completed = arguments.key?("completed") ? optional_boolean_argument(arguments, "completed") : false
      step = card.steps.create!(content: content, completed: completed)
      reloaded = card.board.cards.preloaded.find(card.id)

      {
        step: step_hash(step),
        card: card_hash(account, reloaded)
      }
    end
  end

  def step_update(arguments)
    with_found_card(arguments) do |account, _user, card|
      step = card.steps.find(required_argument(arguments, "step_id"))
      attributes = step_update_attributes(arguments)

      step.update!(attributes)
      reloaded = card.board.cards.preloaded.find(card.id)

      {
        step: step_hash(step.reload),
        card: card_hash(account, reloaded)
      }
    end
  end

  def comment_list(arguments)
    account, _user, card = find_card(arguments)

    paginate(card.comments.chronologically.preloaded, arguments, :comments) do |comment|
      comment_hash(account, comment)
    end
  end

  def comment_create(arguments)
    with_found_card(arguments) do |account, user, card|
      comment = card.comments.create!(creator: user, body: required_argument(arguments, "body"))

      {
        comment: comment_hash(account, comment.reload)
      }
    end
  end

  private
    def result(payload, text: nil)
      {
        content: [ { type: "text", text: text || JSON.pretty_generate(payload) } ],
        structuredContent: payload,
        isError: false
      }
    end

    def board_lanes(account, columns, cards)
      maybe_lane = {
        key: "maybe",
        name: Board.system_column_name_for("maybe"),
        kind: "system",
        column_id: nil,
        color: nil,
        cards: cards.select(&:awaiting_triage?).map { |card| board_view_card_hash(account, card) }
      }

      workflow_lanes = columns.map do |column|
        {
          key: column.id,
          name: column.name,
          kind: "workflow",
          column_id: column.id,
          color: column.color.to_s,
          cards: cards.select { |card| card.active? && card.column_id == column.id }.map { |card| board_view_card_hash(account, card) }
        }
      end

      not_now_lane = {
        key: "not_now",
        name: Board.system_column_name_for("not now"),
        kind: "system",
        column_id: nil,
        color: nil,
        cards: cards.select(&:postponed?).map { |card| board_view_card_hash(account, card) }
      }

      done_lane = {
        key: "done",
        name: Board.system_column_name_for("done"),
        kind: "system",
        column_id: nil,
        color: nil,
        cards: cards.select(&:closed?).map { |card| board_view_card_hash(account, card) }
      }

      [ maybe_lane ] + workflow_lanes + [ not_now_lane, done_lane ]
    end

    def board_view_card_hash(account, card)
      {
        id: card.id,
        number: card.number,
        title: card.title,
        status: card_status(card),
        description: card.description.to_plain_text.truncate(400),
        url: card_url(account, card),
        column: card.active_workflow_column && column_hash(card.active_workflow_column),
        tags: card.tags.alphabetically.map(&:hashtag),
        golden: card.golden?,
        assignees: assignee_hashes(card),
        steps: step_hashes(card),
        last_active_at: card.last_active_at.utc.iso8601
      }
    end

    def format_board_view_text(payload)
      loaded = payload[:lanes].sum { |lane| lane[:cards].size }
      lines = [
        "#{payload[:board][:name]} (#{payload[:account][:name]}) — #{loaded} of #{payload[:total_cards]} cards"
      ]
      lines << "Note: Showing the #{loaded} most recently active cards." if payload[:truncated]

      payload[:lanes].each do |lane|
        lines << ""
        lines << "## #{lane[:name]} (#{lane[:cards].size})"
        if lane[:cards].empty?
          lines << "- (empty)"
        else
          lane[:cards].each do |card|
            extras = []
            extras << "golden" if card[:golden]
            extras.concat(card[:assignees].map { |assignee| "@#{assignee[:name]}" })
            extras.concat(card[:tags])
            suffix = extras.any? ? " [#{extras.join(', ')}]" : ""
            lines << "- ##{card[:number]} #{card[:title]}#{suffix}"
          end
        end
      end

      lines.join("\n")
    end

    def tool_name?(name)
      self.class.tool_definitions.any? { |tool| tool[:name] == name }
    end

    def write_tool?(name)
      self.class.write_tool_name?(name)
    end

    def search_cards(user, query, limit)
      search_records = user.search(query).limit(limit).results
      cards = search_records.map(&:card).uniq
      cards = fallback_search_cards(user, query, limit) if cards.empty?
      cards.map { |card| [ user.account, card ] }
    end

    def fallback_search_cards(user, query, limit)
      user.accessible_cards.published.preloaded.latest.select do |card|
        card.title.to_s.match?(/#{Regexp.escape(query)}/i) ||
          card.description.to_plain_text.match?(/#{Regexp.escape(query)}/i)
      end.first(limit)
    end

    def find_card(arguments)
      with_found_card(arguments) { |account, user, card| [ account, user, card ] }
    end

    def with_found_card(arguments)
      identifier = required_argument(arguments, "card_id")

      if account_identifier(arguments).present?
        with_account(account_identifier(arguments)) do |account, user|
          yield account, user, find_card_for_user(user, identifier)
        end
      else
        raise Error.new("account_id is required when card_id is a card number", code: -32602) if card_number_identifier?(identifier)

        each_account.each do |account, user|
          result = with_current(account, user) do
            if card = find_card_for_user(user, identifier, raise_on_missing: false)
              yield account, user, card
            end
          end

          return result if result
        end

        raise Error.new("Card not found", code: -32004)
      end
    end

    def find_card_for_user(user, identifier, raise_on_missing: true)
      relation = user.accessible_cards.published.preloaded
      card = if card_number_identifier?(identifier)
        relation.find_by(number: identifier.to_i)
      else
        relation.find_by(id: identifier)
      end
      raise Error.new("Card not found", code: -32004) if raise_on_missing && card.blank?
      card
    end

    def card_number_identifier?(identifier)
      identifier.to_s.match?(/\A\d+\z/)
    end

    def with_account(identifier)
      account = find_account(identifier)
      user = @identity.users.active.find_by(account: account)

      if account && user
        with_current(account, user) { yield account, user }
      else
        raise Error.new("Account not found", code: -32004)
      end
    end

    def with_current(account, user, &)
      Current.with(account: account, identity: @identity, user: user, &)
    end

    def find_account(identifier)
      raw_identifier = identifier.to_s.delete_prefix("/")
      scope = accessible_accounts
      if raw_identifier.match?(/\A\d+\z/)
        scope.find_by(external_account_id: raw_identifier.to_i) || scope.find_by(id: raw_identifier)
      else
        scope.find_by(id: raw_identifier)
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

    def required_account_identifier(arguments)
      account_identifier(arguments).presence || raise(Error.new("account_id is required", code: -32602))
    end

    def account_identifier(arguments)
      optional_string_argument(arguments, "account_id") || optional_string_argument(arguments, "account_slug")
    end

    def required_argument(arguments, key)
      value = arguments[key]
      raise Error.new("#{key} must be a string", code: -32602) unless value.is_a?(String)

      value.presence || raise(Error.new("#{key} is required", code: -32602))
    end

    def optional_string_argument(arguments, key, allow_nil: false, allow_blank: false)
      return unless arguments.key?(key)

      value = arguments[key]
      if value.nil?
        return nil if allow_nil || !allow_blank
        return nil
      end
      raise Error.new("#{key} must be a string", code: -32602) unless value.is_a?(String)
      raise Error.new("#{key} must not be blank", code: -32602) if !allow_blank && value.blank?

      value
    end

    def optional_boolean_argument(arguments, key)
      value = arguments[key]
      if value == true || value == false
        value
      else
        raise Error.new("#{key} must be a boolean", code: -32602)
      end
    end

    def optional_string_array_argument(arguments, key)
      value = arguments[key]
      unless value.is_a?(Array) && value.all? { |item| item.is_a?(String) }
        raise Error.new("#{key} must be an array of strings", code: -32602)
      end

      value
    end

    def limit_for(arguments, default: 25, maximum: 50)
      return default unless arguments.key?("limit") && !arguments["limit"].nil?

      value = arguments["limit"]
      unless value.is_a?(Integer)
        raise Error.new("limit must be an integer", code: -32602)
      end

      value.clamp(1, maximum)
    end

    def paginate(relation, arguments, collection_key, default: 25, maximum: 50)
      limit = limit_for(arguments, default: default, maximum: maximum)
      offset = cursor_offset(arguments)
      records = relation.offset(offset).limit(limit + 1).to_a
      has_more = records.size > limit
      page_records = has_more ? records.first(limit) : records

      {
        collection_key => page_records.map { |record| yield record },
        next_cursor: (encode_cursor(offset + limit) if has_more),
        has_more: has_more
      }
    end

    def cursor_offset(arguments)
      cursor = optional_string_argument(arguments, "cursor", allow_nil: true)
      return 0 if cursor.blank?

      decoded = JSON.parse(Base64.urlsafe_decode64(cursor))
      offset = decoded["offset"] if decoded.is_a?(Hash)
      if offset.is_a?(Integer) && offset >= 0
        offset
      else
        raise Error.new("Invalid cursor", code: -32602)
      end
    rescue ArgumentError, JSON::ParserError
      raise Error.new("Invalid cursor", code: -32602)
    end

    def encode_cursor(offset)
      Base64.urlsafe_encode64({ offset: offset }.to_json, padding: false)
    end

    def step_update_attributes(arguments)
      {}.tap do |attributes|
        if arguments.key?("content")
          content = required_argument(arguments, "content").strip
          raise Error.new("content must not be blank", code: -32602) if content.blank?
          attributes["content"] = content
        end
        if arguments.key?("completed")
          attributes["completed"] = optional_boolean_argument(arguments, "completed")
        end

        raise Error.new("content or completed is required", code: -32602) if attributes.empty?
      end
    end

    def card_update_attributes(arguments)
      {}.tap do |attributes|
        if arguments.key?("title")
          attributes["title"] = required_argument(arguments, "title")
        end
        if arguments.key?("description")
          attributes["description"] = optional_string_argument(arguments, "description", allow_nil: true, allow_blank: true)
        end
      end
    end

    def apply_card_workflow(card, arguments)
      apply_golden(card, optional_boolean_argument(arguments, "golden")) if arguments.key?("golden")
      apply_tags(card, optional_string_array_argument(arguments, "tag_titles")) if arguments.key?("tag_titles")
      apply_steps(card, optional_string_array_argument(arguments, "steps")) if arguments.key?("steps")
    end

    def column_update_attributes(arguments)
      {}.tap do |attributes|
        if arguments.key?("name")
          attributes["name"] = required_argument(arguments, "name")
        end
        if arguments.key?("color")
          attributes["color"] = column_color_value(required_argument(arguments, "color"))
        end

        raise Error.new("name or color is required", code: -32602) if attributes.empty?
      end
    end

    def column_color_value(value)
      color = Color::COLORS.find do |candidate|
        candidate.value == value.to_s.strip || candidate.name.casecmp?(value.to_s.strip)
      end

      color&.value || raise(Error.new("color must be one of: #{COLUMN_COLOR_OPTIONS}", code: -32602))
    end

    def move_card_to_column_argument(card, column_id)
      if column_id.present?
        card.triage_into(card.board.columns.find(column_id))
      else
        card.send_back_to_triage
      end
    end

    def move_card_to_system_column(card, system_column_name, user)
      case system_column_name
      when "Done"
        card.close(user: user)
      when "Not Now"
        card.postpone(user: user)
      when "Maybe?"
        card.send_back_to_triage
      end
    end

    def move_target_column(card, column_id, target)
      return card.board.columns.find(column_id) if column_id.present?

      case normalized_move_target(target)
      when "backlog"
        card.board.columns.sorted.first || raise(Error.new("Column not found", code: -32004))
      when "next"
        card.column&.right_column || raise(Error.new("Next column not found", code: -32004))
      when ""
        raise Error.new("target or column_id is required", code: -32602)
      else
        card.board.columns.detect { |column| normalized_move_target(column.name) == normalized_move_target(target) } ||
          raise(Error.new("Column not found", code: -32004))
      end
    end

    def move_target(arguments)
      target = optional_string_argument(arguments, "target", allow_nil: true, allow_blank: true)
      destination = optional_string_argument(arguments, "destination", allow_nil: true, allow_blank: true)
      (target.presence || destination).to_s.strip
    end

    def normalized_move_target(target)
      target.to_s.strip.downcase
    end

    def apply_golden(card, value)
      ActiveModel::Type::Boolean.new.cast(value) ? card.gild : card.ungild
    end

    def apply_tags(card, titles)
      array_argument(titles).filter_map { |title| normalized_tag_title(title) }.each do |title|
        tag = card.account.tags.find_or_create_by!(title: title)
        card.taggings.find_or_create_by!(tag: tag)
      end
    end

    def apply_steps(card, contents)
      existing_contents = card.steps.pluck(:content)

      array_argument(contents).map { |content| content.to_s.strip }.reject(&:blank?).each do |content|
        next if existing_contents.include?(content)

        card.steps.create!(content: content)
        existing_contents << content
      end
    end

    def array_argument(value)
      value.is_a?(Array) ? value : Array(value)
    end

    def normalized_tag_title(title)
      title.to_s.strip.gsub(/\A#+/, "").presence
    end

    def search_result_hash(account, card)
      {
        id: card.id,
        title: card.title,
        url: card_url(account, card),
        metadata: card_metadata(account, card)
      }
    end

    def account_hash(account, user)
      {
        id: account.id,
        external_account_id: account.external_account_id.to_s,
        name: account.name,
        slug: account.slug,
        user: {
          id: user.id,
          name: user.name,
          role: user.role
        }
      }
    end

    def board_hash(board)
      {
        id: board.id,
        name: board.name,
        all_access: board.all_access?,
        url: @url_context.board_url(board, script_name: board.account.slug),
        created_at: board.created_at.utc.iso8601,
        auto_postpone_period_in_days: board.auto_postpone_period_in_days
      }
    end

    def column_hash(column)
      {
        id: column.id,
        name: column.name,
        color: column.color.to_s,
        created_at: column.created_at.utc.iso8601
      }
    end

    def card_hash(account, card)
      {
        id: card.id,
        number: card.number,
        title: card.title,
        status: card_status(card),
        description: card.description.to_plain_text,
        description_html: card.description.to_s,
        url: card_url(account, card),
        board: board_hash(card.board),
        column: card.active_workflow_column && column_hash(card.active_workflow_column),
        tags: card.tags.alphabetically.map(&:hashtag),
        golden: card.golden?,
        assignees: assignee_hashes(card),
        steps: step_hashes(card),
        created_at: card.created_at.utc.iso8601,
        last_active_at: card.last_active_at.utc.iso8601
      }
    end

    def user_hash(user)
      {
        id: user.id,
        name: user.name,
        role: user.role
      }
    end

    def assignee_hashes(card)
      card.assignees.select(&:active?).sort_by { |assignee| assignee.name.to_s.downcase }.map do |assignee|
        {
          id: assignee.id,
          name: assignee.name
        }
      end
    end

    def card_metadata(account, card)
      {
        account_id: account.id,
        external_account_id: account.external_account_id.to_s,
        account_name: account.name,
        board_id: card.board_id,
        board_name: card.board.name,
        card_number: card.number,
        status: card_status(card),
        tags: card.tags.alphabetically.map(&:hashtag),
        golden: card.golden?
      }
    end

    def card_status(card)
      card.board_column_name
    end

    def comment_hash(account, comment)
      {
        id: comment.id,
        body: comment.body.to_plain_text,
        body_html: comment.body.to_s,
        creator: {
          id: comment.creator.id,
          name: comment.creator.name
        },
        card_id: comment.card_id,
        url: @url_context.card_comment_url(comment.card, comment, script_name: account.slug),
        created_at: comment.created_at.utc.iso8601,
        updated_at: comment.updated_at.utc.iso8601
      }
    end

    def card_url(account, card)
      @url_context.card_url(card, script_name: account.slug)
    end

    def step_hashes(card)
      card.steps.order(:created_at, :id).map { |step| step_hash(step) }
    end

    def step_hash(step)
      {
        id: step.id,
        content: step.content,
        completed: step.completed?
      }
    end
end
