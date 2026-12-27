class Mcp::Server
  CONFIRMATION_TARGET_FIELDS = %w[
    account_id board_id card_id column_id step_id comment_id reaction_id tag_id user_id notification_id
  ].freeze
  CONFIRMATION_CHANGE_FIELDS = {
    "board_access_update" => %w[ access involvement ],
    "board_create" => %w[ name all_access ],
    "board_update" => %w[ name all_access user_ids auto_postpone_period_in_days ],
    "tag_update" => %w[ title ]
  }.freeze

  PROTOCOL_VERSION = "2026-07-28"
  LEGACY_PROTOCOL_VERSION = "2025-11-25"
  LEGACY_PROTOCOL_VERSIONS = [ LEGACY_PROTOCOL_VERSION, "2025-06-18" ].freeze
  SUPPORTED_PROTOCOL_VERSIONS = ([ PROTOCOL_VERSION ] + LEGACY_PROTOCOL_VERSIONS).freeze

  def self.supports_protocol_version?(protocol_version)
    protocol_version.blank? || protocol_version.in?(SUPPORTED_PROTOCOL_VERSIONS)
  end

  def initialize(access_token:, url_context:, auth_challenge: nil, protocol_version: LEGACY_PROTOCOL_VERSION)
    @access_token = access_token
    @url_context = url_context
    @auth_challenge = auth_challenge
    @protocol_version = protocol_version
  end

  def handle(message)
    if message.is_a?(Array)
      responses = message.presence ? message.filter_map { |entry| handle_single(entry) } : [ error(nil, -32600, "Invalid Request") ]
      responses.presence
    else
      handle_single(message)
    end
  end

  private
    def handle_single(message)
      return error(nil, -32600, "Invalid Request") unless message.is_a?(Hash)

      if notification?(message)
        nil
      else
        dispatch(message)
      end
    end

    def notification?(message)
      message["id"].nil? && message["method"].is_a?(String) && message["method"].start_with?("notifications/")
    end

    def dispatch(message)
      return error(valid_error_id(message), -32600, "Invalid Request") unless valid_request_envelope?(message)
      return error(message["id"], -32602, "Invalid params") if message.key?("params") && !message["params"].is_a?(Hash)
      return error(message["id"], -32601, "Method not found") if modern_protocol? && message["method"].in?(%w[ initialize ping ])

      case message["method"]
      when "server/discover"
        response(message["id"], discovery_result)
      when "initialize"
        protocol_version = message.dig("params", "protocolVersion")

        if self.class.supports_protocol_version?(protocol_version)
          response(message["id"], initialize_result(protocol_version))
        else
          error(message["id"], -32602, "Unsupported protocol version")
        end
      when "ping"
        response(message["id"], {})
      when "tools/list"
        tools = toolbox.tool_definitions(include_ui: ui_extension_enabled?(message)).sort_by { |tool| tool[:name] }
        response(message["id"], list_result({ tools: tools }))
      when "tools/call"
        params = message["params"] || {}
        arguments = params.key?("arguments") && !params["arguments"].nil? ? params["arguments"] : {}
        response(message["id"], call_tool(params, arguments, message))
      when "events/list"
        response(message["id"], Mcp::Events.list(access_token: @access_token, params: message["params"] || {}))
      when "events/subscribe"
        response(message["id"], Mcp::Events.subscribe(access_token: @access_token, params: message["params"] || {}))
      when "events/unsubscribe"
        response(message["id"], Mcp::Events.unsubscribe(access_token: @access_token, params: message["params"] || {}))
      when "resources/list"
        items = resources.list(include_ui: ui_extension_enabled?(message)).sort_by { |resource| resource[:uri] }
        response(message["id"], list_result({ resources: items }, ttl: 0))
      when "resources/read"
        uri = message.dig("params", "uri")
        read_payload = resources.read(uri)
        cache_options = Mcp::Apps.ui_uri?(uri) ? { ttl: 300_000, cache_scope: "public" } : { ttl: 0, cache_scope: "private" }
        response(message["id"], list_result(read_payload, **cache_options))
      else
        error(message["id"], -32601, "Method not found")
      end
    rescue Mcp::Toolbox::Forbidden => exception
      response(message["id"], tool_error_result(exception.message, www_authenticate: @auth_challenge))
    rescue Mcp::Toolbox::Error => exception
      code = modern_protocol? && exception.is_a?(Mcp::Resources::Error) ? -32602 : exception.code
      error(message["id"], code, exception.message).tap do |payload|
        payload[:error][:data] = exception.data if exception.respond_to?(:data) && exception.data
      end
    rescue ActiveRecord::RecordNotFound
      error(message["id"], -32004, "Not found")
    rescue ActiveRecord::RecordInvalid => exception
      error(message["id"], -32602, exception.record.errors.full_messages.to_sentence)
    end

    def valid_request_envelope?(message)
      message["jsonrpc"] == "2.0" &&
        message["method"].is_a?(String) &&
        message["method"].present? &&
        (!message.key?("id") || message["id"].nil? || message["id"].is_a?(String) || message["id"].is_a?(Numeric))
    end

    def valid_error_id(message)
      id = message["id"]
      id if id.is_a?(String) || id.is_a?(Numeric)
    end

    def initialize_result(protocol_version)
      {
        protocolVersion: negotiated_protocol_version(protocol_version),
        capabilities: server_capabilities,
        serverInfo: server_info
      }
    end

    def discovery_result
      list_result({ supportedVersions: SUPPORTED_PROTOCOL_VERSIONS, capabilities: server_capabilities })
    end

    def server_capabilities
      capabilities = {
        tools: { listChanged: false },
        resources: { listChanged: false },
        extensions: Mcp::Apps.server_extension_capability
      }
      capabilities[:events] = {} if Mcp::Events.enabled?
      capabilities
    end

    def server_info
      { name: "fizzy", title: "Fizzy", version: "1.0.0" }
    end

    def list_result(payload, ttl: 60_000, cache_scope: "private")
      modern_protocol? ? payload.merge(ttlMs: ttl, cacheScope: cache_scope) : payload
    end

    def negotiated_protocol_version(protocol_version)
      if protocol_version.in?(LEGACY_PROTOCOL_VERSIONS)
        protocol_version
      else
        LEGACY_PROTOCOL_VERSION
      end
    end

    def ui_extension_enabled?(message)
      if modern_protocol?
        Mcp::Apps.supported_by?(message.dig("params", "_meta", "io.modelcontextprotocol/clientCapabilities"))
      else
        true
      end
    end

    def modern_protocol?
      @protocol_version == PROTOCOL_VERSION
    end

    def call_tool(params, arguments, message)
      name = params["name"]
      raise Mcp::Toolbox::Error.new("Invalid arguments", code: -32602) unless name.is_a?(String) && arguments.is_a?(Hash)

      if Mcp::Toolbox.write_tool_name?(name)
        raise Mcp::Toolbox::Forbidden unless @access_token.write?
        raise Mcp::Toolbox::Error.new("Writes are disabled", code: -32602) if Mcp::Toolbox.read_only_mode?
        raise Mcp::Toolbox::Error.new("Unknown or disabled tool", code: -32602) unless Mcp::Toolbox.tool_definition(name, include_ui: ui_extension_enabled?(message))
      end

      if params.key?("requestState")
        unless modern_protocol? && elicitation_supported?(message)
          raise Mcp::Toolbox::Error.new("Confirmation retry requires 2026-07-28 elicitation", code: -32602)
        end

        begin
          confirmation = Mcp::Confirmation.consume!(params["requestState"], access_token: @access_token,
            account_id: confirmation_account_id(arguments), name: name, arguments: confirmation_subject(arguments, message),
            input_responses: params["inputResponses"])
        rescue Mcp::Confirmation::Invalid
          raise Mcp::Toolbox::Error.new("Confirmation is invalid, expired, or already used", code: -32602)
        end
        return { content: [ { type: "text", text: "Action cancelled." } ], isError: true } unless confirmation
      elsif Mcp::Toolbox.write_tool_name?(name) && Mcp::Toolbox.confirmation_required?(name, arguments)
        return confirmation_required_result(name, arguments, message)
      end

      toolbox.call(name, arguments, include_ui: ui_extension_enabled?(message))
    end

    def confirmation_required_result(name, arguments, message)
      unless modern_protocol? && elicitation_supported?(message)
        raise Mcp::Toolbox::Error.new("This action requires confirmation through 2026-07-28 elicitation", code: -32602)
      end
      raise Mcp::Toolbox::Error.new("An account is required for confirmation", code: -32602) unless confirmation_account_id(arguments).present?

      definition = Mcp::Toolbox.tool_definition(name)
      state = Mcp::Confirmation.issue!(
        access_token: @access_token,
        account_id: confirmation_account_id(arguments),
        name: name,
        arguments: confirmation_subject(arguments, message)
      )
      {
        resultType: "input_required",
        inputRequests: {
          confirmation: {
            method: "elicitation/create",
            params: {
              mode: "form",
              message: confirmation_prompt(definition, name, arguments),
              **confirmation_schema(message)
            }
          }
        },
        requestState: state
      }
    end

    def elicitation_supported?(message)
      capabilities = message.dig("params", "_meta", "io.modelcontextprotocol/clientCapabilities")
      capabilities.is_a?(Hash) && capabilities["elicitation"].is_a?(Hash) &&
        capabilities.dig("elicitation", "form").is_a?(Hash)
    end

    def confirmation_subject(arguments, message)
      { arguments: arguments, form: openai_form?(message) ? "openai" : "standard" }
    end

    def openai_form?(message)
      capabilities = message.dig("params", "_meta", "io.modelcontextprotocol/clientCapabilities")
      extensions = capabilities["extensions"]
      form = extensions["openai/elicitation"] if extensions.is_a?(Hash)
      form.is_a?(Hash) && form["form"].is_a?(Hash)
    end

    def confirmation_schema(message)
      schema = {
        type: "object",
        properties: { confirmed: { type: "boolean", title: "Confirm this action" } },
        required: [ "confirmed" ]
      }

      if openai_form?(message)
        {
          requestedSchema: { type: "object", properties: {} },
          _meta: { "openai/elicitation" => { requestedSchema: schema } }
        }
      else
        { requestedSchema: schema }
      end
    end

    def confirmation_prompt(definition, name, arguments)
      target = arguments.slice(*CONFIRMATION_TARGET_FIELDS)
      changes = arguments.slice(*CONFIRMATION_CHANGE_FIELDS.fetch(name, []))
      target = name if target.empty?
      changes_text = ". Requested changes: #{JSON.generate(changes)}" if changes.present?
      "Confirm #{definition[:title]}? Target: #{target.is_a?(String) ? target : JSON.generate(target)}#{changes_text}. Consequence: #{definition[:description]}"
    end

    def confirmation_account_id(arguments)
      @access_token.account_id || arguments["account_id"] || arguments["account_slug"]
    end

    def toolbox
      @toolbox ||= Mcp::Toolbox.new(access_token: @access_token, url_context: @url_context)
    end

    def resources
      @resources ||= Mcp::Resources.new(access_token: @access_token, url_context: @url_context)
    end

    def response(id, result)
      if modern_protocol?
        result = result.merge(resultType: result[:resultType] || "complete", _meta: (result[:_meta] || {}).merge(
          "io.modelcontextprotocol/serverInfo" => server_info
        ))
      end
      { jsonrpc: "2.0", id: id, result: result }
    end

    def error(id, code, message, www_authenticate: nil)
      { jsonrpc: "2.0", id: id, error: { code: code, message: message } }.tap do |payload|
        payload[:_meta] = { "mcp/www_authenticate": www_authenticate } if www_authenticate.present?
      end
    end

    def tool_error_result(message, www_authenticate: nil)
      {
        content: [ { type: "text", text: message } ],
        isError: true
      }.tap do |payload|
        payload[:_meta] = { "mcp/www_authenticate": www_authenticate } if www_authenticate.present?
      end
    end
end
