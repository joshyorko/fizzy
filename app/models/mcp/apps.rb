class Mcp::Apps
  EXTENSION_ID = "io.modelcontextprotocol/ui"
  MIME_TYPE = "text/html;profile=mcp-app"
  BOARD_VIEW_URI = "ui://fizzy/board-view.html"
  BOARD_VIEW_PATH = Rails.root.join("app/views/mcp/apps/board_view.html")

  UI_LINKED_TOOLS = {
    "board_view" => BOARD_VIEW_URI,
    "card_show" => BOARD_VIEW_URI
  }.freeze

  class << self
    def capability
      {
        EXTENSION_ID => {
          mimeTypes: [ MIME_TYPE ]
        }
      }
    end

    def client_supports_ui?(capabilities)
      capabilities.is_a?(Hash) &&
        Array(capabilities.dig("extensions", EXTENSION_ID, "mimeTypes")).include?(MIME_TYPE)
    end

    def tool_meta_for(name)
      if uri = UI_LINKED_TOOLS[name]
        {
          ui: {
            resourceUri: uri,
            visibility: %w[ model app ]
          },
          "ui/resourceUri" => uri
        }
      end
    end

    def resource_meta
      {
        ui: {
          csp: {
            connectDomains: [],
            resourceDomains: [],
            frameDomains: [],
            baseUriDomains: []
          },
          prefersBorder: true
        }
      }
    end

    def resources
      [
        {
          uri: BOARD_VIEW_URI,
          name: "Fizzy Board & Card View",
          description: "Interactive Fizzy kanban board and card view with real workflow and system columns (Maybe?, Not Now, Done).",
          mimeType: MIME_TYPE,
          _meta: resource_meta
        }
      ]
    end

    def ui_uri?(uri)
      uri.to_s.start_with?("ui://")
    end

    def read(uri)
      if uri.to_s == BOARD_VIEW_URI
        {
          contents: [
            {
              uri: BOARD_VIEW_URI,
              mimeType: MIME_TYPE,
              text: board_view_html,
              _meta: resource_meta
            }
          ]
        }
      else
        raise Mcp::Resources::Error.new("Resource not found", code: -32004)
      end
    end

    private
      def board_view_html
        @board_view_html ||= BOARD_VIEW_PATH.read(encoding: Encoding::UTF_8).freeze
      end
  end
end
