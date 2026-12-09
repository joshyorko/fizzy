class Mcp::Apps
  EXTENSION_ID = "io.modelcontextprotocol/ui"
  MIME_TYPE = "text/html;profile=mcp-app"
  BOARD_APP_URI = "ui://fizzy/board-app"
  UI_TOOLS = %w[ board_show card_list card_show ].freeze

  UI_RESOURCE_META = {
    ui: {
      csp: {
        connectDomains: [],
        resourceDomains: [],
        frameDomains: [],
        baseUriDomains: []
      },
      prefersBorder: true
    }
  }.freeze

  ASSETS_DIR = Rails.root.join("app/assets/mcp_apps")
  INLINE_CSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none';"

  class << self
    def ui_uri?(uri)
      uri.is_a?(String) && uri.start_with?("ui://")
    end

    def supported_by?(client_capabilities)
      return false unless client_capabilities.is_a?(Hash)

      extensions = client_capabilities["extensions"] || client_capabilities[:extensions]
      return false unless extensions.is_a?(Hash)

      ui_extension = extensions[EXTENSION_ID]
      return false unless ui_extension.is_a?(Hash)

      mime_types = ui_extension["mimeTypes"] || ui_extension[:mimeTypes]
      mime_types.is_a?(Array) && mime_types.include?(MIME_TYPE)
    end

    def server_extension_capability
      { EXTENSION_ID => { mimeTypes: [ MIME_TYPE ] } }
    end

    def tool_meta(tool_name)
      if tool_name.in?(UI_TOOLS)
        { resourceUri: BOARD_APP_URI, visibility: [ "model", "app" ] }
      end
    end

    def resource_definitions
      [
        {
          uri: BOARD_APP_URI,
          name: "Fizzy Board & Card View",
          description: "Interactive Fizzy board and card viewer with safe column movement and checklist step completion",
          mimeType: MIME_TYPE,
          _meta: UI_RESOURCE_META
        }
      ]
    end

    def read(uri)
      if uri == BOARD_APP_URI
        {
          contents: [
            {
              uri: BOARD_APP_URI,
              mimeType: MIME_TYPE,
              text: board_app_html,
              _meta: UI_RESOURCE_META
            }
          ]
        }
      else
        raise Mcp::Resources::Error.new("Resource not found", code: -32004)
      end
    end

    def board_app_html
      if Rails.application.config.enable_reloading
        build_board_app_html
      else
        @board_app_html ||= build_board_app_html
      end
    end

    private
      def build_board_app_html
        css = read_asset("board_app.css").gsub("</style", "<\\/style")
        js = read_asset("board_app.js").gsub("</script", "<\\/script")

        <<~HTML
          <!DOCTYPE html>
          <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="#{INLINE_CSP}">
            <title>Fizzy</title>
            <style>
          #{css}
            </style>
          </head>
          <body>
            <div id="app" class="fizzy-app" data-view="loading">
              <div class="fizzy-empty">Connecting to Fizzy…</div>
            </div>
            <script>
          #{js}
            </script>
          </body>
          </html>
        HTML
      end

      def read_asset(filename)
        ASSETS_DIR.join(filename).read
      end
  end
end
