# Fizzy in ChatGPT

The portable [Rails MCP and Kanban changes](https://github.com/joshyorko/fizzy/pull/225) merged at `42c5064ffa812384441d1e275636937b7d9013d0`. Review the ChatGPT surfaces against `self-hosted`. Review opt-in Events last. When a lower layer merges, retarget the next PR to `self-hosted`, reconcile its base and rerun checks before merging it. None of these branches requires a second MCP service.

## Host contract

| Surface | Negotiation and limits |
| --- | --- |
| Discovery | Check `initialize` on 2025-11-25 and `server/discover` on 2026-07-28. Modern clients send UI capabilities on each request. Headless clients retain text and structured tool results. |
| Launch | The global and thread entries open with empty arguments. The host chooses placement. ChatGPT opens entrypoints fullscreen and can use the inline preference for model-invoked widgets. |
| Navigation | App-relative links carry a path. Desktop can additionally handle matching HTTPS links in local threads. Every navigation needs a fresh authorized lookup. |
| Conversation | Model context replaces the previous selection. Drafts require the OpenAI message extension with explicit `send: false`. Without it, copy the proposed text. A standard message call alone can send immediately. |
| Settings and selection | Native settings persist on the server. Widget state is a navigation hint. Restoring it must not restore authorization or hydrate private content from a saved snapshot. |
| Files | Library, native modals and image sharing depend on the host. A local file and inline editing are the portable alternatives. The iframe cannot fetch arbitrary remote URLs. |
| Approval | Modern forms use standard elicitation. When both the standard and OpenAI form capabilities are present, the OpenAI metadata carries the schema and the standard schema has empty properties. Sensitive writes fail closed in legacy sessions. |

The implementation follows the [extension guide](https://developers.openai.com/plugins/build/extensions), [extension specification](https://github.com/openai/mcp-extensions/blob/8ffe0f651cf6118f666f6c3e76904b1d98a86ae9/docs/spec.md), [Bits and Bolts example](https://github.com/openai/mcp-extensions/tree/8ffe0f651cf6118f666f6c3e76904b1d98a86ae9/plugins/bits-and-bolts), [ChatGPT UI guide](https://developers.openai.com/plugins/build/chatgpt-ui) and [API reference](https://developers.openai.com/plugins/reference).

## Verify widget registration

After deploying, refresh Fizzy on the ChatGPT Plugins page and open a new conversation. Check that no private-tool warning appears for `fizzy_launch` or `fizzy_open`. Both read-only tools advertise the workspace to the model and app. The link tool requires a configured HTTPS origin. Mentions and settings helpers stay app-only with no widget template. Tool visibility leaves the OAuth and board access checks in force.

## Manual ChatGPT acceptance

These steps require a separately authorized test installation. Local tests use Rails fixtures, Selenium Chromium and a simulated parent window. They cannot establish plugin availability, native UI behavior or OAuth consent in ChatGPT.

1. Use a disposable account with two accessible boards, a private board the test identity cannot access and a second account with the same card number. Add synthetic cards, a checklist, a formatted paragraph and a small JPEG. Connect the test installation's HTTPS `/mcp` in ChatGPT and refresh the tool catalog. Start with read-only consent.
2. Open Fizzy from global navigation and from a thread. Check the account and board selector, switch boards, open a card, enter fullscreen and return. Verify inline rendering in a conversation and that writes are unavailable with read-only consent.
3. In the composer, search for a board and card with @. Try an empty search and a private board name. Open a returned reference. Check that a foreign account, a revoked board and another origin cannot be opened by guessing a URL.
4. Open `https://chatgpt.com/plugins/<plugin-id>/app/fizzy_launch?path=%2F<account-number>%2Fcards%2F<card-number>` with synthetic identifiers. Repeat with `boards` and a board UUID. In a Desktop local thread follow the canonical Fizzy link where supported. On Android test the app-relative link, narrow layout, onscreen keyboard, scroll and touch move selector.
5. Select two cards for context. Check both labels, IDs and short summaries. Remove one in the host and clear the rest. Inspect the composer for unintended raw HTML, unrelated cards, file bytes or signed URLs. Try each draft action in the active and new chat. Verify the draft remains editable and nothing was sent. Cancel it. Explicitly choose one preview to exercise supported image sharing.
6. Reconnect the synthetic identity with write access. Change the default account, board and display preference in plugin settings. Reopen the widget and check the selected card, filters and scroll. Revoke access in the test fixture and remount. Verify the previous content disappears and the picker remains usable.
7. Create a card, move it by drag, by Shift and an arrow key, and from the column list on the open card. Undo a move. Edit text around an embed, a table and a mention, and check the checklist. Select a Library image, cancel, then select again and explicitly attach. Save and refresh. Verify both attachments and formatting in Fizzy. Try a local file and an oversized file. Exercise modal and inline editing. Deny a write and check for an actionable error and rollback.
8. On a disposable board, request a sensitive write and decline the form. Confirm that no mutation occurred. Test approval only against disposable fixtures. Legacy clients should direct the user to the native app for sensitive changes.

For Events, keep subscription verification and delivery on a mock transport. Do not connect a live callback or start an automation as part of this checklist.

## Local host coverage for #234

The [Rails host test](../../test/system/mcp_apps_host_harness_test.rb) uses a sandboxed iframe, synthetic accounts, real MCP calls and a simulated parent. It exercises 360-pixel mobile and expanded desktop layouts, light and dark themes, a floating composer, reduced motion, a WebDriver touch pointer, keyboard focus and draft preservation. It also drops a reply acknowledgement after the database commit. Retrying the same draft must leave one attributed comment with its formatting and file.

Expanded desktop hosts can offer `fizzy_focus_visible_card`, `fizzy_highlight_visible_cards`, `fizzy_filter_visible_cards` and `fizzy_next_unresolved_card`. These controls operate on loaded cards. They never write to Fizzy or share context. The local host simulates registration, rejection and teardown. Without WebMCP, use the same visible controls. The authenticated server still enforces all writes.

For composer search, enter an exact number such as `#42` or a title fragment. Check the account and board before choosing. In settings, select account and board labels. The server stores IDs and checks access again on launch. Only the person using the widget can choose to share an image or post a reply.

[Live acceptance #217](https://github.com/joshyorko/fizzy/issues/217) still needs authorized installations. Check actual sidebar placement, conversation panel transitions, WebMCP discovery, attachment groups, native settings, OS file pickers, keyboard and safe-area geometry on each device. The local host cannot establish those results.

## Configuration and rollback

Apply the user settings migration before enabling the UI. Desktop HTTPS routing requires the instance's configured HTTPS `BASE_URL`. The server checks that exact origin and reauthorizes the URL's account and resource. Without it, use the account and board picker. For multi-account tokens the settings record belongs to the first active membership sorted by account UUID. Bound tokens always use their own membership. Roll back application code before reverting the preferences migration. Removing the column discards saved UI defaults.
