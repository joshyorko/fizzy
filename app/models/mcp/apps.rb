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

  # Not under app/assets, where the layout's stylesheet_link_tag :app would load the widget's CSS into Fizzy itself.
  ASSETS_DIR = Rails.root.join("lib/mcp_apps")
  SCRIPTS = %w[ dom.js rich_text.js integration.js card_pages.js webmcp.js card_controls.js review.js views.js board_app.js ].freeze

  # The sandbox can't load anything, so the widget carries the parts of Fizzy it draws with. They stay in the
  # order the app links them, because its own rules rely on that.
  FIZZY_STYLESHEETS = %w[
    _global attachments avatars base blank-slates bubble buttons card-columns card-perma cards comments dividers
    drag_and_drop golden-effect inputs lexxy reset steps utilities
  ].freeze
  LEXXY_STYLESHEETS = %w[ lexxy-variables lexxy-content ].freeze
  FIZZY_ICONS = %w[
    add arrow-left arrow-right attachment board caret-down check check-circle close collapse comment expand golden-ticket
    lock maximize refresh refresh--meta search share tag-outline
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
      def build_board_app_html
        css = [ stylesheet(*FIZZY_STYLESHEETS), "@layer base {", stylesheet(*LEXXY_STYLESHEETS), "}", fizzy_icons, read_asset("board_app.css"), stylesheet("candy-factory") ].join("\n").gsub("</style", "<\\/style")
        scripts = SCRIPTS.map { |file| read_asset(file) }
        scripts << Rails.root.join("app/javascript/lib/candy_factory.js").read
        js = scripts.join("\n;").gsub("</script", "<\\/script")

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
            <div id="app" class="fizzy-app" data-view="loading" data-avatar-colors="#{User::Avatar::AVATAR_COLORS.join(" ")}">
              <div class="fizzy-empty">Connecting to Fizzy…</div>
            </div>
            <script>
          #{js}
            </script>
          </body>
          </html>
        HTML
      end

      def stylesheet(*names)
        # Propshaft returns bytes. Treat the joined stylesheet as text before mixing in UTF-8 assets.
        names.map { |name| app_asset("#{name}.css") }.join("\n").force_encoding(Encoding::UTF_8)
          .gsub(%r{/\*.*?\*/}m, "").gsub(/^@import .*$/, "").gsub(/^\s+/, "")
          .gsub(/url\("([\w-]+\.svg)(#[\w-]+)?\s*"\)/) do
            file, fragment = Regexp.last_match.captures
            %(url("#{image_data(file)}#{fragment}"))
          end
      end

      def fizzy_icons
        icons = FIZZY_ICONS.map { |name| %(.icon--#{name} { --svg: url("#{image_data("#{name}.svg")}"); }) }
        [ *icons, %(.fz-boost { background-image: url("#{image_data("boost-color.svg")}"); }) ].join("\n")
      end

      def image_data(filename)
        "data:image/svg+xml;base64,#{Base64.strict_encode64(app_asset(filename))}"
      end

      def app_asset(filename)
        Rails.application.assets.load_path.find(filename).content
      end

      def read_asset(filename)
        ASSETS_DIR.join(filename).read
      end
  end
end
