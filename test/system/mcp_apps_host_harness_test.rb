require "application_system_test_case"
require "net/http"
require "socket"
require_relative "../test_helpers/mcp_review_test_helper"

class McpAppsHostHarnessTest < ApplicationSystemTestCase
  include McpReviewTestHelper

  setup do
    @write_token = fixture_access_token(:davids_api_token)
    @read_token = identities(:david).access_tokens.create!(description: "David read-only", permission: "read").raw_token
    @account_id = accounts(:"37s").external_account_id.to_s
    @board = boards(:writebook)
    @card = cards(:logo)
  end

  teardown do
    stop_host_server
  end

  test "card show decodes an attached image in the sandbox without a storage session" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg", content_type: "image/jpeg")
      @card.update!(description: %(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>))
    end

    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      assert_selector "img.fizzy-preview[alt='moon.jpg']" do |image|
        image.evaluate_script("this.complete && this.naturalWidth > 0")
      end
    end
  end

  test "editing keeps everything the editor can't show and uploads a new file" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg", content_type: "image/jpeg")
      @card.update!(description: <<~HTML.squish)
        <p>Keep this <mark style="background-color: var(--highlight-bg-1);">highlight</mark></p>
        <pre data-language="ruby">puts 1</pre>
        <table><tbody><tr><th><p>Berth</p></th></tr><tr><td><p>North</p></td></tr></tbody></table>
        <p>Ask <action-text-attachment sgid="#{users(:jz).attachable_sgid}" content-type="application/vnd.actiontext.mention"></action-text-attachment></p>
        <action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>
      HTML
    end

    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      find("button[aria-label='Fullscreen']").click
      assert_selector ".fz-overlay .fizzy-richtext table", text: "North"
      assert_no_selector ".fizzy-editor", visible: :all
      click_button "Edit"

      editor = find("[role='textbox'][aria-label='Edit card description']")
      assert_selector ".fz-chip", text: "moon.jpg"
      assert_no_match(/action-text-attachment|sgid|active_storage/, editor.evaluate_script("this.innerHTML"))
      editor.send_keys([ :control, :home ], "Edited. ")
      click_button "Save changes"
      assert_text "Saved"

      click_button "Edit"
      find("input[type='file']", visible: :all).set(file_fixture("moon.jpg").to_s)
      assert_text "Attachment ready"
      assert_selector ".fz-chip img", minimum: 1 do |image|
        image.evaluate_script("this.complete && this.naturalWidth > 0")
      end
      click_button "Save changes"
      assert_text "Saved"
    end

    html = @card.reload.description.body.to_html
    assert_equal 2, @card.description.embeds.blobs.count
    assert_includes html, "Edited. Keep this"
    assert_includes html, %(<mark style="background-color: var(--highlight-bg-1);">highlight</mark>)
    assert_includes html, %(<pre data-language="ruby">)
    assert_includes html, "<table><tbody><tr><th><p>Berth</p></th></tr><tr><td><p>North</p></td></tr></tbody></table>"
    assert_includes html, users(:jz).attachable_sgid
  end

  test "typing over the whole description keeps its files and writes paragraphs" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg", content_type: "image/jpeg")
      @card.update!(description: %(<p>Old text</p><action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>))
    end

    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      click_button "Edit"
      find("[aria-label='Edit card title']").set("Renamed in the widget")
      editor = find("[aria-label='Edit card description']")
      editor.click
      editor.send_keys([ :control, "a" ], "One", :enter, "Two")
      click_button "Save changes"
      assert_selector ".fizzy-detail__title", text: "Renamed in the widget"
    end

    assert_equal "Renamed in the widget", @card.reload.title
    assert_equal 1, @card.description.embeds.blobs.count
    assert_includes @card.description.body.to_html, "<p>One</p><p>Two</p>"
  end

  test "ChatGPT globals can supply the initial card without a tool result notification" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    within_frame("mcp-app-frame") do
      page.execute_script(<<~JS)
        window.openai = { toolOutput: { card: { id: "sample", title: "Initial widget output", number: 568 }, text: "" } };
        window.dispatchEvent(new CustomEvent("openai:set_globals"));
      JS
      assert_selector ".fizzy-detail__title", text: "Initial widget output"
    end
  end

  test "sandboxed mcp app completes handshake, sanitizes card html, completes step, moves card, and toggles fullscreen" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      @card.update!(
        description: <<~HTML
          <p>Check <a href="https://example.com/docs">docs</a> and <a href="javascript:alert(1)">bad link</a>.</p>
          <script>window.__xssExecuted = true;</script>
          <img src="x" onerror="window.__xssExecuted = true">
        HTML
      )
      @step = @card.steps.create!(content: "Verify MCP App step toggle")
    end

    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      assert_text @board.name
      assert_text @card.title
      assert_no_selector ".fz-composer"
      click_button "Open board"

      # Filter cards and select our card
      find("input[aria-label='Filter cards']").click.send_keys(@card.title)
      assert_selector ".fizzy-card-item", count: 1
      find(".fizzy-card-item", text: @card.title).click

      assert_selector ".fizzy-detail__title", text: @card.title
      assert_selector "a[href='https://example.com/docs'][rel='noopener noreferrer'][target='_blank']", text: "docs"
      assert_no_selector ".fizzy-richtext script", visible: :all
      assert_no_selector ".fizzy-richtext img", visible: :all
      assert_no_selector ".fizzy-richtext a[href^='javascript:']", visible: :all
      assert_nil page.evaluate_script("window.__xssExecuted")

      # Complete checklist step via live /mcp tools/call through host bridge
      checkbox = find("input[type='checkbox'][data-step-id='#{@step.id}']")
      assert_not checkbox.checked?
      checkbox.click

      assert_selector "[aria-busy='false'] input[type='checkbox'][data-step-id='#{@step.id}']:checked"

      find(".fz-overlay .btn--back").click
      assert_no_selector ".fz-overlay"
      assert_selector ".fizzy-lane .fizzy-card-item[data-card-id='#{@card.id}']"
      page.execute_script(<<~JS, @card.id)
        const cardId = arguments[0];
        const card = document.querySelector(`.fizzy-card-item[data-card-id="${cardId}"]`);
        const source = card.closest(".fizzy-lane");
        const lane = Array.from(document.querySelectorAll(".fizzy-lane")).find((candidate) => candidate !== source);
        const transfer = new DataTransfer();
        transfer.setData("text/fizzy-card-id", cardId);
        card.dispatchEvent(new DragEvent("dragstart", { bubbles: true, dataTransfer: transfer }));
        lane.dispatchEvent(new DragEvent("drop", { bubbles: true, dataTransfer: transfer }));
      JS
      assert_text "Moved ##{@card.number} to"

      # Move card to Done via live /mcp tools/call through host bridge
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      within(".card__stages") { click_button "Done" }
      assert_text "Moved ##{@card.number} to Done"
      assert_selector ".card__closed", text: /done/i
      find(".fz-overlay .btn--back").click

      assert_selector "button[aria-label='Exit fullscreen']"
      find("input[aria-label='Filter cards']").set("")
      click_button "Add a card"
      find("[aria-label='New card title']").set("Widget inline card")
      find("[aria-label='New card description']").send_keys("Created from the <fullscreen> widget")
      find(".fz-composer").click_button "Add card"
      assert_text "Added #"
      assert_selector ".cards--maybe .fizzy-card-item", text: "Widget inline card"
    end

    assert_equal "Created from the <fullscreen> widget", @board.cards.find_by!(title: "Widget inline card").description.to_plain_text
    assert @step.reload.completed?
    assert @card.reload.closed?

    # Verify protocol lifecycle messages recorded by host
    events = page.evaluate_script("window.__hostLog")
    assert_includes events, "ui/initialize"
    assert_includes events, "ui/notifications/initialized"
    assert_includes events, "ui/notifications/size-changed"
    assert_includes events, "tools/call:card_list"
    assert_includes events, "tools/call:card_show"
    assert_includes events, "tools/call:step_update"
    assert_includes events, "tools/call:move_card"
    assert_includes events, "ui/request-display-mode:fullscreen"

    # Untrusted non-parent message is ignored (sibling spoof cannot overwrite card view)
    page.execute_script(<<~JS)
      const spoof = document.createElement("iframe");
      spoof.sandbox = "allow-scripts";
      spoof.srcdoc = `<script>
        window.parent.frames[0].postMessage({
          jsonrpc: "2.0",
          method: "ui/notifications/tool-result",
          params: { structuredContent: { card: { id: "spoof", number: 999, title: "SPOOFED CARD", status: "Done" } } }
        }, "*");
      <\\/script>`;
      document.body.appendChild(spoof);
    JS

    within_frame("mcp-app-frame") do
      assert_no_text "SPOOFED CARD"
      assert_text @board.name
    end
  end

  test "read-only token renders read-only ux and hides fullscreen when host only supports inline" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      @step = @card.steps.create!(content: "Read only checklist item")
    end

    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)

    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-detail__title", text: @card.title
      assert_text "Read-only"
      assert_no_selector "button[aria-label='Fullscreen']"
      assert_no_button "Edit"
      assert_no_selector ".fz-controls"
      assert_selector ".card__stages button:disabled", minimum: 3
      assert_no_selector ".card__stages button:enabled"
      assert find("input[type='checkbox'][data-step-id='#{@step.id}']").disabled?
      assert_no_selector "[draggable=true], .fizzy-file-input, .fizzy-editor", visible: :all
    end
  end

  test "chat stays compact and every width fits without sideways page scrolling" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script(<<~JS, @board.id)
      const board = { id: arguments[0], name: "Test board" };
      const cards = Array.from({ length: 8 }, (_, i) => ({ id: String(i), number: 100 + i, title: "Sample " + i, status: "Done", board }));
      window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/tool-result",
        params: { structuredContent: { cards }, _meta: { "fizzy/capabilities": { write: true } } } }, "*");
    JS
    within_frame("mcp-app-frame") do
      assert_selector ".fz-result", count: 5
      assert_selector "fizzy-factory[data-count] button", text: "8"
      click_button "Show 3 more"
      assert_selector ".fz-result", count: 8
      click_button "Open board"
      assert_selector ".cards--closed.is-expanded .fizzy-card-item", count: 8
      assert_selector ".cards--on-deck.is-collapsed", text: /not now/i
    end
    [ 360, 768, 1250, 1560 ].each do |width|
      page.execute_script("window.__appFrame.style.width = arguments[0] + 'px'", width)
      within_frame("mcp-app-frame") do
        assert_selector ".fizzy-kanban" do |board|
          board.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
        end
      end
    end
  end

  test "cards carry what Fizzy's own previews show and the open card keeps its cover, stamp and comments" do
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      @card.image.attach(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "cover.jpg", content_type: "image/jpeg")
      @card.comments.create!(creator: users(:kevin), body: "<p>Seen on a phone too</p>")
    end

    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script("window.__appFrame.style.width = '1250px'")
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      click_button "Open board"
      within(".fizzy-card-item[data-card-id='#{@card.id}']") do
        assert_selector ".card__board-name", text: /#{@board.name}/i, visible: :all
        assert_selector ".card__meta-text--author", text: /#{@card.creator.familiar_name}/i
        assert_selector ".card__comments", text: @card.comments.by_user.count.to_s
        find(".fz-opener").click
      end
      assert_selector ".fz-overlay .card__background img" do |image|
        image.evaluate_script("this.complete && this.naturalWidth > 0")
      end
      assert_selector ".comment__body", text: "Seen on a phone too"
      find("body").send_keys("d")
      assert_selector ".card__closed", text: /done.*by #{users(:david).familiar_name}/im
      find("body").send_keys(:escape)
      assert_no_selector ".fz-overlay"
    end
  end

  test "failed optimistic move rolls back and a new account context clears previous cards" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script("window.__appFrame.style.width = '1250px'")
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      click_button "Open board"
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      assert_selector "[aria-busy='false'] .card__stages button:enabled", minimum: 3
    end
    page.execute_script("window.__failToolName = 'move_card'")
    within_frame("mcp-app-frame") do
      source_column_id = @card.column_id
      within(".card__stages") { click_button "Done" }
      assert_text "Synthetic move failure"
      find(".fz-overlay .btn--back").click
      assert_equal source_column_id, find(".fizzy-card-item[data-card-id='#{@card.id}']").ancestor(".fizzy-lane")["data-column-id"]
    end

    page.execute_script(<<~JS)
      window.__appFrame.contentWindow.postMessage({
        jsonrpc: "2.0",
        method: "ui/notifications/tool-input",
        params: { arguments: { account_id: "synthetic-other-account" } }
      }, "*");
    JS
    within_frame("mcp-app-frame") do
      assert_no_selector ".fizzy-card-item[data-card-id='#{@card.id}']"
      assert_no_text @card.title
    end
  end

  test "concurrent edits keep the local draft and show the other operator's saved text" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      click_button "Edit"
      find("[aria-label='Edit card title']").set("My draft")
      Current.with(user: users(:kevin)) { @card.update!(title: "Their title", description: "Their explanation") }
      click_button "Save changes"
      assert_selector ".fz-conflict", text: "Their title"
      assert_selector ".fz-conflict", text: "Their explanation"
      assert_equal "My draft", find("[aria-label='Edit card title']").value
      assert_equal "Their title", @card.reload.title
      click_button "Save my edits"
      assert_text "Saved"
    end
    assert_equal "My draft", @card.reload.title
    assert_equal "Their explanation", @card.description.to_plain_text
  end

  test "undo keeps a newer move made by another operator" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      within(".card__stages") { click_button "Done" }
      assert_text "Moved ##{@card.number} to Done"
      Current.with(user: users(:kevin)) { @card.reload.triage_into(columns(:writebook_in_progress)) }
      click_button "Undo"
      assert_text "This card changed"
      assert_selector ".card__column-name--current", text: /in progress/i
    end
    assert_equal columns(:writebook_in_progress), @card.reload.active_workflow_column
  end

  test "a lost response on create can be retried without duplicating the card" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    page.execute_script("window.__interruptAfter = 'card_create'")
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      click_button "Add a card"
      find("[aria-label='New card title']").set("Interrupted create")
      click_button "Add card"
      assert_text "No reply from Fizzy"
      assert_equal 1, @board.cards.where(title: "Interrupted create").count
      click_button "Add card"
      assert_text "Added #"
      assert_selector ".fizzy-card-item", text: "Interrupted create", count: 1
    end
    assert_equal 1, @board.cards.where(title: "Interrupted create").count
  end

  test "a fresh host restores its selected references before accepting another card" do
    second_card = cards(:layout)
    initial_context = {
      "openai/modelContext" => { "content" => [ model_card_reference(@card).merge("text" => "Old title"), model_card_reference(cards(:radio), account_id: accounts(:initech).external_account_id) ] }
    }
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ], initial_context: initial_context)
    push_board_show_to_host(board_id: @board.id)
    assert_selector "iframe[data-context-count='1']"
    assert_includes page.evaluate_script("window.__actions.at(-1).params.content[0].text"), @card.title

    within_frame("mcp-app-frame") do
      click_button "Add ##{second_card.number} to chat"
      assert_text "2 cards in this chat"
      click_button "Ask about them"
    end

    outgoing = page.evaluate_script("window.__actions.filter(action => action.method === 'ui/update-model-context').at(-1).params.content")
    assert_equal [ @card.id, second_card.id ].sort, outgoing.filter_map { |block| block.dig("_meta", "fizzy/card") }.sort
    assert_equal 1, outgoing.count { |block| block.dig("_meta", "fizzy/card") == @card.id }
    assert_not_includes outgoing.filter_map { |block| block.dig("_meta", "fizzy/card") }, cards(:radio).id
  end

  test "a remount withdraws inaccessible references before another user gesture" do
    context = { "openai/modelContext" => { "updateId" => "old", "content" => [ model_card_reference(cards(:radio)) ] } }
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ], initial_context: context)
    push_board_show_to_host(board_id: @board.id)
    assert_selector "iframe[data-context-count='0']"
    within_frame("mcp-app-frame") do
      assert_text @card.title
      assert_no_selector ".fz-tray"
    end
    assert_equal 1, page.evaluate_script("window.__actions.length")
  end

  test "sharing an image survives a remount and respects removal by the host" do
    Current.with(user: users(:david)) do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file_fixture("moon.jpg").binread), filename: "moon.jpg", content_type: "image/jpeg")
      @card.update!(description: %(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>))
    end
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      click_button "Share in chat"
      click_button "Add to chat"
      assert_button "In this chat"
    end
    remount_with_selection
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      assert_text "1 card in this chat"
      click_button "Add ##{cards(:layout).number} to chat"
      assert_text "2 cards in this chat"
    end
    assert_equal %w[ text text image ], page.evaluate_script("window.__actions.at(-1).params.content.map(block => block.type)")
    page.execute_script('window.__sendHostContext({ "openai/modelContext": null })')
    within_frame("mcp-app-frame") do
      assert_no_selector ".fz-tray"
      click_button "Add ##{cards(:layout).number} to chat"
      assert_text "1 card in this chat"
    end
    assert_equal %w[ text ], page.evaluate_script("window.__actions.at(-1).params.content.map(block => block.type)")
  end

  test "refocusing a revoked board withdraws its cards from the widget and composer" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      click_button "Add ##{@card.number} to chat"
      assert_text "1 card in this chat"
    end
    accesses(:writebook_david).destroy!
    advance_host_clock_and_refocus
    within_frame("mcp-app-frame") do
      assert_text "This list is no longer available"
      assert_no_selector ".fizzy-card-item, .fz-tray"
      assert_no_text @board.name
    end
    assert_equal 0, page.evaluate_script("window.__actions.at(-1).params.content.length")
  end

  test "selected card summaries reflect acknowledged moves edits and checklist updates" do
    second_card = cards(:layout)
    @step = @card.steps.create!(content: "Finish the public checklist")
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      click_button "Add ##{@card.number} to chat"
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      within(".card__stages") { click_button "Done" }
      assert_text "Moved ##{@card.number} to Done"
      click_button "Edit"
      find("[aria-label='Edit card title']").set("Updated widget title")
      click_button "Save changes"
      assert_text "Saved"
      checkbox = find("input[type='checkbox'][data-step-id='#{@step.id}']")
      checkbox.click
      assert_selector "[aria-busy='false'] input[type='checkbox'][data-step-id='#{@step.id}']:checked"
      find(".btn--back").click
      click_button "Add ##{second_card.number} to chat"
      click_button "Ask about them"
    end

    outgoing = page.evaluate_script("window.__actions.filter(action => action.method === 'ui/update-model-context').at(-1).params.content")
    reference = outgoing.find { |block| block.dig("_meta", "fizzy/card") == @card.id }
    assert_includes reference.fetch("text"), "Updated widget title · Done"
    assert_not_includes reference.fetch("text"), "Finish the public checklist"
  end

  test "refresh preserves the scoped card list filters and page size" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    arguments = {
      "account_id" => @board.account_id,
      "board_id" => @board.id,
      "column_id" => columns(:writebook_triage).id,
      "tag" => "web",
      "query" => "logo",
      "sorted_by" => "newest",
      "limit" => 12,
      "page" => 1
    }
    push_card_list_to_host(arguments: arguments)

    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-card-item", count: 1
      click_button "Refresh"
      assert_selector ".fizzy-card-item"
    end

    refresh = page.evaluate_script("window.__mcpCalls.filter(call => call.name === 'card_list').at(-1).arguments")
    assert_equal arguments.except("page"), refresh.except("page")
    assert_equal 1, refresh["page"]
  end

  test "focus reconciliation removes a card that left the complete filtered result" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    second_card = cards(:layout)
    push_card_list_to_host(arguments: {
      "account_id" => @account_id,
      "board_id" => @board.id,
      "column_id" => columns(:writebook_triage).id,
      "limit" => 50,
      "page" => 1
    })
    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-card-item[data-card-id='#{@card.id}']"
      assert_selector ".fizzy-card-item[data-card-id='#{second_card.id}']"
    end

    Current.with(account: accounts(:"37s"), user: users(:david)) do
      @card.update!(column: columns(:writebook_in_progress))
    end
    advance_host_clock_and_refocus

    within_frame("mcp-app-frame") do
      assert_no_selector ".fizzy-card-item[data-card-id='#{@card.id}']"
      assert_selector ".fizzy-card-item[data-card-id='#{second_card.id}']"
    end
  end

  test "an empty or multi-board list refreshes without adopting the previous board" do
    other = Board.create!(name: "Another board", creator: users(:david))
    Current.with(user: users(:david)) { other.cards.create!(title: "From another board", status: "published") }
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    scope = { "account_id" => @board.account_id, "board_ids" => [ @board.id, other.id ], "limit" => 10 }
    push_card_list_to_host(arguments: scope)
    within_frame("mcp-app-frame") do
      assert_text "From another board"
      assert_text @card.title
      click_button "Refresh"
      assert_selector "[aria-busy='false'] .fizzy-card-item", text: "From another board"
    end
    assert_equal scope.merge("page" => 1), page.evaluate_script("window.__mcpCalls.at(-1).arguments")
    empty = scope.merge("tag" => "no-match")
    push_card_list_to_host(arguments: empty)
    within_frame("mcp-app-frame") do
      assert_text "No cards yet"
      click_button "Refresh"
      assert_selector "[aria-busy='false']", text: "No cards yet"
      assert_no_selector ".fizzy-card-item"
    end
    assert_equal empty.merge("page" => 1), page.evaluate_script("window.__mcpCalls.at(-1).arguments")
  end

  test "compact refresh reconciles each loaded page in order and opens full detail on demand" do
    @card.steps.create!(content: "Only in detail")
    @card.update!(description: "Full body on request")
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ])
    filters = { "account_id" => @board.account_id, "board_id" => @board.id, "projection" => "compact", "limit" => 2 }
    push_card_list_to_host(arguments: filters)
    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-card-item", count: 2
      click_button "Load more cards"
      assert_selector ".fizzy-card-item", count: 4
      Current.with(user: users(:kevin)) { @card.update!(title: "Changed after loading two pages") }
      advance_clock
      assert_selector ".fizzy-card-item:first-child", text: "Changed after loading two pages"
      expected = @board.cards.published.latest.limit(4).pluck(:id)
      assert_equal expected, all(".fizzy-card-item", count: 4).map { it["data-card-id"] }
      assert_no_text "Full body on request"
      assert_no_text "Only in detail"
    end
    assert_equal [ 1, 2 ], page.evaluate_script("window.__mcpCalls.filter(call => call.arguments.known?.length === 2).map(call => call.arguments.page)")
    assert_not_includes page.evaluate_script("window.__hostLog"), "tools/call:card_show"
    within_frame("mcp-app-frame") do
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      assert_text "Full body on request"
      assert_text "Only in detail"
      assert_button "Show comments"
    end
  end

  test "incomplete compact delta falls back once to an authorized complete page" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    push_card_list_to_host(arguments: { "account_id" => @board.account_id, "board_id" => @board.id, "projection" => "compact" })
    within_frame("mcp-app-frame") { assert_text @card.title }
    Current.with(user: users(:kevin)) { @card.update!(title: "Recovered by the full page") }
    page.execute_script("window.__dropChangedRows = true")
    advance_host_clock_and_refocus
    within_frame("mcp-app-frame") { assert_text "Recovered by the full page" }
    assert_equal [ true, false ], page.evaluate_script("window.__mcpCalls.map(call => !!call.arguments.known)")
  end

  test "refresh reconciles edited and removed comments across loaded pages while keeping a draft" do
    card = cards(:buy_domain)
    comments = Current.with(user: users(:kevin)) do
      26.times.map { |i| card.comments.create!(body: "History row #{i}.", created_at: (60 - i).minutes.ago) }
    end
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: card.id)
    within_frame("mcp-app-frame") do
      click_button "Show comments"
      click_button "Load more comments"
      assert_text "History row 25."
      click_button "Edit"
      find("[aria-label='Edit card title']").set("Not saved")
      Current.with(user: users(:kevin)) do
        comments.first.update!(body: "Revised first row")
        comments.second.destroy!
        card.comments.create!(body: "New final row")
      end
      click_button "Refresh"
      assert_text "New final row"
      assert_text "Revised first row"
      assert_no_text "History row 1."
      assert_selector ".comment__body", text: "History row 25.", count: 1
      assert_equal "Not saved", find("[aria-label='Edit card title']").value
    end
  end

  test "refocus shows a second operator comment without dropping the open card" do
    @card = cards(:buy_domain)
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      assert_selector ".fizzy-detail__title", text: @card.title
      click_button "Show comments"
      assert_text "No comments yet."
    end

    Current.with(account: accounts(:"37s"), user: users(:kevin)) do
      @card.comments.create!(creator: users(:kevin), body: "Second operator left a decision note")
    end
    advance_host_clock_and_refocus

    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-detail__title", text: @card.title
      assert_text "Second operator left a decision note"
    end
  end

  test "search continuation uses its own cursor and makes the fifty first result reachable" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ])
    Current.with(account: accounts(:"37s"), user: users(:david)) do
      51.times do |index|
        @board.cards.create!(title: "Synthetic search result #{index + 1}", creator: users(:david), status: "published", column: columns(:writebook_triage))
      end
    end
    push_card_list_to_host(arguments: { "account_id" => @account_id, "board_id" => @board.id, "limit" => 50, "page" => 1 })

    within_frame("mcp-app-frame") do
      click_button "Open board"
      find("input[aria-label='Filter cards']").set("Synthetic search result")
      click_button "Search the whole board"
      assert_button "Search more results"
      click_button "Search more results"
      assert_selector ".fizzy-card-item", count: 51, visible: :all
      assert_equal 51, all(".fizzy-card-item", visible: :all).map { it["data-card-id"] }.uniq.size
      assert_no_button "Search more results"
      find("input[aria-label='Filter cards']").set("")
      assert_button "Load more cards"
      assert_selector ".fizzy-card-item", count: 50, visible: :all
    end

    calls = page.evaluate_script("window.__mcpCalls.filter(call => call.name === 'card_list').map(call => call.arguments)")
    assert_equal 2, calls.last["page"]
    assert_equal "Synthetic search result", calls.last["query"]
    assert_equal 50, calls.last["limit"]
    assert_equal 51, @board.cards.where("title LIKE ?", "Synthetic search result %").count
  end

  test "two-card selection and host clearing remain available during an in-flight update" do
    second_card = cards(:layout)
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      click_button "Add ##{@card.number} to chat"
      assert_text "1 card in this chat"
    end
    page.execute_script("window.__holdContextUpdates = true")
    within_frame("mcp-app-frame") do
      click_button "Add ##{second_card.number} to chat"
    end
    page.evaluate_async_script("window.__waitForHeldContextUpdate().then(arguments[0])")
    page.execute_script(<<~JS)
      window.__holdContextUpdates = false;
      window.__sendHostContext({ "openai/modelContext": null });
      window.__releaseContextUpdates();
    JS

    within_frame("mcp-app-frame") do
      assert_no_text "cards in this chat"
      assert_no_button "Clear selection"
      assert_no_selector ".fz-tray"
    end
  end

  test "the host accepts two selected cards and clears the selection" do
    second_card = cards(:layout)
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      click_button "Add ##{@card.number} to chat"
      click_button "Add ##{second_card.number} to chat"
      assert_text "2 cards in this chat"
      click_button "Clear selection"
      assert_no_selector ".fz-tray"
    end

    clear = page.evaluate_script("window.__actions.filter(action => action.method === 'ui/update-model-context').at(-1)")
    assert_empty clear.dig("params", "content")
  end

  test "Android sized launch, model context removal and reviewable drafts use the negotiated bridge" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script(<<~JS)
      window.__appFrame.style.width = "360px";
      window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/host-context-changed",
        params: { platform: "mobile", theme: "dark", safeAreaInsets: { top: 20 } } }, "*");
      window.__callMcp("tools/call", { name: "fizzy_launch", arguments: {} }).then(rpc =>
        window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/tool-result", params: rpc.result }, "*"));
    JS
    within_frame("mcp-app-frame") do
      # With one account and one board there is nothing to choose, so the board opens by itself.
      assert_text @card.title
      click_button "Switch board"
      find(".fizzy-picker").click_button @board.name
      assert_text @card.title
      find("button[aria-label='Add ##{@card.number} to chat']").click
      assert_text "1 card in this chat"
      find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
      click_button "Break into steps"
      assert_selector "textarea[aria-label='Review draft']"
      click_button "Draft in new chat"
      assert_no_selector "textarea[aria-label='Review draft']"
    end
    context, draft = page.evaluate_script("window.__actions")
    assert_includes context.dig("params", "content", 0, "text"), "fizzy://accounts/#{@board.account_id}/cards/#{@card.id}"
    assert_includes context.dig("params", "content", 0, "text"), @card.id
    assert_includes context.dig("params", "content", 0, "_meta", "openai/group", "title"), @board.name
    assert_includes context.dig("params", "content", 0, "_meta", "openai/description"), @card.board_column_name
    refute_match(/description_html|signed_id|data:image/, context.to_json)
    assert_equal({ "target" => "new", "send" => false }, draft.dig("params", "_meta", "openai/message"))
    page.execute_script(<<~JS)
      window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/host-context-changed",
        params: { "openai/modelContext": null } }, "*");
    JS
    within_frame("mcp-app-frame") do
      assert_button "Add to chat"
      find(".btn--back").click
      assert_no_button "Clear selection"
    end
  end

  test "filtered review keeps two attached cards current across remount, completion and a second operator's reply" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    filters = { account_id: @board.account_id, board_id: @board.id, column_id: @card.column_id, tag: "web", limit: 2 }
    other = cards(:layout)
    push_card_list_to_host(arguments: filters)
    within_frame("mcp-app-frame") do
      click_button "Add ##{@card.number} to chat"
      click_button "Add ##{other.number} to chat"
      assert_text "2 cards in this chat"
    end
    remount_with_selection
    push_card_list_to_host(arguments: filters)
    within_frame("mcp-app-frame") do
      assert_text "2 cards in this chat"
      find(".fz-result[data-card-id='#{@card.id}'] .fz-opener").click
      within(".card__stages") { click_button "Done" }
      assert_text "Moved ##{@card.number} to Done"
      find(".btn--back").click
      assert_selector ".fz-result", count: 1, text: other.title
      click_button "Ask about them"
      find("[aria-label='Review draft']").set("Which of these still needs a decision?")
      click_button "Draft in this chat"
      assert_no_selector "[aria-label='Review draft']"
    end
    attached = page.evaluate_script("window.__actions.filter(item => item.method === 'ui/update-model-context').at(-1).params.content")
    assert_equal 2, attached.length
    assert_includes attached.find { it.dig("_meta", "fizzy/card") == @card.id }.fetch("text"), " · Done"
    assert_includes attached.find { it.dig("_meta", "fizzy/card") == other.id }.fetch("text"), " · #{other.board_column_name}"
    assert_equal false, page.evaluate_script("window.__actions.find(item => item.method === 'ui/message').params._meta['openai/message'].send")
    within_frame("mcp-app-frame") do
      find(".fz-result .fz-opener").click
      find("[aria-label='Fullscreen']").click
      assert_selector ".comment__body", minimum: 1
      click_button "Reply"
      find("[aria-label='Reply to ##{other.number}']").send_keys("Unsent decision")
      top = page.evaluate_script("document.querySelector('.fz-overlay').scrollTop = 96")
      Current.with(user: users(:kevin)) { other.comments.create!(body: "One more detail for review") }
      advance_clock
      assert_selector ".comment__body", text: "One more detail for review"
      assert_equal top, page.evaluate_script("document.querySelector('.fz-overlay').scrollTop")
      assert_selector ".fz-controls .fizzy-editor", text: "Unsent decision"
      find(".fz-overlay .btn--back").click
      assert_selector ".fizzy-card-item", count: 1, text: other.title, visible: :all
      assert_text "2 cards in this chat"
    end
    assert_equal @card.column_id, page.evaluate_script("window.__mcpCalls.at(-1).arguments.column_id")
    assert_equal "web", page.evaluate_script("window.__mcpCalls.at(-1).arguments.tag")
  end

  test "a direct pending card offers all three review actions without visiting the queue" do
    with_pending_review do
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ],
        initial_context: { platform: "mobile", "openai/occludingRects" => [ { x: 8, y: 510, width: 340, height: 120 } ] })
      page.execute_script("window.__appFrame.style.width = '360px'")
      push_card_show_to_host(card_id: @card.id)
      within_frame("mcp-app-frame") do
        assert_card_review_actions
        click_button "Reply"
        find("[aria-label='Reply to ##{@card.number}']").send_keys("Unsent reply")
        click_button "Fullscreen"
        assert_selector ".fz-overlay"
        assert_card_review_actions
        within(".fz-card-review") { click_button "Review", exact: true }
        assert_selector "textarea[aria-label='Outcome']:focus"
        assert_text "Private receipt"
        click_button "Record review and leave open"
        assert_text "Enter the outcome"
        find("[aria-label='Outcome']").set("Checked the proof")
        find("[aria-label='Remaining blocker']").set("Waiting on approval")
        click_button "Record review and leave open"
        assert_selector ".fz-receipt", text: "Checked the proof"
        assert_text "Waiting on approval"
        assert_no_selector ".fz-card-review button"
        assert_selector ".fz-controls .fizzy-editor", text: "Unsent reply"
      end
      assert_not_includes page.evaluate_script("window.__hostLog"), "tools/call:review_queue"
      assert_empty page.evaluate_script("window.__actions")
      assert @card.reload.open?
      assert_equal columns(:writebook_review), @card.column
    end
  end

  test "hand back from a wide board card updates the board and records one receipt after a lost response" do
    with_pending_review do |subscription|
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
      page.execute_script("window.__appFrame.style.width = '1120px'; window.__interruptAfter = 'review_record'")
      push_board_show_to_host(board_id: @board.id)
      within_frame("mcp-app-frame") do
        find(".fizzy-card-item[data-card-id='#{@card.id}'] .fz-opener").click
        assert_card_review_actions
        click_button "Fullscreen"
        assert_selector ".fz-overlay"
        assert_card_review_actions
        click_button "Hand back"
        find("[aria-label='Outcome']").set("Please revise")
        click_button "Move to In progress"
        assert_text "Timed out"
        click_button "Move to In progress"
        assert_selector ".fz-receipt", text: "Please revise"
        assert_selector ".fz-overlay .card__column-name--current", text: /in progress/i
        find(".fz-overlay .btn--back").click
        click_button "Review queue"
        assert_text "No pending reviews."
        click_button "Receipts"
        assert_selector ".fz-receipt", count: 1, text: "Please revise"
      end
      assert_equal "hand_back", subscription.items.reviewed.sole.action
      assert_equal columns(:writebook_in_progress), @card.reload.column
    end
  end

  test "complete from queue evidence closes the card and Back returns to the refreshed queue" do
    with_pending_review do |subscription|
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
      push_board_show_to_host(board_id: @board.id)
      within_frame("mcp-app-frame") do
        click_button "Review queue"
        click_button "Open evidence"
        assert_card_review_actions
        click_button "Complete", exact: true
        find("[aria-label='Outcome']").set("Approved")
        click_button "Complete this card"
        assert_selector ".fz-receipt", text: "Approved"
        assert_no_selector ".fz-card-review"
        assert_text "Completed by"
        find(".btn--back").click
        assert_text "No pending reviews."
        click_button "Back to board"
        assert_button "Review queue"
      end
      assert_equal "complete", subscription.items.reviewed.sole.action
      assert @card.reload.closed?
    end
  end

  test "new activity cannot inherit a stale completion or its outcome" do
    with_pending_review do |subscription|
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
      push_card_show_to_host(card_id: @card.id)
      within_frame("mcp-app-frame") do
        click_button "Complete", exact: true
        find("[aria-label='Outcome']").set("Old decision")
        Current.with(user: users(:kevin)) { @card.triage_into(columns(:writebook_on_hold)) }
        subscription.reconcile!
        click_button "Complete this card"
        assert_text "Check the latest activity"
        assert_selector ".card__column-name--current", text: /on hold/i
        assert_no_selector "[aria-label='Outcome']"
        click_button "Complete", exact: true
        assert_equal "", find("[aria-label='Outcome']").value
        click_button "Cancel"
        assert_selector ".fz-card-review button:focus", text: "Complete"
      end
      assert @card.reload.open?
      assert_empty subscription.items.reviewed
      assert_equal @card.column_id, subscription.items.pending.sole.column_id
    end
  end

  test "a delayed receipt stays off the next card" do
    with_pending_review do |subscription|
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
      page.execute_script("window.__holdReview = true")
      push_card_show_to_host(card_id: @card.id)
      within_frame("mcp-app-frame") do
        within(".fz-card-review") { click_button "Review", exact: true }
        find("[aria-label='Outcome']").set("Private decision for the first card")
        click_button "Record review and leave open"
      end
      assert_selector "iframe[data-review-held]"
      push_card_show_to_host(card_id: cards(:layout).id)
      within_frame("mcp-app-frame") { assert_text cards(:layout).title }
      page.execute_script("window.__releaseReview()")
      within_frame("mcp-app-frame") do
        assert_button "Reply", disabled: false
        assert_text cards(:layout).title
        assert_no_selector ".fz-card-review, .fz-receipt"
        assert_no_text "Private decision for the first card"
      end
      assert_equal @card.id, subscription.items.reviewed.sole.card_id
    end
  end

  test "a pending card hides review actions from read only grants and after access is lost" do
    with_pending_review do
      boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
      push_card_show_to_host(card_id: @card.id)
      within_frame("mcp-app-frame") do
        assert_text "Read-only"
        assert_no_selector ".fz-card-review"
      end
      boot_host_harness(token: @write_token, available_display_modes: %w[ inline ])
      push_card_show_to_host(card_id: @card.id)
      within_frame("mcp-app-frame") do
        assert_card_review_actions
        accesses(:writebook_david).destroy!
        click_button "Refresh"
        assert_no_selector ".fz-card-review, .fizzy-detail"
      end
    end
  end

  test "an opt-in queue recovers a missed event and records one review without closing the card" do
    prior = ENV["FIZZY_MCP_REVIEW"]
    ENV["FIZZY_MCP_REVIEW"] = "true"
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script("window.__appFrame.style.width = '375px'")
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      click_button "Review queue"
      select "Review", from: "Needs a decision"
      select "Triage", from: "Recheck"
      select "On Hold", from: "Waiting"
      find("select[aria-label='In progress']").select("In progress")
      click_button "Save queue"
      assert_text "No pending reviews."
      Current.with(user: users(:kevin)) { @card.triage_into(columns(:writebook_review)) }
      click_button "Recover missed activity"
      assert_selector ".fz-queue__card", count: 1, text: @card.title
      assert_selector ".fz-queue__card", text: users(:kevin).name
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      click_button "Draft reply"
      assert_selector ".fz-controls .fizzy-editor:focus"
      find(".btn--back").click
      within(".fz-queue__card") { click_button "Review", exact: true }
      find("[aria-label='Outcome']").set("Checked the cover proof")
      find("[aria-label='Remaining blocker']").set("Waiting on approval")
      click_button "Record review and leave open"
      assert_selector ".fz-receipt", text: "Checked the cover proof"
      assert_selector ".fz-receipt", text: users(:david).name
      assert_selector ".fz-receipt a[href*='/cards/#{@card.number}']"
      assert_text "Waiting on approval"
      click_button "Recover missed activity"
      assert_text "No pending reviews."
      click_button "Receipts"
      assert_selector ".fz-receipt", count: 1
    end
    assert @card.reload.open?
    assert_equal columns(:writebook_review), @card.column
    assert_empty page.evaluate_script("window.__actions")
  ensure
    ENV["FIZZY_MCP_REVIEW"] = prior
  end

  test "expanded desktop tools navigate visible cards without writing or sharing" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ], initial_context: { platform: "desktop" })
    within_frame("mcp-app-frame") do
      page.execute_script(<<~JS)
        window.tools = new Map();
        Object.defineProperty(document, "modelContext", { configurable: true, value: {
          registerTool(tool, { signal }) {
            if (typeof tool.execute !== "function") throw new TypeError();
            window.tools.set(tool.name, tool);
            signal.addEventListener("abort", () => window.tools.delete(tool.name));
          }
        }});
      JS
    end
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      assert_text @card.title
      assert_equal 0, page.evaluate_script("window.tools.size")
      click_button "Open board"
      assert_selector ".fizzy-kanban"
      assert_equal 4, page.evaluate_script("window.tools.size")
      invoke_view_tool("highlight_visible_cards", cards: [ { number: @card.number } ])
      assert_selector ".fz-highlight[data-card-id='#{@card.id}']"
      invoke_view_tool("filter_visible_cards", query: "logo")
      assert_equal "logo", find("[name='filter']").value
      invoke_view_tool("focus_visible_card", number: cards(:layout).number)
      assert_no_selector ".fz-overlay"
      invoke_view_tool("filter_visible_cards", query: "")
      invoke_view_tool("focus_visible_card", number: @card.number)
      assert_selector ".fz-overlay .fizzy-detail__title", text: @card.title
      invoke_view_tool("next_unresolved_card")
      assert_selector ".fz-overlay .fizzy-detail__title"
      assert_no_selector ".fz-overlay .fizzy-detail__title", text: @card.title
      find("body").send_keys(:escape)
      assert_selector ".fz-opener:focus"
      find("button[aria-label='Exit fullscreen']").click
      assert_selector ".fz-result"
      assert_equal 0, page.evaluate_script("window.tools.size")
    end
    assert_empty page.evaluate_script("window.__actions")
    tools = page.evaluate_script("window.__hostLog.filter(item => item.startsWith('tools/call:'))")
    assert_empty tools.uniq - %w[ tools/call:card_list tools/call:card_show tools/call:comment_list tools/call:column_list ]
  end

  test "rejected WebMCP stays usable with keyboard controls and reduced motion" do
    browser = page.driver.browser
    browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ], initial_context: { platform: "desktop" })
    within_frame("mcp-app-frame") do
      page.execute_script(<<~JS)
        window.attempts = 0;
        Object.defineProperty(document, "modelContext", { value: {
          registerTool() { window.attempts++; throw new Error("Unsupported"); }
        }});
      JS
    end
    push_board_show_to_host(board_id: @board.id)
    within_frame("mcp-app-frame") do
      click_button "Open board"
      opener = find(".fz-opener", match: :first)
      opener.send_keys(:enter)
      assert_selector ".fz-overlay"
      assert_equal "none", find(".fz-overlay .card-perma").evaluate_script("getComputedStyle(this).animationName")
      find("body").send_keys(:escape)
      assert_selector ".fz-opener:focus"
      assert_equal 1, page.evaluate_script("window.attempts")
    end
  ensure
    browser&.execute_cdp("Emulation.setEmulatedMedia", features: [])
  end

  test "reply keeps formatting and its attachment after a lost acknowledgement" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    page.execute_script("window.__interruptAfter = 'comment_create'")
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      assert_selector ".fz-controls", text: "#{users(:david).name} · #{@board.name} ##{@card.number}"
      click_button "Reply"
      editor = find("[aria-label='Reply to ##{@card.number}']")
      editor.send_keys("Evidence received", [ :control, "a" ], [ :control, "b" ])
      find("[aria-label='Attach files to reply']", visible: :all).set(file_fixture("moon.jpg").to_s)
      assert_text "Attachment ready"
      assert_selector ".fz-controls .fz-chip", text: "moon.jpg"
      click_button "Post reply"
      assert_text "No reply from Fizzy", wait: 10
      assert_selector ".fz-controls .fizzy-editor", text: "Evidence received"
      click_button "Post reply"
      assert_text "replied to ##{@card.number}", wait: 10
      assert_selector ".comment__body", text: "Evidence received", count: 1
    end
    comment = @card.comments.select { it.body.to_plain_text.include?("Evidence received") }.sole
    assert_equal users(:david), comment.creator
    assert_match %r{<(strong|b)>Evidence received</}, comment.body.body.to_html
    assert_equal [ "moon.jpg" ], comment.body.embeds.blobs.map { it.filename.to_s }
    assert_empty page.evaluate_script("window.__actions")
  end

  test "a narrow mobile review keeps actions clear of the composer and preserves the reply across modes" do
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ],
      initial_context: { platform: "mobile", theme: "dark", safeAreaInsets: { top: 16, bottom: 20 },
        "openai/occludingRects" => [ { x: 8, y: 510, width: 340, height: 120 } ] })
    page.execute_script("window.__appFrame.style.width = '360px'")
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      click_button "Reply"
      find("[aria-label='Reply to ##{@card.number}']").send_keys("Unsent on mobile")
      find("button[aria-label='Fullscreen']").click
      assert_selector ".fz-overlay .fz-controls", text: "Unsent on mobile"
      assert_equal "dark", page.evaluate_script("getComputedStyle(document.documentElement).colorScheme")
      assert_operator page.evaluate_script("document.querySelector('.fz-overlay').getBoundingClientRect().bottom"), :<=, 510
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      click_button "Assign"
      click_button "Assign #{users(:david).name}"
      assert_text "Assignment saved"
      click_button "Add step"
      find("[aria-label='New step']").set("Check on a phone")
      click_button "Save step"
      assert_text "Step added"
      target = find(".card__stages button", text: /review/i)
      target.execute_script("this.scrollIntoView({block: 'center', inline: 'center'})")
      touch = page.driver.browser.action
      touch.add_pointer_input(:touch, "finger")
      touch.click(target.native, device: "finger").perform
      assert_text "Moved ##{@card.number} to Review"
      click_button "Reply"
      assert_selector ".fz-controls .fizzy-editor", text: "Unsent on mobile"
    end
    page.execute_script('window.__sendHostContext({ theme: "light", "openai/occludingRects": [], displayMode: "inline" })')
    within_frame("mcp-app-frame") do
      assert_no_selector ".fz-overlay"
      assert_equal "light", page.evaluate_script("getComputedStyle(document.documentElement).colorScheme")
      assert_selector ".fz-controls .fizzy-editor", text: "Unsent on mobile"
    end
    assert @card.reload.assigned_to?(users(:david))
    assert @card.steps.exists?(content: "Check on a phone")
    assert_equal columns(:writebook_review), @card.active_workflow_column
    assert_empty page.evaluate_script("window.__actions")
  end

  test "Library attachment is explicit, modal rejection falls back and state omits private data" do
    url = "https://files.oaiusercontent.com/synthetic?sig=secret-canary"
    Mcp::FileDownload.any_instance.stubs(:read).returns(file_fixture("moon.jpg").binread)
    boot_host_harness(token: @write_token, available_display_modes: %w[ inline fullscreen ])
    within_frame("mcp-app-frame") do
      page.execute_script(<<~JS, url)
        const url = arguments[0];
        window.openai = {
          selectFiles: async () => [{ fileId: "file-canary", fileName: "library.jpg", mimeType: "image/jpeg" }],
          getFileDownloadUrl: async () => ({ downloadUrl: url }),
          setWidgetState: state => { window.savedState = state; },
          requestModal: async () => { throw new Error("Unsupported"); }
        };
      JS
    end
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      find("button[aria-label='Open card editor']").click
      assert_selector ".fizzy-editor:focus"
      click_button "Choose from Library"
      assert_button "Attach library.jpg"
      assert_empty @card.reload.description.embeds
      click_button "Attach library.jpg"
      assert_text "Attachment ready"
      click_button "Save changes"
      assert_text "Saved"
      assert_equal [ "library.jpg" ], @card.reload.description.embeds.blobs.map { it.filename.to_s }
      saved = page.evaluate_script("window.savedState")
      assert_equal @card.id, saved.dig("fizzy", "cardId")
      refute_match(/file-canary|secret-canary|data:image|signed_id|sgid/, saved.to_json)
    end
  end

  test "remount refreshes the selected card and drops inaccessible board content" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    within_frame("mcp-app-frame") do
      page.execute_script(<<~JS, @board.account_id, @board.id, @card.id)
        const [accountId, boardId, cardId] = arguments;
        window.openai = { widgetState: { fizzy: { accountId, boardId, cardId, query: "saved" } } };
      JS
    end
    launch = <<~JS
      window.__callMcp("tools/call", { name: "fizzy_launch", arguments: {} }).then(rpc =>
        window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/tool-result", params: rpc.result }, "*"));
    JS
    page.execute_script(launch)
    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-detail__title", text: @card.title
      find("button", text: @board.name).click
      assert_selector "input[name='filter']" do |input|
        input.value == "saved"
      end
    end
    accesses(:writebook_david).destroy!
    page.execute_script(launch)
    within_frame("mcp-app-frame") do
      assert_selector ".fizzy-picker"
      assert_selector ".fizzy-banner--error"
      assert_no_text @card.title
    end
  end

  test "unsupported host only offers copyable text" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline ])
    push_card_show_to_host(card_id: @card.id)
    within_frame("mcp-app-frame") do
      click_button "Summarize"
      assert_button "Copy draft"
      assert_no_button "Draft in this chat"
      assert_no_button "Choose from Library"
    end
    assert_empty page.evaluate_script("window.__actions")
  end

  test "the inline count and title hold open the factory across read-only board redraws" do
    boot_host_harness(token: @read_token, available_display_modes: %w[ inline fullscreen ])
    push_board_show_to_host(board_id: @board.id)

    within_frame("mcp-app-frame") do
      assert_selector ".fz-result"
      assert_no_selector "fizzy-factory[active]", visible: :all
      count = find("fizzy-factory[data-count] button")
      assert_match(/\A\d+\+?\z/, count.text)
      count.click
      assert_selector "fizzy-factory[active] button"
      find("fizzy-factory button").click
      assert_no_selector "fizzy-factory[active]", visible: :all

      find(".fz-title").execute_script(<<~JS)
        this.dispatchEvent(new PointerEvent("pointerdown", { isPrimary: true, pointerId: 1, button: 0, bubbles: true }))
      JS
    end

    # The host can redraw the board before the long press completes.
    page.execute_script(<<~JS)
      window.__appFrame.contentWindow.postMessage({ jsonrpc: "2.0", method: "ui/notifications/host-context-changed",
        params: { theme: "dark" } }, "*")
    JS

    within_frame("mcp-app-frame") do
      assert_selector "html[data-theme='dark'] fizzy-factory[active] button"
      click_button "Open board"
      assert_selector ".card-columns" do |columns|
        columns.evaluate_script("getComputedStyle(this).backgroundImage.includes('data:image/svg+xml;base64,')")
      end
      assert_no_button "Add a card"

      find("fizzy-factory button").click
      assert_no_selector "fizzy-factory[active]", visible: :all
      assert_selector ".fizzy-card-item"
    end
  end

  private
    def assert_card_review_actions
      assert_selector ".fz-controls .fz-card-review"
      assert_button "Close without review"
      within(".fz-card-review") do
        [ "Review", "Hand back", "Complete" ].each { |label| assert_button label, exact: true }
      end
      assert page.evaluate_script(<<~JS)
        (() => {
          document.querySelector(".fz-card-review").scrollIntoView({block: "center"});
          return [...document.querySelectorAll(".fz-card-review button")].every(button => {
            const rect = button.getBoundingClientRect();
            const bottom = document.querySelector(".fz-overlay")?.getBoundingClientRect().bottom || innerHeight;
            return rect.left >= 0 && rect.right <= innerWidth && rect.top >= 0 && rect.bottom <= bottom &&
              (innerWidth > 360 || rect.height >= 44);
          });
        })()
      JS
      [ "Reply", "Assign", "Add step" ].each { |label| assert_button label }
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    end

    def remount_with_selection
      page.execute_script(<<~JS)
        window.__initialContext = { "openai/modelContext": { updateId: "remount", content: window.__actions.at(-1).params.content } };
        window.__hostLog = [];
        window.__appFrame.srcdoc = window.__appFrame.srcdoc;
      JS
      wait_until_host_ready
    end

    def invoke_view_tool(name, arguments = {})
      page.evaluate_async_script(<<~JS, name, arguments)
        const [ name, input, done ] = arguments;
        window.tools.get("fizzy_" + name).execute(input).then(done);
      JS
    end

    def boot_host_harness(token:, available_display_modes:, initial_context: {})
      rails_server = Capybara.current_session.server
      rails_server.boot
      start_host_server(rails_host: rails_server.host, rails_port: rails_server.port, token: token, available_display_modes: available_display_modes, initial_context: initial_context)

      visit "http://#{rails_server.host}:#{@host_port}/host"
      wait_until_host_ready
    end

    def start_host_server(rails_host:, rails_port:, token:, available_display_modes:, initial_context:)
      stop_host_server
      @host_tcp = TCPServer.new(rails_host, 0)
      @host_port = @host_tcp.addr[1]
      host_html = build_host_html(available_display_modes: available_display_modes, initial_context: initial_context)

      @host_thread = Thread.new do
        loop do
          socket = @host_tcp.accept
          Thread.new(socket) do |client|
            handle_host_connection(client, host_html: host_html, rails_host: rails_host, rails_port: rails_port, token: token)
          end
        end
      rescue IOError, Errno::EBADF
        # Server shut down
      end
    end

    def stop_host_server
      @host_tcp&.close
      @host_thread&.join(1)
      @host_tcp = nil
      @host_thread = nil
    end

    def handle_host_connection(client, host_html:, rails_host:, rails_port:, token:)
      request_line = client.gets
      return unless request_line

      method, path, = request_line.split(" ")
      headers = {}
      while (line = client.gets) && line != "\r\n"
        key, value = line.split(":", 2)
        headers[key.downcase] = value.to_s.strip if key
      end
      body = headers["content-length"] ? client.read(headers["content-length"].to_i) : ""

      if method == "GET" && path == "/host"
        write_http_response(client, 200, "text/html; charset=utf-8", host_html)
      elsif method == "POST" && path == "/host-mcp"
        payload = JSON.parse(body)
        mcp_response = proxy_to_mcp(rails_host: rails_host, rails_port: rails_port, token: token, method: payload["method"], params: payload["params"] || {})
        write_http_response(client, mcp_response.code.to_i, "application/json", mcp_response.body)
      else
        write_http_response(client, 404, "text/plain", "Not Found")
      end
    ensure
      client.close unless client.closed?
    end

    def proxy_to_mcp(rails_host:, rails_port:, token:, method:, params:)
      uri = URI("http://#{rails_host}:#{rails_port}/mcp")
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json, text/event-stream"
      request["Authorization"] = "Bearer #{token}"
      request["MCP-Protocol-Version"] = Mcp::Server::PROTOCOL_VERSION
      request["Mcp-Method"] = method
      request["Mcp-Name"] = params["name"] if method == "tools/call" && params["name"]
      request["Mcp-Name"] = params["uri"] if method == "resources/read" && params["uri"]

      request.body = {
        jsonrpc: "2.0",
        id: rand(1..100_000),
        method: method,
        params: params.merge(
          "_meta" => {
            "io.modelcontextprotocol/protocolVersion" => Mcp::Server::PROTOCOL_VERSION,
            "io.modelcontextprotocol/clientCapabilities" => {
              "extensions" => {
                Mcp::Apps::EXTENSION_ID => { "mimeTypes" => [ Mcp::Apps::MIME_TYPE ] }
              }
            }
          }
        )
      }.to_json

      Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
    end

    def write_http_response(client, status, content_type, body)
      bytes = body.to_s.b
      client.write "HTTP/1.1 #{status} OK\r\n"
      client.write "Content-Type: #{content_type}\r\n"
      client.write "Content-Length: #{bytes.bytesize}\r\n"
      client.write "Connection: close\r\n\r\n"
      client.write bytes
    end

    def model_card_reference(card, account_id: @account_id)
      {
        "type" => "text",
        "text" => "##{card.number} #{card.title} · #{card.status}\nfizzy://accounts/#{account_id}/cards/#{card.id}",
        "_meta" => { "openai/title" => "##{card.number} #{card.title}", "fizzy/card" => card.id }
      }
    end

    def push_card_list_to_host(arguments:)
      page.execute_script(<<~JS, arguments)
        const args = arguments[0];
        window.__callMcp("tools/call", { name: "card_list", arguments: args }).then(rpc => {
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0", method: "ui/notifications/tool-input", params: { arguments: args }
          }, "*");
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0", method: "ui/notifications/tool-result", params: rpc.result
          }, "*");
        });
      JS
    end

    def advance_host_clock_and_refocus
      within_frame("mcp-app-frame") { advance_clock }
    end

    def advance_clock
      page.execute_script("window.__hostNow = Date.now() + 10_001; Date.now = () => window.__hostNow; window.dispatchEvent(new Event('focus'))")
    end

    def build_host_html(available_display_modes:, initial_context: {})
      <<~HTML
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>MCP Apps Test Host</title></head>
        <body>
          <iframe id="mcp-app-frame" name="mcp-app-frame" sandbox="allow-scripts" style="width:760px;height:640px;"></iframe>
          <script>
            const availableDisplayModes = #{available_display_modes.to_json};
            window.__hostLog = [];
            window.__initialContext = #{initial_context.to_json};
            window.__actions = [];
            window.__mcpCalls = [];
            window.__holdContextUpdates = false;
            window.__pendingContextUpdates = [];
            window.__contextHoldWaiters = [];
            window.__hostDisplayMode = "inline";
            const iframe = document.getElementById("mcp-app-frame");
            window.__appFrame = iframe;
            window.__sendHostContext = context => iframe.contentWindow.postMessage({
              jsonrpc: "2.0", method: "ui/notifications/host-context-changed", params: context
            }, "*");
            window.__releaseContextUpdates = () => {
              for (const message of window.__pendingContextUpdates.splice(0)) {
                iframe.contentWindow.postMessage({ jsonrpc: "2.0", id: message.id, result: {} }, "*");
              }
            };
            window.__waitForHeldContextUpdate = () => window.__pendingContextUpdates.length
              ? Promise.resolve()
              : new Promise(resolve => window.__contextHoldWaiters.push(resolve));

            async function callMcp(method, params) {
              const res = await fetch("/host-mcp", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ method, params })
              });
              return res.json();
            }
            window.__callMcp = callMcp;

            window.addEventListener("message", async (event) => {
              if (event.source !== iframe.contentWindow) return;
              const msg = event.data;
              if (!msg || msg.jsonrpc !== "2.0") return;

              if (msg.method === "ui/initialize") {
                window.__hostLog.push("ui/initialize");
                iframe.contentWindow.postMessage({
                  jsonrpc: "2.0",
                  id: msg.id,
                  result: {
                    protocolVersion: "2026-01-26",
                    hostInfo: { name: "fizzy-test-host", version: "1.0.0" },
                    hostCapabilities: availableDisplayModes.includes("fullscreen") ? {
                      updateModelContext: { text: {}, image: {} }, message: { text: {} },
                      experimental: { "openai/message": {}, "openai/modelContext": {} }
                    } : {},
                    hostContext: {
                      theme: "light",
                      displayMode: window.__hostDisplayMode,
                      availableDisplayModes,
                      ...window.__initialContext
                    }
                  }
                }, "*");
              } else if (msg.method === "ui/notifications/initialized") {
                window.__hostLog.push("ui/notifications/initialized");
              } else if (msg.method === "ui/notifications/size-changed") {
                window.__hostLog.push("ui/notifications/size-changed");
              } else if (msg.method === "ui/request-display-mode") {
                const requested = msg.params && msg.params.mode;
                window.__hostLog.push("ui/request-display-mode:" + requested);
                if (availableDisplayModes.includes(requested)) {
                  window.__hostDisplayMode = requested;
                }
                iframe.contentWindow.postMessage({
                  jsonrpc: "2.0",
                  id: msg.id,
                  result: { mode: window.__hostDisplayMode }
                }, "*");
              } else if (["ui/message", "ui/update-model-context"].includes(msg.method)) {
                window.__actions.push(msg);
                if (msg.method === "ui/update-model-context") iframe.dataset.contextCount = msg.params.content.length;
                if (msg.method === "ui/update-model-context" && window.__holdContextUpdates) {
                  window.__pendingContextUpdates.push(msg);
                  for (const resolve of window.__contextHoldWaiters.splice(0)) resolve();
                } else {
                  iframe.contentWindow.postMessage({ jsonrpc: "2.0", id: msg.id, result: {} }, "*");
                }
              } else if (msg.method === "tools/call") {
                window.__hostLog.push("tools/call:" + msg.params.name);
                if (msg.params.name === "card_list") window.__mcpCalls.push(msg.params);
                if (window.__failToolName === msg.params.name) {
                  window.__failToolName = null;
                  iframe.contentWindow.postMessage({
                    jsonrpc: "2.0", id: msg.id,
                    result: { isError: true, content: [{ text: "Synthetic move failure" }] }
                  }, "*");
                  return;
                }
                const rpc = await callMcp("tools/call", msg.params);
                if (window.__holdReview && msg.params.name === "review_record") {
                  iframe.dataset.reviewHeld = "true";
                  await new Promise(resolve => { window.__releaseReview = resolve; });
                }
                if (window.__dropChangedRows && msg.params.arguments.known) {
                  rpc.result.structuredContent.order.push("unknown-card");
                  window.__dropChangedRows = false;
                }
                if (window.__interruptAfter === msg.params.name) {
                  window.__interruptAfter = null;
                  iframe.contentWindow.postMessage({ jsonrpc: "2.0", id: msg.id, error: { message: "Timed out waiting for tools/call" } }, "*");
                } else if (rpc.error) {
                  iframe.contentWindow.postMessage({ jsonrpc: "2.0", id: msg.id, error: rpc.error }, "*");
                } else {
                  iframe.contentWindow.postMessage({ jsonrpc: "2.0", id: msg.id, result: rpc.result }, "*");
                }
              }
            });

            callMcp("resources/read", { uri: "ui://fizzy/board-app" }).then((rpc) => {
              iframe.srcdoc = rpc.result.contents[0].text;
            });
          </script>
        </body>
        </html>
      HTML
    end

    def push_board_show_to_host(board_id:)
      page.execute_script(<<~JS, @account_id, board_id)
        const [ accountId, boardId ] = arguments;
        window.__callMcp("tools/call", {
          name: "board_show",
          arguments: { account_id: accountId, board_id: boardId }
        }).then((rpc) => {
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0",
            method: "ui/notifications/tool-input",
            params: { arguments: { account_id: accountId, board_id: boardId } }
          }, "*");
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0",
            method: "ui/notifications/tool-result",
            params: rpc.result
          }, "*");
        });
      JS
    end

    def push_card_show_to_host(card_id:)
      page.execute_script(<<~JS, @account_id, card_id)
        const [ accountId, cardId ] = arguments;
        window.__callMcp("tools/call", {
          name: "card_show",
          arguments: { account_id: accountId, card_id: cardId }
        }).then((rpc) => {
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0",
            method: "ui/notifications/tool-input",
            params: { arguments: { account_id: accountId, card_id: cardId } }
          }, "*");
          window.__appFrame.contentWindow.postMessage({
            jsonrpc: "2.0",
            method: "ui/notifications/tool-result",
            params: rpc.result
          }, "*");
        });
      JS
    end

    def wait_until_host_ready
      Timeout.timeout(10) do
        loop do
          break if page.evaluate_script("window.__hostLog && window.__hostLog.includes('ui/notifications/initialized')")

          sleep 0.05
        end
      end
    end
end
