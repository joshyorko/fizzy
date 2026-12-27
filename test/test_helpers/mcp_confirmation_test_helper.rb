module McpConfirmationTestHelper
  def confirmed_rpc(name, **arguments)
    arguments = { account_id: @account.external_account_id.to_s }.merge(arguments)
    required = mcp_confirmation_request(name, arguments)
    assert_equal "input_required", required.dig("result", "resultType")

    retry_mcp_confirmation(name, arguments, required.dig("result", "requestState"), action: "accept")
  end

  def mcp_confirmation_request(name, arguments)
    mcp_confirmation_post("tools/call", name: name, arguments: arguments)
  end

  def retry_mcp_confirmation(name, arguments, state, action: "accept")
    mcp_confirmation_post("tools/call", name: name, arguments: arguments,
      requestState: state, inputResponses: {
        confirmation: { action: action, content: action == "accept" ? { confirmed: true } : {} }
      })
  end

  private
    def mcp_confirmation_post(method, protocol_version: "2026-07-28",
      client_capabilities: { elicitation: { form: {} } }, **params)
      body = {
        jsonrpc: "2.0", id: 1, method: method,
        params: params.merge(_meta: {
          "io.modelcontextprotocol/protocolVersion" => protocol_version,
          "io.modelcontextprotocol/clientCapabilities" => client_capabilities
        })
      }
      headers = {
        "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json, text/event-stream",
        "Authorization" => "Bearer #{@token}", "MCP-Protocol-Version" => protocol_version,
        "Mcp-Method" => method, "Mcp-Name" => params[:name]
      }.compact

      untenanted { post mcp_path, params: body.to_json, headers: headers }
      response.parsed_body
    end
end
