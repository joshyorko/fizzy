require "test_helper"
require_relative "../test_helpers/mcp_confirmation_test_helper"

class McpWorkflowsControllerTest < ActionDispatch::IntegrationTest
  include McpConfirmationTestHelper
  FILE_URL = "https://files.oaiusercontent.com/sample?sig=private-canary"
  PUBLIC_IP = "93.184.215.14"

  setup do
    @token = fixture_access_token(:davids_api_token)
    @board = boards(:writebook)
    @card = cards(:logo)
    @account = @board.account
    WebMock.disable_net_connect!
  end

  teardown do
    WebMock.allow_net_connect!
  end

  test "catalog keeps the file schema and write gates in sync" do
    Mcp::ReviewSubscription.stubs(:enabled?).returns(true)
    tools = Mcp::Toolbox.tool_definitions(include_ui: true)
    assert_equal tools.size, tools.pluck(:name).uniq.size
    assert_equal Mcp::Toolbox::WRITE_TOOLS.sort, tools.reject { it.dig(:annotations, :readOnlyHint) }.pluck(:name).sort
    upload = tools.find { it[:name] == "attachment_create" }
    assert_equal [ "file" ], upload.dig(:_meta, "openai/fileParams")
    file = upload.dig(:inputSchema, :properties, :file)
    assert_equal %w[ download_url file_id ], file[:required]
    assert_equal %i[ download_url file_id file_name mime_type ], file[:properties].keys.sort
    assert file[:properties].values.all? { it[:type] == "string" }

    @token = fixture_access_token(:jasons_api_token)
    Mcp::Toolbox::WRITE_TOOLS.each do |name|
      assert_equal true, rpc(name).dig("result", "isError"), name
    end
  end

  test "parity catalog scopes reactions, tags, notifications, preferences and confirmed lifecycle writes" do
    tools = Mcp::Toolbox.tool_definitions
    assert_includes tools.pluck(:name), "notification_mark_all_read"
    assert_equal true, tools.find { it[:name] == "card_delete" }.dig(:annotations, :destructiveHint)
    assert_equal true, tools.find { it[:name] == "board_publish" }.dig(:annotations, :destructiveHint)

    reaction = call_tool("reaction_create", card_id: @card.id, content: "👍").fetch("reaction")
    assert_includes call_tool("reaction_list", card_id: @card.id).fetch("reactions"), reaction
    confirmed_rpc("reaction_delete", card_id: @card.id, reaction_id: reaction.fetch("id"))
    assert_not_includes call_tool("reaction_list", card_id: @card.id).fetch("reactions"), reaction

    tag = call_tool("tag_create", card_id: @card.id, title: "#mcp parity").fetch("tag")
    assert_equal(-32004, confirmed_rpc("tag_update", tag_id: tag.fetch("id"), title: "Denied").dig("error", "code"))
    @token = identities(:kevin).access_tokens.create!(description: "Synthetic admin", permission: "write").raw_token
    renamed = confirmed_rpc("tag_update", tag_id: tag.fetch("id"), title: "mcp parity checked").dig("result", "structuredContent", "tag")
    assert_equal "mcp parity checked", renamed.fetch("title")
    assert_equal(-32004, confirmed_rpc("tag_delete", tag_id: tag.fetch("id")).dig("error", "code"))

    @token = fixture_access_token(:davids_api_token)
    preferences = call_tool("user_preferences_update", timezone_name: "America/New_York", bundle_email_frequency: "weekly")
    assert_equal "America/New_York", preferences.fetch("timezone_name")
    assert_equal "weekly", preferences.fetch("bundle_email_frequency")

    card_id = call_tool("card_create", board_id: @board.id, title: "Confirmed deletion fixture").dig("card", "id")
    step_id = call_tool("step_create", card_id: card_id, content: "Delete only after confirmation").dig("step", "id")
    confirmed_rpc("step_delete", card_id: card_id, step_id: step_id)
    assert_empty call_tool("step_list", card_id: card_id).fetch("steps")
    confirmed_rpc("card_delete", card_id: card_id)
    assert_not Card.exists?(card_id)
  end

  test "board publication and access mutations require board administration and explicit confirmation" do
    assert_equal true, confirmed_rpc("board_publish", board_id: @board.id).dig("result", "structuredContent", "published")
    assert_equal false, confirmed_rpc("board_unpublish", board_id: @board.id).dig("result", "structuredContent", "published")

    member = users(:kevin)
    confirmed_rpc("board_access_update", board_id: @board.id, user_id: member.id, access: "grant")
    assert @board.users.exists?(member.id)
  end

  test "native parity additions stay scoped and use server confirmation metadata" do
    assert Mcp::Toolbox.confirmation_required?("card_delete", "card_id" => @card.id)
    assert Mcp::Toolbox.confirmation_required?("board_create", "all_access" => true)
    assert Mcp::Toolbox.confirmation_required?("board_create", "all_access" => "true")
    assert_error(-32602, "board_create", name: "String boolean", all_access: "true")
    assert_not Mcp::Toolbox.confirmation_required?("board_update", "name" => "Safe rename")
    assert Mcp::Toolbox.confirmation_required?("board_update", "public_description" => "<p>Public</p>")
    assert Mcp::Toolbox.confirmation_required?("card_move_to_board", "card_id" => @card.id, "board_id" => boards(:private).id)

    column = @board.columns.sorted.first
    assert_equal column.id, call_tool("column_show", board_id: @board.id, column_id: column.id).dig("column", "id")
    assert_equal column.id, call_tool("column_reorder", board_id: @board.id, column_id: column.id, direction: "right").dig("column", "id")
    assert_error(-32602, "card_read_state", card_id: @card.id, read: "wrong")
    assert_equal false, call_tool("card_read_state", card_id: @card.id, read: false).fetch("read")
    board = confirmed_rpc("board_update", board_id: @board.id, public_description: "<p>Public board copy</p>").dig("result", "structuredContent", "board")
    assert_includes board.fetch("public_description"), "Public board copy"
    assert_equal true, call_tool("user_profile_show").dig("user", "avatar") == users(:david).avatar.attached?
    assert_equal "Synthetic profile", call_tool("user_profile_update", name: "Synthetic profile").dig("user", "name")
    assert_kind_of Integer, call_tool("notification_tray").fetch("unread_count")

    step = call_tool("step_create", card_id: @card.id, content: "Read me").fetch("step")
    assert_equal step.fetch("id"), call_tool("step_show", card_id: @card.id, step_id: step.fetch("id")).dig("step", "id")
    comment = call_tool("comment_create", card_id: @card.id, body: "Read me").fetch("comment")
    assert_equal comment.fetch("id"), call_tool("comment_show", card_id: @card.id, comment_id: comment.fetch("id")).dig("comment", "id")

    draft = Current.with(account: @account, user: users(:david)) do
      @board.cards.create!(creator: users(:david), title: "Synthetic draft", status: "drafted")
    end
    published = confirmed_rpc("card_publish", card_id: draft.id).dig("result", "structuredContent", "card")
    assert_equal draft.id, published.fetch("id")
    assert draft.reload.published?

    tag = call_tool("tag_create", card_id: @card.id, title: "temporary").fetch("tag")
    assert_equal false, call_tool("card_tag_remove", card_id: @card.id, tag_id: tag.fetch("id")).fetch("tagged")
    @card.close(user: users(:david))
    assert_not_equal "Done", call_tool("card_reopen", card_id: @card.id).dig("card", "status")

    upload = call_tool("attachment_create", board_id: @board.id, filename: "tiny.jpg", content_type: "image/jpeg",
      content_base64: Base64.strict_encode64(File.binread(Rails.root.join("test/fixtures/files/moon.jpg"))))
    confirmed_rpc("card_image_assign", card_id: @card.id, image_signed_id: upload.fetch("signed_id"))
    assert_equal true, call_tool("card_show", card_id: @card.id).dig("card", "image")
    assert_includes call_tool("attachment_list", card_id: @card.id).fetch("attachments").pluck("filename"), "tiny.jpg"
    confirmed_rpc("card_image_remove", card_id: @card.id)
  end

  test "upload and render a real native file on a card and a comment" do
    bytes = "A real file for Fizzy"
    upload = call_tool("attachment_create", board_id: @board.id, filename: "proof.txt", content_type: "text/plain",
      content_base64: Base64.strict_encode64(bytes), caption: "Review <this>", sha256: Digest::SHA256.hexdigest(bytes))
    blob = ActiveStorage::Blob.find_signed!(upload.fetch("signed_id"))
    assert_equal bytes, blob.download
    assert_equal @account, blob.account
    assert_equal blob.attachable_sgid, upload["attachable_sgid"]
    embed = upload.fetch("embed")
    assert_includes embed, "action-text-attachment"
    assert_not_includes embed, "<this>"

    card_id = call_tool("card_create", board_id: @board.id, title: "Files", description: "<p>Before</p>#{embed}").dig("card", "id")
    card = @board.cards.find(card_id)
    assert_equal [ blob ], card.description.embeds.blobs.to_a
    assert_includes call_tool("card_show", card_id: card_id).dig("card", "description_html"), "proof.txt"
    html = call_tool("fetch", id: card_id).fetch("html")
    assert_includes html, "Review &lt;this&gt;"
    assert_includes html, "#{@account.slug}/rails/active_storage"
    comment = call_tool("comment_create", card_id: card_id, body: embed).fetch("comment")
    assert_equal [ blob ], card.comments.find(comment["id"]).body.embeds.blobs.to_a
    assert_includes call_tool("comment_list", card_id: card_id).dig("comments", 0, "body_html"), "proof.txt"
    assert_includes call_tool("comment_update", card_id: card_id, comment_id: comment["id"], body: "<p>Changed</p>#{embed}").dig("comment", "body"), "Changed"
  end

  test "rich text writes reject a stale card after a board change" do
    destination = call_tool("board_create", name: "Destination").fetch("board")
    card_id = call_tool("card_create", board_id: @board.id, title: "Original").dig("card", "id")
    comment_id = call_tool("comment_create", card_id: card_id, body: "Original comment").dig("comment", "id")
    upload = call_tool("attachment_create", board_id: @board.id, filename: "pending.txt", content_base64: "YQ==")
    embed = upload.fetch("embed")
    blob = ActiveStorage::Blob.find_signed!(upload.fetch("signed_id"))

    # Model the initial lookup and the move as separate snapshots, without timing sleeps.
    stale = @board.cards.find(card_id)
    confirmed_rpc("card_move_to_board", card_id: card_id, board_id: destination.fetch("id"))
    Mcp::Toolbox.any_instance.stubs(:find_card_for_user).returns(stale)

    assert_no_difference [ "Comment.count", "ActiveStorage::Attachment.count" ] do
      assert_error(-32004, "card_update", card_id: card_id, title: "Changed", description: embed)
      assert_error(-32004, "comment_create", card_id: card_id, body: embed)
      assert_error(-32004, "comment_update", card_id: card_id, comment_id: comment_id, body: embed)
    end
    assert_empty blob.attachments.reload
    assert_equal "Original", stale.reload.title
    assert_equal "Original comment", stale.comments.find(comment_id).body.to_plain_text
  end

  test "an attachment saved before a board move stays with the card" do
    destination = call_tool("board_create", name: "Destination").fetch("board")
    upload = call_tool("attachment_create", board_id: @board.id, filename: "saved.txt", content_base64: "YQ==")
    call_tool("card_update", card_id: @card.id, description: upload.fetch("embed"))
    confirmed_rpc("card_move_to_board", card_id: @card.id, board_id: destination.fetch("id"))

    assert_equal destination.fetch("id"), @card.reload.board_id
    assert_equal [ ActiveStorage::Blob.find_signed!(upload.fetch("signed_id")) ], @card.description.embeds.blobs.to_a
  end

  test "ChatGPT file renders a native image and sensitive inputs stay out of logs and responses" do
    bytes = file_fixture("moon.jpg").binread
    stub_dns_resolution(PUBLIC_IP)
    Net::HTTP.any_instance.expects(:ipaddr=).with(PUBLIC_IP)
    stub_request(:get, FILE_URL).with(headers: { "Accept-Encoding" => "identity" }).to_return(body: bytes)
    log = StringIO.new
    sink = ActiveSupport::Logger.new(log, level: :debug)
    Rails.logger.broadcast_to(sink)
    begin
      upload = call_tool("attachment_create", board_id: @board.id, file: {
        download_url: FILE_URL, file_id: "file-canary", file_name: "moon.jpg", mime_type: "image/jpeg"
      })
      assert_equal bytes.bytesize, upload["byte_size"]
      assert_equal "image/jpeg", upload["content_type"]
      assert_not_includes upload.to_json, "private-canary"
      call_tool("attachment_create", board_id: @board.id, content_base64: Base64.strict_encode64("canary bytes"))
      untenanted do
        post mcp_path, params: '{"download_url":"private-canary",',
          headers: { "Authorization" => "Bearer #{@token}", "CONTENT_TYPE" => "application/json" }
      end
      assert_equal(-32700, response.parsed_body.dig("error", "code"))
    ensure
      Rails.logger.stop_broadcasting_to(sink)
    end
    assert_includes log.string, "McpController#create"
    [ "private-canary", "file-canary", Base64.strict_encode64("canary bytes") ].each { |secret| assert_not_includes log.string, secret }
    html = call_tool("card_update", card_id: @card.id, description: upload["embed"]).dig("card", "description_html")
    assert_includes html, "<img"
    assert_includes html, "moon.jpg"
    fragment = Nokogiri::HTML.fragment(html)
    assert fragment.at_css("img")["src"].start_with?("#{@account.slug}/rails/active_storage/")
    assert fragment.at_css("a.attachment__link")["href"].start_with?("#{@account.slug}/rails/active_storage/")

    result = rpc("card_show", card_id: @card.id).fetch("result")
    preview = result.dig("_meta", "fizzy/previews", 0, "src")
    assert_equal "data:image/jpeg;base64,#{Base64.strict_encode64(bytes)}", preview
    assert_not_includes result.except("_meta").to_json, "data:image/jpeg"
    assert_equal bytes, @card.reload.description.embeds.first.download
  end

  test "pending uploads are restricted to the uploader and destination, even before embedding" do
    upload = call_tool("attachment_create", board_id: @board.id, content_base64: "YQ==")
    blob = ActiveStorage::Blob.find_signed!(upload.fetch("signed_id"))
    assert blob.accessible_to?(users(:david))
    assert_not blob.accessible_to?(users(:kevin))
    board = call_tool("board_create", name: "Another board").fetch("board")
    assert_error(-32602, "card_create", board_id: board["id"], title: "Wrong board", description: upload["embed"])
    @token = identities(:kevin).access_tokens.create!(description: "Other user", permission: "write").raw_token
    assert_error(-32602, "card_update", card_id: @card.id, description: upload["embed"])
    accesses(:writebook_david).destroy!
    assert_not blob.accessible_to?(users(:david))
  end

  test "ChatGPT file with only required fields" do
    stub_dns_resolution(PUBLIC_IP)
    stub_request(:get, FILE_URL).to_return(body: "plain")
    upload = call_tool("attachment_create", board_id: @board.id, file: { file_id: "f", download_url: FILE_URL })
    assert_equal "attachment", upload["filename"]
    assert_equal "plain", ActiveStorage::Blob.find_signed!(upload["signed_id"]).download
  end

  test "exactly ten megabytes round trip through the transport and storage" do
    bytes = "x" * 10.megabytes
    upload = call_tool("attachment_create", board_id: @board.id, filename: "limit.txt", content_base64: Base64.strict_encode64(bytes))
    assert_equal bytes.bytesize, upload["byte_size"]
    assert_equal Digest::SHA256.hexdigest(bytes), Digest::SHA256.hexdigest(ActiveStorage::Blob.find_signed!(upload["signed_id"]).download)
  end

  test "reject invalid or oversized input before persisting a blob" do
    file = { file_id: "f", download_url: FILE_URL }
    assert_no_difference "ActiveStorage::Blob.count" do
      [ {}, { content_base64: "%%%" }, { content_base64: "" }, { content_base64: "YQ==", sha256: "0" * 64 },
        { content_base64: "YQ==", file: file }, { file: file.except(:file_id) }, { file: file.except(:download_url) },
        { file: file.merge(file_name: 123) }, { file: "bad" }, { content_base64: "YQ==", filename: "../bad" } ].each do |args|
        assert_error(-32602, "attachment_create", board_id: @board.id, **args)
      end
      # One byte over can still have the same encoded length as the limit.
      assert_raises(Mcp::Toolbox::Error) do
        Mcp::Upload.new("content_base64" => Base64.strict_encode64("x" * (10.megabytes + 1))).create(@board, users(:david))
      end
    end
  end

  test "reject untrusted hosts, mixed DNS answers, redirects, compression and oversized streams" do
    assert_no_difference "ActiveStorage::Blob.count" do
      %w[ http://files.oaiusercontent.com/a https://files.oaiusercontent.com:8443/a https://evil@files.oaiusercontent.com/a
          https://files.oaiusercontent.com.evil.test/a https://127.0.0.1/a ].each do |url|
        assert_error(-32602, "attachment_create", board_id: @board.id, file: { file_id: "f", download_url: url })
      end
      stub_dns_resolution(PUBLIC_IP, "169.254.169.254")
      assert_error(-32602, "attachment_create", board_id: @board.id, file: { file_id: "f", download_url: FILE_URL })
      stub_dns_resolution(PUBLIC_IP)
      stub_request(:get, FILE_URL).to_return(
        { status: 302, headers: { location: "https://evil.test" } },
        { headers: { "Content-Encoding" => "gzip" } },
        { headers: { "Content-Length" => "99999999" } },
        { body: "12345" })
      3.times do
        error = assert_error(-32602, "attachment_create", board_id: @board.id, file: { file_id: "f", download_url: FILE_URL })
        assert_not_includes error.to_json, "private-canary"
      end
      assert_raises(Mcp::Toolbox::Error) { Mcp::FileDownload.new(FILE_URL, limit: 4).read }
    end
  end

  test "board authorization precedes downloads and prevents smuggling HTML across accounts or boards" do
    [ boards(:private), boards(:miltons_wish_list) ].each do |board|
      assert_error(-32004, "attachment_create", board_id: board.id, file: { file_id: "f", download_url: FILE_URL })
      blob = Current.with(account: board.account, user: board.creator) do
        ActiveStorage::Blob.create_and_upload!(io: StringIO.new("hidden"), filename: "hidden.txt")
      end
      embed = %(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>)
      if board == boards(:private)
        Current.with(account: board.account, user: board.creator) do
          board.cards.create!(title: "Secret", description: embed, status: "published")
        end
      end
      assert_no_difference [ "Card.count", "Comment.count", "ActiveStorage::Attachment.count" ] do
        assert_error(-32602, "card_create", board_id: @board.id, title: "Attack", description: embed)
        assert_error(-32602, "card_update", card_id: @card.id, description: embed)
        assert_error(-32602, "comment_create", card_id: @card.id, body: embed)
        assert_error(-32602, "comment_update", card_id: cards(:layout).id, comment_id: comments(:layout_overflowing_david).id, body: embed)
      end
    end
  end

  test "create private board, inspect members, create column and move across boards" do
    board = call_tool("board_create", name: "Review").fetch("board")
    assert_equal false, board["all_access"]
    accesses = call_tool("board_access_list", board_id: board["id"]).fetch("accesses")
    assert_equal [ users(:david).id ], accesses.map { it.dig("user", "id") }
    column = call_tool("column_create", board_id: board["id"], name: "Review", color: "Aqua").fetch("column")
    assert_equal "Review", column["name"]
    assert_equal(-32004, confirmed_rpc("card_move_to_board", board_id: boards(:private).id, card_id: @card.id).dig("error", "code"))
    assert_equal @board, @card.reload.board
    moved = confirmed_rpc("card_move_to_board", board_id: board["id"], card_id: @card.id).dig("result", "structuredContent", "card")
    assert_equal board["id"], moved.dig("board", "id")
    assert_nil moved["column"]
    call_tool("move_card", card_id: @card.id, column_id: column["id"])
    assert_equal column["id"], @card.reload.column_id
    assert_equal board["id"], events(:logo_published).reload.board_id
  end

  test "watches and pins are personal, checklist reads are ordered and edits are owned" do
    assert_error(-32004, "comment_update", card_id: @card.id, comment_id: comments(:logo_agreement_jz).id, body: "No")
    assert_error(-32004, "comment_update", card_id: @card.id, comment_id: comments(:layout_overflowing_david).id, body: "No")
    [ true, false, false ].each do |state|
      assert_equal state, call_tool("card_watch", card_id: @card.id, watching: state)["watching"]
      assert_equal state, call_tool("card_pin", card_id: @card.id, pinned: state)["pinned"]
      assert_equal state, call_tool("pin_list").fetch("cards").pluck("id").include?(@card.id)
    end
    call_tool("step_create", card_id: @card.id, content: "Review")
    assert_equal "Review", call_tool("step_list", card_id: @card.id).fetch("steps").last["content"]
  end

  test "activity is accessible, filtered and paginated" do
    filters = { board_id: @board.id, creator_id: users(:david).id, limit: 1 }
    first = call_tool("activity_list", **filters)
    assert_equal 2, first["next_page"]
    next_event = call_tool("activity_list", **filters, page: 2).fetch("activities").sole
    assert_not_equal first["activities"].sole["id"], next_event["id"]
    assert_equal filters[:creator_id], next_event.dig("creator", "id")
    assert_equal filters[:board_id], next_event.dig("board", "id")
    Current.with(account: @account, user: users(:kevin)) do
      boards(:private).cards.create!(title: "Hidden", status: "published")
    end
    assert_not_includes call_tool("activity_list").fetch("activities").pluck("title"), "Hidden"
    assert_error(-32004, "activity_list", board_id: boards(:private).id)
    assert_error(-32004, "board_access_list", board_id: boards(:private).id)
    assert_error(-32004, "column_create", board_id: boards(:private).id, name: "No")
  end

  test "card history combines with the existing board, column, tag, query and pagination filters" do
    call_tool("card_update", card_id: @card.id, tag_titles: [ "history" ])
    @card.reload.update_column(:last_active_at, 3.days.ago)
    filters = { board_id: @board.id, column_id: @card.column_id, creator_id: @card.creator_id, query: "logo",
      tag: "history", stale_before: 2.days.ago.iso8601, created_after: 8.days.ago.iso8601, created_before: 6.days.ago.iso8601, limit: 1 }
    assert_equal [ @card.id ], call_tool("card_list", **filters).fetch("cards").pluck("id")
    assert_empty call_tool("card_list", **filters, stale_before: 4.days.ago.iso8601).fetch("cards")
    assert_empty call_tool("card_list", **filters, creation: "today").fetch("cards")
    call_tool("move_card", card_id: @card.id, target: "done")
    closed = { closer_id: users(:david).id, closure: "today", closed_after: 1.hour.ago.iso8601, closed_before: 1.hour.from_now.iso8601 }
    assert_includes call_tool("card_list", **closed).fetch("cards").pluck("id"), @card.id
    assert_not_includes call_tool("card_list", **closed, closer_id: users(:jz).id).fetch("cards").pluck("id"), @card.id
    assert_error(-32602, "card_list", creation: "sometimes")
    assert_error(-32602, "card_list", closed_before: "tomorrow")
    assert_error(-32602, "card_list", created_after: 1.day.from_now.iso8601, created_before: Time.current.iso8601)
  end

  test "private membership replacement validates every member and requires a confirmed request" do
    board = @account.boards.find(call_tool("board_create", name: "Synthetic membership").dig("board", "id"))
    participants = [ users(:david).id, users(:kevin).id ]
    assert_error(-32602, "board_update", board_id: board.id, user_ids: participants, confirmed: true)
    denied = confirmed_rpc("board_update", board_id: board.id, user_ids: participants + [ users(:mike).id ])
    assert_equal(-32602, denied.dig("error", "code"))
    assert_equal [ users(:david).id ], board.user_ids
    assert_nil confirmed_rpc("board_update", board_id: board.id, user_ids: participants)["error"]
    assert_equal participants.sort, board.reload.user_ids.sort
    assert_equal "access_only", call_tool("board_involvement", board_id: board.id, involvement: "access_only")["involvement"]
    assert_nil confirmed_rpc("board_delete", board_id: board.id)["error"]
    assert_not Board.exists?(board.id)
  end

  test "image assignment rejects another board's pending upload and malformed identifiers" do
    board = call_tool("board_create", name: "Different board").fetch("board")
    upload = call_tool("attachment_create", board_id: board["id"], filename: "moon.jpg",
      content_base64: Base64.strict_encode64(file_fixture("moon.jpg").binread))
    [ upload.fetch("signed_id"), "invalid" ].each do |signed_id|
      result = confirmed_rpc("card_image_assign", card_id: @card.id, image_signed_id: signed_id)
      assert_equal(-32602, result.dig("error", "code"))
    end
  end

  test "card list requires every requested tag" do
    both = call_tool("card_create", board_id: @board.id, title: "Both", tag_titles: %w[ red blue ]).fetch("card")
    %w[ red blue ].each do |tag|
      call_tool("card_create", board_id: @board.id, title: tag, tag_titles: [ tag ])
    end

    tags = @board.cards.find(both["id"]).tag_ids
    assert_equal 2, tags.size
    assert_equal [ both["id"] ], call_tool("card_list", board_ids: [ @board.id ], tag_ids: tags).fetch("cards").pluck("id")
    assert_empty call_tool("card_list", board_ids: [ @board.id ], tag_ids: []).fetch("cards")
  end

  test "combined card and activity filters stay inside board access" do
    card = call_tool("card_create", board_id: @board.id, title: "Matching synthetic card", tag_titles: [ "filters" ]).fetch("card")
    tags = @board.cards.find(card["id"]).tag_ids
    filters = { board_ids: [ @board.id, boards(:private).id ], card_ids: [ card["id"] ], tag_ids: tags,
      creator_ids: [ users(:david).id ], assignment_status: "unassigned", terms: [ "Matching" ] }
    assert_equal [ card["id"] ], call_tool("card_list", **filters).fetch("cards").pluck("id")
    assert_empty call_tool("card_list", **filters, board_ids: [ boards(:private).id ]).fetch("cards")
    assert_empty call_tool("activity_list", board_ids: [ boards(:private).id ]).fetch("activities")
    assert_error(-32602, "card_list", assignment_status: "unknown")
    assert_error(-32602, "card_list", tag_ids: [ nil ])
  end

  private
    def rpc(name, **arguments)
      params = { name: name, arguments: { account_id: @account.id }.merge(arguments) }
      untenanted do
        post mcp_path, params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: params },
          headers: { "Authorization" => "Bearer #{@token}" }, as: :json
      end
      assert_response :success
      response.parsed_body
    end

    def call_tool(name, **arguments)
      result = rpc(name, **arguments)
      assert_nil result["error"], result["error"].inspect
      result.fetch("result").fetch("structuredContent")
    end

    def assert_error(code, name, **arguments)
      result = rpc(name, **arguments)
      assert_equal code, result.dig("error", "code"), name
      result.fetch("error")
    end
end
