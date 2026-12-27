class McpController < ApplicationController
  allow_any_user_agent
  ignores_idempotency_keys because: "MCP multiplexes JSON-RPC methods whose results cannot be replayed as REST creates"

  skip_before_action :require_account
  skip_before_action :require_authentication
  skip_before_action :ensure_can_access_account
  skip_forgery_protection

  before_action :validate_origin
  before_action :authenticate_access_token, except: :discovery

  NAMED_METHODS = {
    "tools/call" => "name",
    "resources/read" => "uri",
    "prompts/get" => "name"
  }.freeze

  def discovery
    render json: {
      name: "fizzy",
      title: "Fizzy",
      version: "1.0.0",
      protocolVersion: Mcp::Server::PROTOCOL_VERSION,
      capabilities: {
        tools: { listChanged: false },
        resources: { listChanged: false },
        extensions: Mcp::Apps.server_extension_capability,
        events: ({} if Mcp::Events.enabled?)
      }.compact,
      endpoint: mcp_url(script_name: nil),
      authorization_server: oauth_authorization_server_url(script_name: nil),
      protected_resource: oauth_mcp_protected_resource_url(script_name: nil)
    }
  end

  def show
    head :method_not_allowed
  end

  def create
    message = parsed_message
    response.headers["Cache-Control"] = "no-store"

    if unsupported_protocol_header?
      error = json_rpc_error(json_rpc_id(message), -32022, "Unsupported protocol version", modern: true)
      error[:error][:data] = { requested: request.headers["MCP-Protocol-Version"], supported: Mcp::Server::SUPPORTED_PROTOCOL_VERSIONS }
      render status: :bad_request, json: error
    elsif validation_error = stateless_request_error(message)
      render status: :bad_request, json: json_rpc_error(json_rpc_id(message), *validation_error, modern: true)
    elsif mcp_response = mcp_server.handle(message)
      status = modern_protocol? && mcp_response.dig(:error, :code) == -32601 ? :not_found : :ok
      render status: status, json: mcp_response
    else
      head :accepted
    end
  rescue JSON::ParserError
    response.headers["Cache-Control"] = "no-store"
    render status: :bad_request, json: json_rpc_error(nil, -32700, "Parse error")
  end

  def destroy
    head :method_not_allowed
  end

  private
    # JSON-RPC reads raw_post itself. Keep the Rails parameter parser from
    # logging the unfiltered request body on malformed JSON, including uploads.
    def process_action(...)
      request.request_parameters = {} if request.post?
      super
    end

    def mcp_server
      Mcp::Server.new(
        access_token: @access_token,
        url_context: self,
        protocol_version: request.headers["MCP-Protocol-Version"].presence || Mcp::Server::LEGACY_PROTOCOL_VERSION,
        auth_challenge: bearer_challenge(
          error: "insufficient_scope",
          error_description: "Read and write scope required",
          scope: "read write"
        )
      )
    end

    def authenticate_access_token
      access_token = Identity::AccessToken.find_honored(bearer_token)

      if access_token && usable_for_mcp?(access_token)
        @access_token = access_token
        Current.access_token = @access_token
        Current.identity = @access_token.identity
      else
        response.headers["WWW-Authenticate"] = bearer_challenge(error: "invalid_token", error_description: "Missing or invalid bearer token")
        response.headers["Cache-Control"] = "no-store"
        render status: :unauthorized, json: { error: "unauthorized" }
      end
    end

    def usable_for_mcp?(access_token)
      !access_token.delegated? && (access_token.personal? || !access_token.audienced? || access_token.audience.to_s.delete_suffix("/") == mcp_resource_url)
    end

    def bearer_challenge(error: nil, error_description: nil, scope: nil)
      [
        %(Bearer realm="Fizzy MCP"),
        %(resource_metadata="#{oauth_mcp_protected_resource_url(script_name: nil)}"),
        (%(error="#{error}") if error.present?),
        (%(error_description="#{error_description}") if error_description.present?),
        (%(scope="#{scope}") if scope.present?)
      ].compact.join(", ")
    end

    def bearer_token
      request.authorization.to_s[/\ABearer (.+)\z/i, 1]
    end

    def mcp_resource_url
      mcp_url(script_name: nil)
    end

    def parsed_message
      JSON.parse(request.raw_post)
    end

    def json_rpc_error(id, code, message, modern: modern_protocol?)
      { jsonrpc: "2.0", id: id, error: { code: code, message: message } }.tap do |payload|
        payload.delete(:id) if modern && id.nil?
      end
    end

    def unsupported_protocol_header?
      request.headers["MCP-Protocol-Version"].present? &&
        !Mcp::Server.supports_protocol_version?(request.headers["MCP-Protocol-Version"])
    end

    def modern_protocol?
      request.headers["MCP-Protocol-Version"] == Mcp::Server::PROTOCOL_VERSION
    end

    def stateless_request_error(message)
      params = message["params"] if message.is_a?(Hash)
      metadata = params["_meta"] if params.is_a?(Hash)
      body_version = metadata["io.modelcontextprotocol/protocolVersion"] if metadata.is_a?(Hash)
      has_protocol_metadata = metadata.is_a?(Hash) &&
        (metadata.key?("io.modelcontextprotocol/protocolVersion") || metadata.key?("io.modelcontextprotocol/clientCapabilities"))
      return unless modern_protocol? || has_protocol_metadata

      unless message.is_a?(Hash) && message["jsonrpc"] == "2.0" && message["method"].is_a?(String) && message["method"].present?
        return [ -32600, "Invalid Request" ]
      end

      unless valid_modern_id?(message)
        return [ -32600, "Invalid Request" ]
      end

      return [ -32602, "Invalid request metadata" ] unless params.is_a?(Hash) && metadata.is_a?(Hash)
      return [ -32602, "Protocol version metadata is required" ] unless body_version.is_a?(String) && body_version.present?

      unless modern_protocol? && body_version == request.headers["MCP-Protocol-Version"] &&
          valid_header_chars?(request.headers["Mcp-Method"]) && message["method"] == request.headers["Mcp-Method"]
        return [ -32020, "Header mismatch" ]
      end

      if name_error = name_header_error(message["method"], params)
        return name_error
      end

      if param_error = parameter_headers_error(message["method"], params)
        return param_error
      end

      unless metadata["io.modelcontextprotocol/clientCapabilities"].is_a?(Hash)
        [ -32602, "Client capabilities must be an object" ]
      end
    end

    def valid_modern_id?(message)
      if message["method"].start_with?("notifications/") && !message.key?("id")
        true
      else
        message["id"].is_a?(String) || message["id"].is_a?(Numeric)
      end
    end

    def name_header_error(method, params)
      if name_key = NAMED_METHODS[method]
        expected_name = params[name_key]
        if !expected_name.is_a?(String) || expected_name.blank? || decoded_header_value(request.headers["Mcp-Name"]) != expected_name
          [ -32020, "Header mismatch: Mcp-Name" ]
        end
      elsif request.headers["Mcp-Name"].present? && decoded_header_value(request.headers["Mcp-Name"]).nil?
        [ -32020, "Header mismatch: Mcp-Name" ]
      end
    end

    def parameter_headers_error(method, params)
      return unless method == "tools/call" && params["name"].is_a?(String)

      header_params = Mcp::Toolbox.header_parameters_for(params["name"])
      return if header_params.empty?

      arguments = params["arguments"]
      return unless arguments.is_a?(Hash)

      header_params.each do |spec|
        header_name = spec[:header]
        raw_header = request.headers[header_name]
        body_value = extract_parameter_value(arguments, spec[:path])

        if body_value.nil?
          return [ -32020, "Header mismatch: #{header_name}" ] if raw_header.present?
        else
          decoded = decoded_header_value(raw_header)
          unless !decoded.nil? && header_value_matches?(decoded, body_value, spec[:type])
            return [ -32020, "Header mismatch: #{header_name}" ]
          end
        end
      end

      nil
    end

    def extract_parameter_value(arguments, path)
      path.reduce(arguments) do |current, key|
        break nil unless current.is_a?(Hash) && current.key?(key)

        current[key]
      end
    end

    def header_value_matches?(header_value, body_value, type)
      case type.to_s
      when "integer"
        return false unless body_value.is_a?(Integer) || (body_value.is_a?(Float) && body_value == body_value.to_i)

        Integer(header_value, 10) == body_value.to_i
      when "boolean"
        (body_value == true && header_value == "true") || (body_value == false && header_value == "false")
      else
        body_value.is_a?(String) && header_value == body_value
      end
    rescue ArgumentError
      false
    end

    def valid_header_chars?(value)
      value.is_a?(String) && value.match?(/\A[\x20-\x7e\t]*\z/) && value == value.strip
    end

    def decoded_header_value(raw_value)
      return nil unless raw_value.is_a?(String) && valid_header_chars?(raw_value)

      if raw_value.start_with?("=?base64?") && raw_value.end_with?("?=")
        decoded = Base64.strict_decode64(raw_value.delete_prefix("=?base64?").delete_suffix("?=")).force_encoding(Encoding::UTF_8)
        decoded if decoded.valid_encoding?
      else
        raw_value
      end
    rescue ArgumentError
      nil
    end

    def validate_origin
      head :forbidden if request.headers["Origin"].present? && request.headers["Origin"] != request.base_url
    end

    def json_rpc_id(message)
      id = message["id"] if message.is_a?(Hash)
      id if id.is_a?(String) || id.is_a?(Numeric)
    end
end
