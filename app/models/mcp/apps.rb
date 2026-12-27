class Mcp::Apps
  EXTENSION_ID = "io.modelcontextprotocol/ui"
  MIME_TYPE = "text/html;profile=mcp-app"
  BOARD_APP_URI = "ui://fizzy/board-app"
  UI_TOOLS = %w[ board_show card_list card_show ].freeze

  LAUNCH_URI = "ui://fizzy/workspace"
  UI_RESOURCE_META = {
    "openai/ui" => { availableDisplayModes: %w[ inline fullscreen ], preferredDisplayMode: "inline" },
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
  SCRIPTS = %w[ dom.js rich_text.js integration.js views.js board_app.js ].freeze

  # The sandbox can't load anything, so the widget carries the parts of Fizzy it draws with.
  FIZZY_STYLESHEETS = %w[
    _global reset base buttons avatars blank-slates drag_and_drop golden-effect steps cards card-columns
  ].freeze
  FIZZY_ICONS = %w[
    add arrow-left attachment board caret-down check check-circle close collapse comment expand golden-ticket lock maximize refresh search share
  ].freeze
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

    def origin
      uri = URI.parse(ENV.fetch("BASE_URL", ""))
      if uri.is_a?(URI::HTTPS) && uri.host && !uri.userinfo && !uri.query && !uri.fragment && [ "", "/" ].include?(uri.path)
        uri.origin
      end
    rescue URI::InvalidURIError
      nil
    end

    def server_extension_capability
      {
        EXTENSION_ID => { mimeTypes: [ MIME_TYPE ] },
        "openai/mentions" => { searchTool: "fizzy_mentions", searchHint: "boards and cards" },
        "openai/settings" => { readTool: "fizzy_preferences", updateTool: "fizzy_preferences_update" }
      }
    end

    def tool_meta(tool_name)
      if tool_name.in?(UI_TOOLS)
        { resourceUri: BOARD_APP_URI, visibility: [ "model", "app" ] }
      end
    end

    def resource_definitions
      [ BOARD_APP_URI, LAUNCH_URI ].map do |uri|
        {
          uri: uri,
          name: "Fizzy Board & Card View",
          description: "Interactive Fizzy board and card viewer with safe column movement and checklist step completion",
          mimeType: MIME_TYPE,
          _meta: UI_RESOURCE_META
        }
      end
    end

    def read(uri)
      if [ BOARD_APP_URI, LAUNCH_URI ].include?(uri)
        {
          contents: [
            {
              uri: uri,
              mimeType: MIME_TYPE,
              text: board_app_html,
              _meta: uri == LAUNCH_URI ? UI_RESOURCE_META.deep_merge("openai/ui" => { preferredDisplayMode: "fullscreen" }) : UI_RESOURCE_META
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
      # The widget cannot fetch the two decorations from the Rails asset pipeline.
      def candy_factory_styles
        Rails.root.join("app/assets/stylesheets/candy-factory.css").read.gsub(/url\("(candy-[\w-]+\.svg)(#running)?"\)/) do
          file, fragment = Regexp.last_match.captures
          svg = Rails.root.join("app/assets/images", file).read
          %(url("data:image/svg+xml;base64,#{Base64.strict_encode64(svg)}#{fragment}"))
        end
      end

      def build_board_app_html
        css = [ fizzy_styles, fizzy_icons, read_asset("board_app.css") ].join("\n").gsub("</style", "<\\/style")
        js = SCRIPTS.map { |file| read_asset(file) }.join("\n;").gsub("</script", "<\\/script")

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
          #{candy_factory_styles.gsub("</style", "<\\/style")}
            </style>
          </head>
          <body>
            <div id="app" class="fizzy-app" data-view="loading" data-avatar-colors="#{User::Avatar::AVATAR_COLORS.join(" ")}">
              <div class="fizzy-empty">Connecting to Fizzy…</div>
            </div>
            <script>
          #{js}
          ;#{Rails.root.join("app/javascript/lib/candy_factory.js").read.gsub("</script", "<\\/script")}
            </script>
          </body>
          </html>
        HTML
      end

      def fizzy_styles
        FIZZY_STYLESHEETS.map { |name| app_asset("stylesheets/#{name}.css") }.join("\n").gsub(%r{/\*.*?\*/}m, "").gsub(/^\s*\n/, "")
      end

      def fizzy_icons
        FIZZY_ICONS.map do |name|
          %(.icon--#{name} { --svg: url("data:image/svg+xml;base64,#{Base64.strict_encode64(app_asset("images/#{name}.svg"))}"); })
        end.join("\n")
      end

      def app_asset(path)
        Rails.root.join("app/assets", path).read
      end

      def read_asset(filename)
        ASSETS_DIR.join(filename).read
      end
  end
end
