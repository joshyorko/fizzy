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

  class Conflict < Error
    attr_reader :data

    def initialize(message, data:)
      @data = data
      super(message, code: -32009)
    end
  end

  include Attachments
  include AppTools
  include CardDetails
  include Workflows
  include Reviews
  include Parity
  include CardProjection
  extend WorkflowCatalog

  WRITE_TOOLS = %w[
    column_update card_create card_update move_card comment_create card_assign step_update step_create
    attachment_create board_create column_create card_move_to_board comment_update card_watch card_pin
    notification_mark_read notification_mark_unread notification_mark_all_read reaction_create reaction_delete
    tag_create tag_update tag_delete board_access_update board_update board_publish board_unpublish
    user_preferences_update step_delete comment_delete column_delete card_delete
    board_delete column_reorder card_publish card_reopen card_read_state card_tag_remove card_image_assign card_image_remove
    board_involvement user_profile_update user_avatar_remove
    review_configure review_reconcile review_record
    fizzy_preferences_update
  ].freeze
  COLUMN_COLOR_OPTIONS = Color::COLORS.map { |color| "#{color.name} (#{color.value})" }.join(", ")
  CARD_INDEX_VALUES = %w[ all maybe closed not_now stalled postponing_soon golden ].freeze
  CARD_SORT_VALUES = %w[ latest newest oldest ].freeze

  class << self
    def confirmation_required?(name, arguments)
      case name
      when "board_create"
        [ true, "true" ].include?(arguments["all_access"])
      when "board_update"
        arguments.key?("all_access") || arguments.key?("public_description") || arguments.key?("user_ids")
      else
        name.end_with?("_delete") || name.in?(%w[
          card_image_remove card_image_assign user_avatar_remove tag_update board_publish board_unpublish
          card_publish board_access_update card_move_to_board
        ])
      end
    end

    def tool_definitions(include_write: true, include_ui: false)
      allow_writes = include_write && !read_only_mode?
      all_tool_definitions(include_ui: include_ui).reject do |tool|
        tool_disabled?(tool[:name]) || (!allow_writes && write_tool_name?(tool[:name]))
      end
    end

    def tool_definition(name, include_ui: false)
      tool_definitions(include_write: true, include_ui: include_ui).find { |tool| tool[:name] == name }
    end

    def header_parameters_for(tool_name)
      definition = tool_definition(tool_name)
      return [] unless definition

      extract_header_parameters(definition.dig(:inputSchema, :properties), [])
    end

    def write_tool_name?(name)
      name.in?(WRITE_TOOLS)
    end

    private
      def extract_header_parameters(properties, path)
        return [] unless properties.is_a?(Hash)

        properties.flat_map do |key, schema|
          next [] unless schema.is_a?(Hash)

          current_path = path + [ key.to_s ]
          entries = []

          if (header_name = schema[:"x-mcp-header"] || schema["x-mcp-header"]).present?
            entries << { path: current_path, header: "Mcp-Param-#{header_name}", type: schema[:type] || schema["type"] }
          end

          if schema[:properties].is_a?(Hash)
            entries.concat(extract_header_parameters(schema[:properties], current_path))
          end

          entries
        end
      end

      def all_tool_definitions(include_ui: false)
        [
          read_tool("search", "Search cards", "Use this when the user wants to find Fizzy cards by text.", {
            query: string_schema("Search terms")
          }, required: [ "query" ], include_ui: include_ui),
          read_tool("fetch", "Fetch card", "Use this when the user wants the full details for one Fizzy card found by search.", {
            id: string_schema("Card id returned by search")
          }, required: [ "id" ], include_ui: include_ui),
          read_tool("identity_show", "Show identity", "Use this when the user asks which Fizzy identity is connected.", {}, include_ui: include_ui),
          read_tool("account_list", "List accounts", "Use this when the user needs to choose or confirm a Fizzy account.", {}, include_ui: include_ui),
          read_tool("board_list", "List boards", "Use this when the user wants to see accessible Fizzy boards in an account.", {
            account_id: string_schema("Account id or account slug"),
            limit: integer_schema("Maximum results"),
            page: page_schema
          }, required: [ "account_id" ], include_ui: include_ui),
          read_tool("board_show", "Show board", "Use this when the user wants details and active workflow columns for one Fizzy board.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Board id")
          }, required: [ "account_id", "board_id" ], include_ui: include_ui),
          read_tool("column_list", "List columns", "Use this when the user wants the active workflow columns on a Fizzy board. System columns such as Maybe?, Not Now, and Done are not user-created workflow columns.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Board id")
          }, required: [ "account_id", "board_id" ], include_ui: include_ui),
          write_tool("column_update", "Update column", "Use this when the user wants to rename an active Fizzy workflow column or change its color. Use column_list first if you know the column name but not the id. System columns such as Maybe?, Not Now, and Done do not have editable colors.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Board id"),
            column_id: string_schema("Column id"),
            name: string_schema("Column name"),
            color: column_color_schema
          }, required: [ "account_id", "board_id", "column_id" ], destructive: true, idempotent: true, include_ui: include_ui),
          read_tool("card_list", "List cards", "Use this when the user wants accessible cards in an account, board, or active workflow column.", {
            account_id: string_schema("Account id or account slug"),
            board_ids: array_schema("Board IDs"),
            card_ids: array_schema("Card UUIDs"),
            column_ids: array_schema("Workflow column IDs"),
            tag_ids: array_schema("Match every listed tag ID. An empty array matches no cards."),
            assignee_ids: array_schema("Assignee IDs"),
            creator_ids: array_schema("Creator IDs"),
            closer_ids: array_schema("Closer IDs"),
            terms: array_schema("Search terms"),
            assignment_status: string_schema("Use unassigned for cards without assignees"),
            board_id: string_schema("Board id"),
            column_id: string_schema("Column id"),
            indexed_by: string_schema("Card set filter: #{CARD_INDEX_VALUES.join(', ')}"),
            sorted_by: string_schema("Sort order: #{CARD_SORT_VALUES.join(', ')}"),
            tag: string_schema("Filter by tag title, with or without leading #"),
            assignee_id: string_schema("Filter by assigned user id"),
            creator_id: string_schema("Card creator id"),
            closer_id: string_schema("User who closed the card"),
            stale_before: timestamp_schema("Last active before this timestamp"),
            created_after: timestamp_schema("Created at or after this timestamp"),
            created_before: timestamp_schema("Created before this timestamp"),
            closed_after: timestamp_schema("Closed at or after this timestamp"),
            closed_before: timestamp_schema("Closed before this timestamp"),
            creation: string_schema("Created during: #{TimeWindowParser::VALUES.join(', ')}"),
            closure: string_schema("Closed during: #{TimeWindowParser::VALUES.join(', ')}"),
            query: string_schema("Optional text search filter within the matching cards"),
            limit: integer_schema("Maximum results"),
            page: page_schema,
            projection: string_schema("Set to compact for triage rows without descriptions or files. Omit for full cards."),
            known: { type: "array", maxItems: 50, description: "Compact page to refresh",
              items: object_schema(id: string_schema("Card id"), fingerprint: string_schema("Previous fingerprint")) }
          }, required: [ "account_id" ], include_ui: include_ui),
          read_tool("card_show", "Show card", "Use this when the user wants details for one Fizzy card.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number")
          }, required: [ "card_id" ], include_ui: include_ui),
          write_tool("card_create", "Create card", "Use this when the user wants a new published card on a Fizzy board.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Board id"),
            column_id: string_schema("Column id"),
            title: string_schema("Card title"),
            description: rich_text_schema("Card description"),
            tag_titles: array_schema("Tag titles to apply, with or without leading #. Use #agent-instructions, #move-to-done, #close-on-complete, or #move-to-<column> for agent workflow cards."),
            steps: array_schema("Checklist step contents to create on the card. Existing matching steps are not duplicated."),
            golden: boolean_schema("Whether to mark the card with Fizzy's native golden marker."),
            idempotency_key: string_schema("Optional key for safely retrying this create request")
          }, required: [ "account_id", "board_id", "title" ], include_ui: include_ui),
          write_tool("card_update", "Update card", "Use this when the user wants to edit a Fizzy card's title, description, active workflow column, tags, checklist steps, or golden marker.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            title: string_schema("Card title"),
            description: rich_text_schema("Card description"),
            column_id: string_schema("Column id"),
            tag_titles: array_schema("Tag titles to apply, with or without leading #. Use #agent-instructions, #move-to-done, #close-on-complete, or #move-to-<column> for agent workflow cards."),
            steps: array_schema("Checklist step contents to create on the card. Existing matching steps are not duplicated."),
            golden: boolean_schema("Whether to mark the card with Fizzy's native golden marker."),
            expected_revision: string_schema("Revision from the card read that this edit is based on")
          }, required: [ "card_id" ], destructive: true, idempotent: true, include_ui: include_ui),
          write_tool("move_card", "Move card", "Use this when the user wants to move a Fizzy card. Use target \"done\", \"not_now\", or \"maybe\" for Fizzy system columns; use column_id or an active workflow column name for ordinary board columns.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            target: string_schema("Move target: done, not_now, maybe, backlog, next, or exact active workflow column name"),
            destination: string_schema("Alias for target, accepted for compatibility"),
            column_id: string_schema("Column id. When present, this takes precedence over target."),
            expected_revision: string_schema("Revision from the card read that this move is based on")
          }, required: [ "card_id" ], destructive: true, idempotent: true, include_ui: include_ui),
          write_tool("card_assign", "Assign card", "Use this when the user wants to assign or unassign a board member on a Fizzy card. Omit assigned to toggle, or pass true/false to set assignment state explicitly.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            assignee_id: string_schema("User id of an active board member"),
            assigned: boolean_schema("Set true to assign, false to unassign. Omit to toggle."),
            expected_revision: string_schema("Revision read before changing assignment")
          }, required: [ "card_id", "assignee_id" ], destructive: true, include_ui: include_ui),
          write_tool("step_create", "Create checklist step", "Use this when the user wants to add a checklist step to a Fizzy card.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            content: string_schema("Checklist step text"),
            expected_revision: string_schema("Revision read before adding the step")
          }, required: [ "card_id", "content" ], include_ui: include_ui),
          write_tool("step_update", "Update checklist step", "Use this when the user wants to mark a checklist step completed or incomplete, or edit its text.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            step_id: string_schema("Checklist step id"),
            completed: boolean_schema("Whether the checklist step is completed"),
            content: string_schema("Updated checklist step text"),
            expected_revision: string_schema("Revision from the card read that this step edit is based on")
          }, required: [ "card_id", "step_id" ], destructive: true, idempotent: true, include_ui: include_ui),
          read_tool("user_list", "List users", "Use this when the user wants to list active users in an account or members with access to a board.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Optional board id to list only users with access to that board"),
            limit: integer_schema("Maximum results"),
            page: page_schema
          }, required: [ "account_id" ], include_ui: include_ui),
          read_tool("tag_list", "List tags", "Use this when the user wants to see tags used in an account or on a board.", {
            account_id: string_schema("Account id or account slug"),
            board_id: string_schema("Optional board id to list only tags used on that board"),
            limit: integer_schema("Maximum results"),
            page: page_schema
          }, required: [ "account_id" ], include_ui: include_ui),
          read_tool("comment_list", "List comments", "Use this when the user wants comments on a Fizzy card.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            limit: integer_schema("Maximum results"),
            page: page_schema
          }, required: [ "card_id" ], include_ui: include_ui),
          write_tool("comment_create", "Create comment", "Use this when the user wants to add a comment to a Fizzy card.", {
            account_id: string_schema("Account id or account slug"),
            card_id: string_schema("Card id or card number"),
            body: rich_text_schema("Comment body"),
            idempotency_key: string_schema("Optional key for safely retrying this comment request")
          }, required: [ "card_id", "body" ], include_ui: include_ui)
        ] + review_tool_definitions + workflow_definitions + (include_ui ? app_tool_definitions : [])
      end

      def review_tool_definitions
        return [] unless Mcp::ReviewSubscription.enabled?

        columns = review_columns_schema
        [
          read_tool("review_queue", "Review queue", "List review items for a board.", {
            account_id: string_schema("Account id or account slug"), board_id: string_schema("Board id"),
            page: page_schema, limit: integer_schema("Maximum results"), reviewed: boolean_schema("Include reviewed history")
          }, required: [ "account_id", "board_id" ]),
          write_tool("review_configure", "Configure review queue", "Set the four review columns for a board or disable its review queue.", {
            account_id: string_schema("Account id or account slug"), board_id: string_schema("Board id"),
            enabled: boolean_schema("Set false to disable review"), columns:
          }, required: [ "account_id", "board_id" ], destructive: true),
          write_tool("review_reconcile", "Reconcile review queue", "Recover review activity after a missed event delivery.", {
            account_id: string_schema("Account id or account slug"), board_id: string_schema("Board id"),
            after: string_schema("Optional authorized event id")
          }, required: [ "account_id", "board_id" ]),
          write_tool("review_record", "Record review", "Record an explicit review receipt for an item.", {
            account_id: string_schema("Account id or account slug"), board_id: string_schema("Board id"),
            item_id: string_schema("Review item id"), expected_revision: string_schema("Revision from the queue item"),
            action: string_schema("review, hand_back, or complete"), outcome: string_schema("Short plain-text outcome"),
            blocker: string_schema("Optional plain-text remaining blocker")
          }, required: %w[ account_id board_id item_id expected_revision action outcome ], destructive: true, idempotent: true)
        ]
      end

      def app_tool_definitions
        tools = [
          read_tool("fizzy_launch", "Fizzy", "Choose an account and board.", {}),
          read_tool("fizzy_mentions", "Find boards and cards", "Search accessible names and titles.", {
            query: string_schema("Exact card number or title text, which may be empty"),
            account_id: string_schema("Optional account id or account slug to scope matches"),
            board_id: string_schema("Optional accessible board id; requires account_id")
          }, required: [ "query" ]),
          read_tool("fizzy_preferences", "Fizzy settings", "Read your current settings and available choices.", {}),
          write_tool("fizzy_preferences_update", "Save Fizzy settings", "Change your own workspace defaults.", {
            set: object_schema(preference_fields, required: []).merge(minProperties: 1, additionalProperties: false)
          }, required: [ "set" ], destructive: true, idempotent: true)
        ]
        if Mcp::Apps.origin
          tools << read_tool("fizzy_open", "Open in Fizzy", "Open an authorized Fizzy link.", { url: string_schema("HTTPS URL") }, required: [ "url" ])
        end
        tools.each do |tool|
          entries = case tool[:name]
          when "fizzy_launch"
            [ { type: "global" }, { type: "thread" } ]
          when "fizzy_open"
            [ { type: "deepLink", patterns: %w[ boards cards ].map { |kind| "#{Mcp::Apps.origin}/*/#{kind}/*" } } ]
          else
            tool[:_meta][:ui] = { visibility: [ "app" ] }
            next
          end

          # ChatGPT rejects widget templates on app-only tools during discovery.
          tool[:_meta][:ui] = { resourceUri: Mcp::Apps::LAUNCH_URI, visibility: %w[ model app ] }
          tool[:_meta]["openai/outputTemplate"] = Mcp::Apps::LAUNCH_URI
          tool[:_meta]["openai/ui"] = { entrypoints: entries }
          tool[:icons] = [ { src: "#{Mcp::Apps.origin}/app-icon-192.png", mimeType: "image/png" } ] if Mcp::Apps.origin
        end
      end

      def preference_fields
        { account_id: string_schema("Default account"), board_id: string_schema("Default board"), compact: boolean_schema("Compact cards") }
      end

      def read_only_mode?
        ActiveModel::Type::Boolean.new.cast(ENV["FIZZY_MCP_READ_ONLY"]) == true
      end

      public :read_only_mode?

      def disabled_tool_names
        ENV.fetch("FIZZY_MCP_DISABLED_TOOLS", "").split(",").map(&:strip).reject(&:blank?)
      end

      def tool_disabled?(name)
        name.in?(disabled_tool_names) || "_#{name}".in?(disabled_tool_names)
      end

      def read_tool(name, title, description, properties, required: [], include_ui: false)
        tool(name, title, description, properties, required: required, scopes: [ "read" ], read_only: true, idempotent: true, include_ui: include_ui)
      end

      def write_tool(name, title, description, properties, required: [], destructive: false, idempotent: false, include_ui: false)
        tool(name, title, description, properties, required: required, scopes: [ "read", "write" ], read_only: false, destructive: destructive, idempotent: idempotent, include_ui: include_ui)
      end

      def tool(name, title, description, properties, required:, scopes:, read_only:, destructive: false, idempotent: false, include_ui: false)
        security_schemes = [ { type: "oauth2", scopes: scopes } ]
        input_schema = {
          type: "object",
          properties: properties,
          required: required
        }
        meta = { securitySchemes: security_schemes }
        meta["openai/fileParams"] = [ "file" ] if name == "attachment_create"
        if include_ui && (ui_meta = Mcp::Apps.tool_meta(name))
          meta[:ui] = ui_meta
          meta["openai/outputTemplate"] = ui_meta.fetch(:resourceUri)
        end

        {
          name: name,
          title: title,
          description: description,
          inputSchema: input_schema,
          outputSchema: output_schema_for(name),
          annotations: {
            readOnlyHint: read_only,
            destructiveHint: destructive,
            idempotentHint: idempotent,
            openWorldHint: name == "board_publish"
          },
          securitySchemes: security_schemes,
          _meta: meta
        }
      end

      def string_schema(description)
        { type: "string", description: description }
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

      def integer_schema(description)
        { type: "integer", description: description, minimum: 1, maximum: 50 }
      end

      def page_schema
        { type: "integer", description: "1-based page number for pagination", minimum: 1 }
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
          object_schema({
            boards: array_of_schema(board_schema),
            page: { type: "integer", description: "Current 1-based page number" },
            next_page: nullable_schema({ type: "integer", description: "Next page number when more results exist" })
          })
        when "board_show"
          object_schema({
            board: board_schema,
            columns: array_of_schema(column_schema),
            system_columns: system_columns_schema
          })
        when "column_list"
          object_schema({
            columns: array_of_schema(column_schema),
            system_columns: system_columns_schema
          })
        when "attachment_create"
          upload_schema
        when "activity_list"
          page_schema_for(:activities, activity_schema)
        when "board_create"
          object_schema(board: board_schema)
        when "board_access_list"
          page_schema_for(:accesses, object_schema(user: user_summary_schema, involvement: string_schema("Board involvement")))
        when "card_watch"
          object_schema(watching: boolean_schema("Watching this card"))
        when "card_pin"
          object_schema(pinned: boolean_schema("Pinned this card"))
        when "step_list"
          object_schema(steps: array_of_schema(step_schema))
        when "column_update", "column_create"
          object_schema(column: column_schema)
        when "card_list", "pin_list"
          schema = object_schema({
            cards: array_of_schema(card_schema),
            page: { type: "integer", description: "Current 1-based page number" },
            next_page: nullable_schema({ type: "integer", description: "Next page number when more results exist" })
          })
          if name == "card_list"
            compact_card_list_schema(schema)
          else
            schema
          end
        when "card_show"
          object_schema({
            card: card_show_schema,
            text: string_schema("Plain-text card description"),
            metadata: card_metadata_schema
          })
        when "card_create", "card_update", "move_card", "card_move_to_board", "card_publish", "card_reopen", "card_image_assign"
          object_schema({
            card: card_schema,
            metadata: card_metadata_schema
          })
        when "card_assign"
          object_schema({
            card: card_schema,
            assignee: user_summary_schema,
            assigned: boolean_schema("Whether the user is assigned to the card after this call"),
            metadata: card_metadata_schema
          })
        when "step_create", "step_update"
          object_schema({
            step: step_schema,
            card: card_schema,
            metadata: card_metadata_schema
          })
        when "user_list"
          object_schema({
            users: array_of_schema(account_user_schema),
            page: { type: "integer", description: "Current 1-based page number" },
            next_page: nullable_schema({ type: "integer", description: "Next page number when more results exist" })
          })
        when "tag_list"
          object_schema({
            tags: array_of_schema(tag_schema),
            page: { type: "integer", description: "Current 1-based page number" },
            next_page: nullable_schema({ type: "integer", description: "Next page number when more results exist" })
          })
        when "comment_list"
          object_schema({
            comments: array_of_schema(comment_schema),
            page: { type: "integer", description: "Current 1-based page number" },
            next_page: nullable_schema({ type: "integer", description: "Next page number when more results exist" })
          })
        when "comment_create"
          object_schema(comment: comment_schema, card: card_schema, metadata: card_metadata_schema)
        when "comment_update"
          object_schema(comment: comment_schema)
        when "notification_list"
          page_schema_for(:notifications, notification_schema)
        when "notification_mark_read", "notification_mark_unread", "notification_mark_all_read"
          object_schema(updated: { type: "integer", minimum: 0 })
        when "reaction_list"
          object_schema(reactions: array_of_schema(reaction_schema))
        when "reaction_create", "reaction_delete"
          object_schema(reaction: nullable_schema(reaction_schema))
        when "tag_create", "tag_update", "tag_delete"
          object_schema(tag: nullable_schema(tag_schema))
        when "board_access_update"
          object_schema(board: board_schema, access: nullable_schema(object_schema(user: user_summary_schema, involvement: string_schema("Board involvement"))))
        when "board_update", "board_publish", "board_unpublish"
          object_schema(board: nullable_schema(board_schema), published: boolean_schema("Whether the board is publicly published"))
        when "user_preferences_show", "user_preferences_update"
          object_schema(timezone_name: string_schema("IANA time zone"), bundle_email_frequency: string_schema("Notification email frequency"))
        when "step_delete", "comment_delete", "column_delete", "card_delete"
          object_schema(deleted: boolean_schema("Whether the resource was deleted"))
        when "board_delete", "card_image_remove", "user_avatar_remove"
          object_schema(deleted: boolean_schema("Whether the resource was deleted"))
        when "column_reorder"
          object_schema(column: column_schema)
        when "attachment_list"
          object_schema(attachments: array_of_schema(attachment_schema))
        when "step_show"
          object_schema(step: step_schema)
        when "comment_show"
          object_schema(comment: comment_schema)
        when "column_show"
          object_schema({ column: column_schema, cards: array_of_schema(card_schema), page: integer_schema("Current page"), next_page: nullable_schema(integer_schema("Next page when more results exist")) })
        when "card_read_state"
          object_schema(read: boolean_schema("Whether the card is read"))
        when "card_tag_remove"
          object_schema(tagged: boolean_schema("Whether the card remains tagged"))
        when "board_involvement"
          object_schema(involvement: string_schema("Your board involvement"))
        when "notification_tray"
          object_schema(unread_count: { type: "integer", description: "Number of unread notifications" }, notifications: array_of_schema(notification_schema))
        when "user_profile_show", "user_profile_update", "user_show"
          object_schema(user: account_user_schema)
        when "account_settings_show"
          object_schema(account: account_schema, auto_postpone_period_in_days: { type: "integer" }, created_at: timestamp_schema("Account creation time"))
        when "fizzy_launch", "fizzy_open"
          fields = {
            accounts: array_of_schema(object_schema(id: string_schema("ID"), external_account_id: string_schema("Number"), name: string_schema("Account"))),
            values: object_schema(preference_fields), origin: nullable_schema(string_schema("Configured HTTPS origin"))
          }
          fields[:path] = string_schema("Authorized path") if name == "fizzy_open"
          object_schema(fields)
        when "fizzy_mentions"
          object_schema(items: array_of_schema(object_schema(type: string_schema("resource_link"), name: string_schema("Title"), uri: string_schema("Scoped URI"))))
        when "fizzy_preferences"
          object_schema(schema: { type: "object" }, values: object_schema(preference_fields), layout: array_of_schema({ type: "object" }))
        when "fizzy_preferences_update"
          object_schema(values: object_schema(preference_fields))
        when "review_configure"
          object_schema(enabled: boolean_schema("Review is enabled"), columns: nullable_schema(review_columns_schema))
        when "review_queue"
          object_schema(enabled: boolean_schema("Review is enabled"), columns: nullable_schema(review_columns_schema),
            items: array_of_schema(review_item_schema), page: page_schema, next_page: nullable_schema(page_schema))
        when "review_reconcile"
          object_schema(next_event_id: nullable_schema(string_schema("Cursor for the next page of activity")))
        when "review_record"
          object_schema(receipt: review_receipt_schema)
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

      def review_columns_schema
        object_schema(Mcp::ReviewSubscription::COLUMNS.to_h { |key| [ key.to_sym, string_schema("#{key} column id") ] })
      end

      def review_item_schema
        object_schema(
          id: string_schema("Item id"), event_id: string_schema("Event id"), card_id: string_schema("Card id"),
          number: { type: "integer" }, title: string_schema("Card title"), column_id: nullable_schema(string_schema("Column at delivery")),
          revision: string_schema("Current card revision"), owners: array_of_schema(user_summary_schema),
          requested_decision: string_schema("Card summary"), evidence_url: string_schema("Canonical card URL"),
          updated_at: timestamp_schema("Activity timestamp"), activity: string_schema("Activity"), creator: user_summary_schema,
          receipt: nullable_schema(review_receipt_schema)
        )
      end

      def review_receipt_schema
        object_schema(actor: user_summary_schema, action: string_schema("Action"), outcome: string_schema("Outcome"),
          evidence_url: string_schema("Canonical card URL"), blocker: string_schema("Remaining blocker"),
          recorded_at: timestamp_schema("Receipt timestamp"))
      end

      def compact_card_list_schema(full)
        fields = card_schema.fetch(:properties).except(:description, :description_html, :image, :board, :column, :steps)
        row = object_schema(fields.merge(
          board_id: string_schema("Board id"),
          column_id: nullable_schema(string_schema("Workflow column id, null in a system lane")),
          step_count: { type: "integer", minimum: 0 },
          completed_step_count: { type: "integer", minimum: 0 },
          fingerprint: string_schema("Digest of this row's visible facts")
        ))
        compact = object_schema(full[:properties].merge(
          projection: { type: "string", const: "compact" },
          boards: array_of_schema(object_schema(id: string_schema("Board id"), name: string_schema("Board name"), url: string_schema("Board URL"))),
          cards: array_of_schema(row)
        ))
        delta = object_schema(compact[:properties].merge(
          order: array_of_schema(string_schema("Card id in current page order")),
          missing: array_of_schema(string_schema("Known card id absent from this page"))
        ))
        { type: "object", oneOf: [ full, compact, delta ].map { |shape| shape.merge(additionalProperties: false) } }
      end

      def array_of_schema(item_schema)
        { type: "array", items: item_schema }
      end

      def nullable_schema(schema)
        schema.merge(type: Array(schema[:type]) | [ "null" ])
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
          user: account_user_schema
        })
      end

      def account_user_schema
        object_schema({
          id: string_schema("User id"),
          name: string_schema("User name"),
          role: string_schema("User role"),
          avatar: boolean_schema("Whether this user has an avatar")
        })
      end

      def user_summary_schema
        object_schema({
          id: string_schema("User id"),
          name: string_schema("User name")
        })
      end

      def tag_schema
        object_schema({
          id: string_schema("Tag id"),
          title: string_schema("Tag title without leading #"),
          hashtag: string_schema("Tag title with leading #")
        })
      end

      def board_schema
        object_schema({
          id: string_schema("Board id"),
          name: string_schema("Board name"),
          all_access: boolean_schema("Whether all account users can access the board"),
          url: string_schema("Board URL"),
          created_at: timestamp_schema("Board creation timestamp"),
          auto_postpone_period_in_days: { type: "integer", description: "Auto-postpone period in days" },
          public_url: nullable_schema(string_schema("Published board URL")),
          public_description: string_schema("Public board description as HTML")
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
          revision: string_schema("Current card revision for conditional writes"),
          number: { type: "integer", description: "Card number" },
          title: string_schema("Card title"),
          status: string_schema("User-visible card column or status"),
          description: string_schema("Plain-text card description"),
          description_html: string_schema("HTML card description"),
          image: boolean_schema("Whether the card has an attached image"),
          url: string_schema("Card URL"),
          board: board_schema,
          column: nullable_schema(column_schema),
          tags: array_of_schema(string_schema("Tag title with leading #")),
          assignees: array_of_schema(user_summary_schema),
          golden: boolean_schema("Whether the card is marked golden"),
          steps: array_of_schema(step_schema),
          created_at: timestamp_schema("Card creation timestamp"),
          last_active_at: timestamp_schema("Card last activity timestamp")
        })
      end

      def card_show_schema
        schema = card_schema
        schema.merge(
          properties: schema[:properties].except(:description_html),
          required: schema[:required] - [ "description_html" ]
        )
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

      def notification_schema
        object_schema({ id: string_schema("Notification id"), read: boolean_schema("Whether read"), created_at: timestamp_schema("Notification timestamp"), card: card_schema, creator: user_summary_schema })
      end

      def attachment_schema
        object_schema({ filename: string_schema("Attachment filename"), content_type: string_schema("MIME type"), byte_size: { type: "integer", description: "File size in bytes" }, image: boolean_schema("Whether this is an image") })
      end

      def reaction_schema
        object_schema({ id: string_schema("Reaction id"), content: string_schema("Emoji or reaction text"), reacter: user_summary_schema, created_at: timestamp_schema("Reaction timestamp") })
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

  def tool_definitions(include_ui: false)
    self.class.tool_definitions(include_write: @access_token.write?, include_ui: include_ui)
  end

  def call(name, arguments, include_ui: false)
    raise Error.new("Unknown tool", code: -32602) unless name.is_a?(String) && tool_name?(name, include_ui: include_ui)
    raise Forbidden if write_tool?(name) && !@access_token.write?
    raise Error.new("Invalid arguments", code: -32602) unless arguments.is_a?(Hash)

    @last_account_id = @access_token.account_bound? ? @access_token.account_id : nil
    @last_user = nil
    @include_ui = include_ui
    @pending_review = nil
    @edit_html = nil
    @card_previews = nil
    @card_cover = nil
    @shown_cards = []
    result public_send(name, arguments)
  end

  def search(arguments)
    query = required_string_argument(arguments, "query")
    limit = limit_for(arguments)

    cards = if (account_id = account_identifier(arguments)).present?
      with_account(account_id) { |_account, user| search_cards(user, query, limit) }
    else
      each_account.flat_map { |account, user| with_current(account, user) { search_cards(user, query, limit) } }.first(limit)
    end

    {
      results: cards.map { |account, card| search_result_hash(account, card) }
    }
  end

  def fetch(arguments)
    with_found_card(arguments.merge("card_id" => required_identifier_argument(arguments, "id"))) do |account, _user, card|
      {
        id: card.id,
        title: card.title,
        text: card.description.to_plain_text,
        html: card.description.to_s,
        url: card_url(account, card),
        metadata: card_metadata(account, card)
      }
    end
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
      boards, page, next_page = paginate_relation(
        user.boards.ordered_by_recently_accessed.includes(:creator, :entropy),
        arguments
      )

      {
        boards: boards.map { |board| board_hash(board) },
        page: page,
        next_page: next_page
      }
    end
  end

  def board_show(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))

      {
        board: board_hash(board),
        columns: board.columns.sorted.map { |column| column_hash(column) },
        system_columns: Board.system_column_names
      }
    end
  end

  def column_list(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))

      {
        columns: board.columns.sorted.map { |column| column_hash(column) },
        system_columns: Board.system_column_names
      }
    end
  end

  def column_update(arguments)
    with_account(required_account_identifier(arguments)) do |_account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      column = board.columns.find(required_identifier_argument(arguments, "column_id"))
      attributes = column_update_attributes(arguments)

      column.update!(attributes)

      {
        column: column_hash(column.reload)
      }
    end
  end

  def card_list(arguments)
    projection = optional_string_argument(arguments, "projection")
    known = compact_known_rows(arguments) if projection == "compact"
    if arguments.key?("projection") && projection != "compact"
      raise Error.new("projection must be compact", code: -32602)
    end
    if arguments.key?("known") && projection != "compact"
      raise Error.new("known requires projection compact", code: -32602)
    end

    with_account(required_account_identifier(arguments)) do |account, user|
      cards = filtered_cards_relation(user, arguments, compact: projection == "compact")
      rows, page, next_page = paginate_cards(cards, user, arguments)

      if projection == "compact"
        compact_card_list(account, rows, page, next_page, known)
      else
        {
          cards: rows.map { |card| card_hash(account, card) },
          page: page,
          next_page: next_page
        }
      end
    end
  end

  def card_show(arguments)
    with_found_card(arguments) do |account, user, card|
      @card_previews = card_previews(card) if @include_ui
      @card_cover = card_cover(card) if @include_ui
      if @include_ui && @access_token.write? && !self.class.read_only_mode?
        @edit_html = card.description.body&.to_html.to_s
        @pending_review = pending_review_for(card, user)
      end
      {
        card: card_hash(account, card),
        text: card.description.to_plain_text,
        metadata: card_metadata(account, card)
      }
    end
  end

  def card_create(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      board = user.boards.find(required_identifier_argument(arguments, "board_id"))
      attributes = {
        title: required_string_argument(arguments, "title"),
        description: rich_text(optional_string_argument(arguments, "description"), board),
        creator: user,
        status: "published"
      }

      if (column_id = optional_identifier_argument(arguments, "column_id")).present?
        attributes[:column] = board.columns.find(column_id)
      end

      card = Mcp::WriteReceipt.record(
        actor: user, method: "card_create", key: optional_idempotency_key(arguments),
        arguments: arguments, scope: user.accessible_cards.published
      ) do
        Card.transaction do
          created = board.cards.create!(attributes)
          apply_card_workflow(created, arguments)
          created
        end
      end

      {
        card: card_hash(account, card.reload),
        metadata: card_metadata(account, card)
      }
    end
  end

  def card_update(arguments)
    change_card(arguments) do |_user, card|
      attributes = {}
      attributes["title"] = optional_string_argument(arguments, "title") if arguments.key?("title")
      attributes["description"] = rich_text(optional_string_argument(arguments, "description"), card.board) if arguments.key?("description")

      card.update!(attributes) if attributes.present?
      move_card_to_column_argument(card, optional_identifier_argument(arguments, "column_id")) if arguments.key?("column_id")
      apply_card_workflow(card, arguments)
      {}
    end
  end

  def move_card(arguments)
    change_card(arguments) do |user, card|
      target = move_target(arguments)
      column_id = optional_identifier_argument(arguments, "column_id")

      if column_id.blank? && (system_column_name = Board.system_column_name_for(target))
        move_card_to_system_column(card, system_column_name, user)
      else
        column = move_target_column(card, arguments, column_id)
        card.triage_into(column)
      end

      {}
    end
  end

  def card_assign(arguments)
    change_card(arguments) do |_user, card|
      assignee = card.board.users.active.find(required_identifier_argument(arguments, "assignee_id"))

      if arguments.key?("assigned") && !arguments["assigned"].nil?
        desired = boolean_argument(arguments, "assigned")
        card.toggle_assignment(assignee) if card.assigned_to?(assignee) != desired
      else
        card.toggle_assignment(assignee)
      end

      { assignee: user_summary_hash(assignee), assigned: card.assignments.exists?(assignee: assignee) }
    end
  end

  def step_create(arguments)
    change_card(arguments) do |_user, card|
      content = required_string_argument(arguments, "content").strip
      raise Error.new("content is required", code: -32602) if content.blank?

      step = card.steps.create!(content: content)
      { step: step_hash(step) }
    end
  end

  def step_update(arguments)
    change_card(arguments) do |_user, card|
      step = card.steps.find(required_identifier_argument(arguments, "step_id"))
      attributes = {}

      if arguments.key?("completed") && !arguments["completed"].nil?
        attributes[:completed] = boolean_argument(arguments, "completed")
      end

      if arguments.key?("content") && !arguments["content"].nil?
        content = optional_string_argument(arguments, "content").to_s.strip
        raise Error.new("content cannot be blank", code: -32602) if content.blank?

        attributes[:content] = content
      end

      raise Error.new("completed or content is required", code: -32602) if attributes.empty?

      step.update!(attributes)
      { step: step_hash(step.reload) }
    end
  end

  def user_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      relation = if (board_id = optional_identifier_argument(arguments, "board_id")).present?
        user.boards.find(board_id).users.active.alphabetically
      else
        account.users.active.alphabetically
      end

      users, page, next_page = paginate_relation(relation, arguments)

      {
        users: users.map { |member| account_user_hash(member) },
        page: page,
        next_page: next_page
      }
    end
  end

  def tag_list(arguments)
    with_account(required_account_identifier(arguments)) do |account, user|
      relation = if (board_id = optional_identifier_argument(arguments, "board_id")).present?
        user.boards.find(board_id).tags.order(Arel.sql("lower(tags.title)"))
      else
        account.tags.order(Arel.sql("lower(tags.title)"))
      end

      tags, page, next_page = paginate_relation(relation, arguments)

      {
        tags: tags.map { |tag| tag_hash(tag) },
        page: page,
        next_page: next_page
      }
    end
  end

  def comment_list(arguments)
    with_found_card(arguments) do |account, _user, card|
      comments, page, next_page = paginate_relation(card.comments.chronologically.preloaded, arguments)

      {
        comments: comments.map { |comment| comment_hash(account, comment) },
        page: page,
        next_page: next_page
      }
    end
  end

  def comment_create(arguments)
    change_card(arguments) do |user, card|
      comment = Mcp::WriteReceipt.record(
        actor: user, method: "comment_create", key: optional_idempotency_key(arguments),
        arguments: arguments, scope: card.comments
      ) do
        card.comments.create!(creator: user, body: rich_text(required_string_argument(arguments, "body"), card.board))
      end

      { comment: comment_hash(card.account, comment.reload) }
    end
  end

  private
    def result(payload)
      meta = {
        "fizzy/capabilities" => { write: @access_token.write? && !self.class.read_only_mode? }
      }
      if @include_ui && Mcp::ReviewSubscription.enabled? && self.class.tool_definition("review_queue", include_ui: true)
        meta["fizzy/capabilities"][:review] = true
        meta["fizzy/pendingReview"] = @pending_review if @pending_review
      end
      meta["fizzy/previews"] = @card_previews if @card_previews.present?
      meta["fizzy/cover"] = @card_cover if @card_cover.present?
      meta["fizzy/cards"] = card_details(@shown_cards) if @include_ui && @shown_cards.any? && (payload.key?(:card) || payload.key?(:cards))
      meta["fizzy/editHtml"] = @edit_html if !@edit_html.nil? && @include_ui && @access_token.write? && !self.class.read_only_mode?
      meta["fizzy/context"] = { account_id: @last_account_id } if @last_account_id.present?
      if @include_ui && @last_user && @last_user.account_id == @last_account_id
        meta["fizzy/context"][:user] = user_summary_hash(@last_user)
      end

      {
        content: [ { type: "text", text: JSON.pretty_generate(payload) } ],
        structuredContent: payload,
        isError: false,
        _meta: meta
      }
    end

    def tool_name?(name, include_ui: false)
      self.class.tool_definitions(include_write: true, include_ui: include_ui).any? { |tool| tool[:name] == name }
    end

    def write_tool?(name)
      self.class.write_tool_name?(name)
    end

    def filtered_cards_relation(user, arguments, compact: false)
      cards = user.accessible_cards.published
      cards = compact ? cards.preload(:board, :column, :tags, :assignees, :steps, :closure, :not_now, :goldness) : cards.preloaded

      if (board_id = optional_identifier_argument(arguments, "board_id")).present?
        board = user.boards.find(board_id)
        cards = cards.where(board_id: board.id)
      end

      if (column_id = optional_identifier_argument(arguments, "column_id")).present?
        column_scope = board ? board.columns : user.accessible_columns
        column = column_scope.find(column_id)
        cards = cards.where(column_id: column.id)
      end

      if (indexed_by = optional_string_argument(arguments, "indexed_by")).present?
        raise Error.new("indexed_by must be one of: #{CARD_INDEX_VALUES.join(', ')}", code: -32602) unless indexed_by.in?(CARD_INDEX_VALUES)

        cards = cards.indexed_by(indexed_by)
      end

      if (tag = optional_string_argument(arguments, "tag")).present?
        if normalized_tag = normalized_tag_title(tag)
          cards = cards.joins(:tags).where(tags: { title: normalized_tag }).distinct
        end
      end

      if (assignee_id = optional_identifier_argument(arguments, "assignee_id")).present?
        cards = cards.assigned_to(assignee_id)
      end

      sorted_by = optional_string_argument(arguments, "sorted_by").presence || "latest"
      raise Error.new("sorted_by must be one of: #{CARD_SORT_VALUES.join(', ')}", code: -32602) unless sorted_by.in?(CARD_SORT_VALUES)

      filter_card_history(filter_card_sets(cards, arguments), arguments).sorted_by(sorted_by)
    end

    def paginate_cards(cards, user, arguments)
      query = optional_string_argument(arguments, "query")
      if arguments.key?("terms")
        query = [ query, *filter_values(arguments, "terms") ].compact.join(" ")
      end
      if query.present?
        matches = cards.mentioning(query, user: user).distinct
        cards = matches.exists? ? matches : substring_matches(cards, query)
      end
      paginate_relation(cards, arguments)
    end

    def paginate_relation(relation, arguments, page: page_for(arguments), limit: limit_for(arguments))
      offset = (page - 1) * limit
      records = relation.offset(offset).limit(limit + 1).to_a
      next_page = records.size > limit ? page + 1 : nil
      [ records.first(limit), page, next_page ]
    end

    def search_cards(user, query, limit)
      search_records = user.search(query).limit(limit).results
      cards = search_records.map(&:card).uniq
      cards = substring_matches(user.accessible_cards.published.latest, query).limit(limit) if cards.empty?
      cards.map { |card| [ user.account, card ] }
    end

    def substring_matches(cards, query)
      pattern = /#{Regexp.escape(query)}/i
      ids = cards.except(:order, :preload, :includes).with_rich_text_description.find_each.filter_map do |card|
        card.id if card.title.to_s.match?(pattern) || card.description.to_plain_text.match?(pattern)
      end
      cards.where(id: ids)
    end

    # Keep the destination stable from rich text validation through the embed save.
    # A move before the lock invalidates this request, even if both boards are visible.
    def with_locked_card(arguments)
      with_found_card(arguments) do |account, user, found|
        Card.transaction do
          card = user.accessible_cards.published.where(board_id: found.board_id).lock.find(found.id)
          yield account, user, card
        end
      end
    end

    def change_card(arguments)
      with_found_card(arguments) do |account, user, found|
        scope = user.accessible_cards.published.where(board_id: found.board_id)
        fields = Card.transaction do
          card = scope.lock.find(found.id)
          check_expected_revision!(card, arguments)
          yield user, card
        end

        committed_card = scope.preloaded.find(found.id)
        fields.merge(card: card_hash(account, committed_card), metadata: card_metadata(account, committed_card))
      end
    end

    def check_expected_revision!(card, arguments)
      return unless arguments.key?("expected_revision")

      expected = required_string_argument(arguments, "expected_revision")
      current = card_revision(card)
      raise Conflict.new("Card changed since it was read", data: {
        type: "revision_conflict",
        current_revision: current,
        recovery: "Read the card again and retry with its current revision"
      }) unless expected == current
    end

    def optional_idempotency_key(arguments)
      return unless arguments.key?("idempotency_key")

      key = required_string_argument(arguments, "idempotency_key")
      if key.bytesize > 255
        raise Error.new("idempotency_key must be at most 255 bytes", code: -32602)
      end

      key
    end

    def with_found_card(arguments)
      identifier = required_identifier_argument(arguments, "card_id")

      if (account_id = account_identifier(arguments)).present?
        with_account(account_id) do |account, user|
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
      card = relation.find_by(id: identifier) || (relation.find_by(number: identifier.to_i) if card_number_identifier?(identifier))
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
      @last_account_id = account.id
      @last_user = user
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
      explicit = optional_identifier_argument(arguments, "account_id").presence ||
        optional_identifier_argument(arguments, "account_slug").presence

      if explicit.present?
        explicit
      elsif @access_token.account_bound?
        @access_token.account_id
      end
    end

    def required_string_argument(arguments, key)
      value = optional_string_argument(arguments, key)
      value.presence || raise(Error.new("#{key} is required", code: -32602))
    end

    def optional_string_argument(arguments, key)
      value = arguments[key]
      return nil if value.nil?
      raise Error.new("#{key} must be a string", code: -32602) unless value.is_a?(String)

      value
    end

    def required_identifier_argument(arguments, key)
      value = optional_identifier_argument(arguments, key)
      value.presence || raise(Error.new("#{key} is required", code: -32602))
    end

    def optional_identifier_argument(arguments, key)
      value = arguments[key]
      return nil if value.nil?

      case value
      when String
        value
      when Integer
        value.to_s
      else
        raise Error.new("#{key} must be a string", code: -32602)
      end
    end

    def boolean_argument(arguments, key)
      value = arguments[key]

      case value
      when true, "true"
        true
      when false, "false"
        false
      else
        raise Error.new("#{key} must be a boolean", code: -32602)
      end
    end

    def limit_for(arguments, default: 25, maximum: 50)
      raw = arguments["limit"]
      return default if raw.nil? || raw == ""

      integer_argument(raw, "limit").clamp(1, maximum)
    end

    def page_for(arguments)
      raw = arguments["page"]
      return 1 if raw.nil? || raw == ""

      value = integer_argument(raw, "page")
      raise Error.new("page must be at least 1", code: -32602) if value < 1

      value
    end

    def integer_argument(value, key)
      case value
      when Integer
        value
      when String
        raise Error.new("#{key} must be an integer", code: -32602) unless value.match?(/\A-?\d+\z/)

        value.to_i
      else
        raise Error.new("#{key} must be an integer", code: -32602)
      end
    end

    def apply_card_workflow(card, arguments)
      apply_golden(card, arguments) if arguments.key?("golden") && !arguments["golden"].nil?
      apply_tags(card, arguments["tag_titles"]) if arguments.key?("tag_titles") && !arguments["tag_titles"].nil?
      apply_steps(card, arguments["steps"]) if arguments.key?("steps") && !arguments["steps"].nil?
    end

    def column_update_attributes(arguments)
      attributes = {}
      attributes["name"] = optional_string_argument(arguments, "name") if arguments.key?("name")
      attributes["color"] = column_color_value(optional_string_argument(arguments, "color")) if arguments.key?("color")

      raise Error.new("name or color is required", code: -32602) if attributes.empty?

      attributes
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

    def move_target_column(card, arguments, column_id)
      return card.board.columns.find(column_id) if column_id.present?

      case normalized_move_target(move_target(arguments))
      when "backlog"
        card.board.columns.sorted.first || raise(Error.new("Column not found", code: -32004))
      when "next"
        card.column&.right_column || raise(Error.new("Next column not found", code: -32004))
      when ""
        raise Error.new("target or column_id is required", code: -32602)
      else
        card.board.columns.detect { |column| normalized_move_target(column.name) == normalized_move_target(move_target(arguments)) } ||
          raise(Error.new("Column not found", code: -32004))
      end
    end

    def move_target(arguments)
      (optional_string_argument(arguments, "target").presence || optional_string_argument(arguments, "destination")).to_s.strip
    end

    def normalized_move_target(target)
      target.to_s.strip.downcase
    end

    def apply_golden(card, arguments)
      boolean_argument(arguments, "golden") ? card.gild : card.ungild
    end

    def apply_tags(card, titles)
      string_array_argument(titles, "tag_titles").filter_map { |title| normalized_tag_title(title) }.each do |title|
        tag = card.account.tags.find_or_create_by!(title: title)
        card.taggings.find_or_create_by!(tag: tag)
      end
    end

    def apply_steps(card, contents)
      existing_contents = card.steps.pluck(:content)

      string_array_argument(contents, "steps").map { |content| content.strip }.reject(&:blank?).each do |content|
        next if existing_contents.include?(content)

        card.steps.create!(content: content)
        existing_contents << content
      end
    end

    def string_array_argument(value, key)
      raise Error.new("#{key} must be an array of strings", code: -32602) unless value.is_a?(Array) && value.all? { |entry| entry.is_a?(String) }

      value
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
        user: account_user_hash(user)
      }
    end

    def account_user_hash(user)
      {
        id: user.id,
        name: user.name,
        role: user.role,
        avatar: user.avatar.attached?
      }
    end

    def user_summary_hash(user)
      {
        id: user.id,
        name: user.name
      }
    end

    def tag_hash(tag)
      {
        id: tag.id,
        title: tag.title,
        hashtag: tag.hashtag
      }
    end

    def board_hash(board)
      {
        id: board.id,
        name: board.name,
        all_access: board.all_access?,
        url: @url_context.board_url(board, script_name: board.account.slug),
        created_at: board.created_at.utc.iso8601,
        auto_postpone_period_in_days: board.auto_postpone_period_in_days,
        public_url: board.published? ? @url_context.published_board_url(board) : nil,
        public_description: board.published? || Current.user.can_administer_board?(board) ? board.public_description.to_s : ""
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
      @shown_cards << card

      {
        id: card.id,
        revision: card_revision(card),
        number: card.number,
        title: card.title,
        status: card_status(card),
        description: card.description.to_plain_text,
        description_html: card.description.to_s,
        image: card.image.attached?,
        url: card_url(account, card),
        board: board_hash(card.board),
        column: card.active_workflow_column && column_hash(card.active_workflow_column),
        tags: card.tags.alphabetically.map(&:hashtag),
        assignees: card.assignees.active.alphabetically.map { |assignee| user_summary_hash(assignee) },
        golden: card.golden?,
        steps: step_hashes(card),
        created_at: card.created_at.utc.iso8601,
        last_active_at: card.last_active_at.utc.iso8601
      }
    end

    def card_revision(card)
      card.updated_at.utc.iso8601(6)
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
