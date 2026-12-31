# MCP

Fizzy exposes an in-app MCP endpoint at `/mcp`. It uses OAuth 2.1 bearer tokens (or personal access tokens) and JSON-RPC 2.0 over HTTP POST. It supports stateless MCP `2026-07-28` and legacy `2025-11-25` and `2025-06-18` clients. No request requires `Mcp-Session-Id`, sticky sessions, or a previous request to the same replica.

## Protocol versions and SEP-2243 headers

Modern `2026-07-28` requests declare their version and client capabilities in `params._meta`. Each POST also carries `MCP-Protocol-Version` and `Mcp-Method`. `Mcp-Name` is required for named operations (`tools/call`, `resources/read`, `prompts/get`). When a tool declares `x-mcp-header` on a statically reachable primitive parameter in `inputSchema`, matching `Mcp-Param-{Name}` headers are also validated against the request body.

```http
POST /mcp
Authorization: Bearer <token>
Content-Type: application/json
Accept: application/json, text/event-stream
MCP-Protocol-Version: 2026-07-28
Mcp-Method: server/discover

{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
```

`server/discover` returns `supportedVersions`, capabilities (including `extensions["io.modelcontextprotocol/ui"]`), and server identity in `_meta`. Modern results include `resultType: "complete"`. Header values must match their body fields; encoded `Mcp-Name` and `Mcp-Param-{Name}` values use the specification's `=?base64?...?=` UTF-8 format and invalid UTF-8 sequences are rejected.

| Condition | HTTP status | JSON-RPC code |
| --- | --- | --- |
| Missing or mismatched modern headers (`MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name`, `Mcp-Param-*`) | 400 | -32020 |
| Unsupported protocol version | 400 | -32022, with requested and supported versions |
| Invalid modern request metadata | 400 | -32602 |
| Unknown or removed modern method (`initialize`, `ping`) | 404 | -32601 |
| Invalid browser `Origin` | 403 | No JSON-RPC body |

Legacy clients retain `initialize`, `notifications/initialized`, and `ping`. Headerless requests without modern metadata use legacy behavior. Modern `notifications/*` requests without an `id` return `202 Accepted`. Modern clients do not call `initialize` and cannot send batches. `GET` and `DELETE` on `/mcp` return `405`.

## Auth, CIMD, and caching

- **Token audience and scope**: Personal access tokens and OAuth tokens audienced to `/mcp` (or legacy unaudienced OAuth grants) are accepted. Tokens audienced to another resource and RFC 8693 delegated API tokens (`fizzy_dt_*`) are rejected with `401`. Account-bound OAuth grants default `account_id` to their bound account and fail closed (`-32004`) if another account or cross-account resource is requested.
- **Client ID Metadata Documents (CIMD)**: Upstream Fizzy now implements CIMD (`Oauth::ClientMetadata`, `Oauth::Availability.metadata_documents_enabled?`). When `OAUTH_CIMD_ENABLED=true` (configured in `config/deploy.yml` with `OAUTH_CIMD_ALLOWED_HOSTS` for recognized connectors such as `mcp.claude.ai`, `claude.ai`, `claude.com`, `chatgpt.com`, `www.perplexity.ai`, and `platform.muse.ai`), `/.well-known/oauth-authorization-server` advertises `client_id_metadata_document_supported: true`. Dynamic client registration remains available for clients that use it.
- **Scope-aware catalogs and cache privacy**: `tools/list` filters out write tools for read-only tokens (while direct `tools/call` attempts on write tools still return `isError: true` with an `insufficient_scope` `WWW-Authenticate` challenge). Tool names and resource URIs are sorted deterministically. Modern `server/discover` and `tools/list` return `ttlMs: 60000` with `cacheScope: "private"`; `resources/list` and `fizzy://` `resources/read` return `ttlMs: 0` with `cacheScope: "private"`. The static MCP App bundle (`ui://fizzy/board-app`) contains no private or tenant data and returns `ttlMs: 300000` with `cacheScope: "public"`. HTTP POST responses always carry `Cache-Control: no-store`.

## Architecture and upstream audit summary

- **In-app Rails vs Ruby SDK**: Fizzy implements `/mcp` directly in Rails (`McpController`, `Mcp::Server`, `Mcp::Toolbox`, `Mcp::Resources`, `Mcp::Apps`) with no extra runtime service or SDK dependency. As of 2026-12-09, the official `mcp` Ruby SDK is at `v1.13.1` (`1.x` line; no `2.0` release yet, Tier 1 compliant with spec revision `2026-07-28`). Keeping the minimal in-app Rails implementation avoids an adapter layer for dual-era (`2026-07-28` + `2025-11-25`/`2025-06-18`) negotiation, OpenAI schema compatibility rules, and direct Active Record / `Current.with` / OAuth bearer challenge integration.
- The [hosted parity matrix](../../mcp/hosted_parity.md) compares the [hosted catalog](https://www.fizzy.do/ai/tools) with #224 and this implementation.
- Sensitive writes require a client supporting form elicitation on `2026-07-28`. See [Confirmation](#confirmation).

## Tools and scopes

Read tools require the `read` scope. Mutating tools require `read write` (or a `Read + Write` personal access token) and are omitted from `tools/list` for read-only tokens. Set `FIZZY_MCP_READ_ONLY=true` to disable all write tools server-wide regardless of token scope, or `FIZZY_MCP_DISABLED_TOOLS` to disable specific tools. See [`docs/mcp/upstream_comparison.md`](../../mcp/upstream_comparison.md) for the verified comparison against 37signals' hosted MCP server, upstream CLI MCP, and local packaging.

### Read tools

- `search`, `fetch` (OpenAI Company Knowledge / connector compatible schemas preserved)
- `identity_show`, `account_list`
- `board_list`, `board_show`, `board_access_list` (active members and involvement)
- `column_list`
- `card_list` (supports `board_id`, `column_id`, `indexed_by`, `sorted_by`, `tag`, `assignee_id`, `query`, `limit`, `page`)
- `card_show`
- `user_list`, `tag_list` (account- or board-scoped, paginated)
- `comment_list` (paginated)
- `activity_list` (newest first, optional `board_id` and event `creator_id`)
- `pin_list` (your accessible pinned cards), `step_list` (ordered checklist for `card_id`)
- `notification_list` (your account's notifications, optionally unread-only), `reaction_list` (card or comment), `user_preferences_show`

- `column_show`, `comment_show`, `step_show`, `attachment_list`, `notification_tray`
- `user_show`, `user_profile_show`, `account_settings_show`

### Mutating tools

- `board_create` (requires a name, private unless `all_access: true`), `column_create` (board, name and optional color), `column_update`
- `card_create`, `card_update`, `move_card`
- `card_assign` (toggles or explicitly sets assignment for active board members)
- `step_create`, `step_update` (creates or toggles/renames individual checklist steps)
- `comment_create`, `comment_update` (your own comment on the specified card, replacement `body` and `comment_id`)
- `attachment_create` (upload for a specific board)
- `card_move_to_board` (destination `board_id` in the same account)
- `card_watch` and `card_pin` (set your own `watching` or `pinned` boolean explicitly)
- `notification_mark_read`, `notification_mark_unread`, `notification_mark_all_read`
- `reaction_create`; `reaction_delete` removes only your own reaction
- `tag_create` (applies to an accessible card), `tag_update`, and `tag_delete` (unused tags only)
- `board_access_update` (board administrators only; individual grants cannot override an all-access board)
- `board_update`, `board_publish`, and `board_unpublish` (board administrators only)
- `user_preferences_update` (IANA time zone and notification email frequency)
- `step_delete`, `comment_delete` (your own comment), `column_delete` (empty columns only), and `card_delete`

- `board_delete`, `board_involvement` (your own watching or access_only setting), `column_reorder`
- `card_publish` (own draft), `card_reopen`, `card_read_state`, `card_tag_remove`
- `card_image_assign` (pending upload's `image_signed_id`), `card_image_remove`
- `user_profile_update`, `user_avatar_remove` (defaults to yourself, subject to native profile permissions)

### Optional review queue

With `FIZZY_MCP_REVIEW=true`, `review_queue` reads the connected grant's pending work or receipts. Write grants can also use `review_configure`, `review_reconcile` and `review_record`. The [review guide](../../mcp/review.md) describes activation, evidence, explicit completion, recovery and rollback. Review is independent of outbound MCP Events.

### Confirmation

Apply the confirmation migration with the normal Rails migrations before enabling sensitive actions. The table stores the token and identity IDs, account key, operation, argument digest and timestamps. Challenges expire in five minutes and can be consumed once. New challenges prune expired records. Roll back application code before reverting the migration. This invalidates outstanding challenges.

Confirmation applies to deletion, image replacement or removal, avatar removal, publication, unpublishing, access changes, public descriptions, cross-board moves and account tag renaming. For `board_update`, `user_ids` replaces private membership and must include the caller. Changing `all_access` to false alone retains existing memberships.

When a call returns `resultType: "input_required"`, present the returned form to the user. After the user answers, retry the same call with the same credentials and unchanged tool arguments. Put the opaque `requestState` and keyed `inputResponses` in `params`, alongside `arguments`. Never invent approval, log state, or retry a timed-out mutation without reconciling the affected resource. Declining or cancelling must leave the resource untouched. Legacy clients can use the Fizzy UI for sensitive actions.

All tools declare `outputSchema` (with nullable `["object", "null"]` for optional values) and complete `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`). Argument types are strictly validated and malformed types return JSON-RPC `-32602`.

### Concurrent changes and interrupted writes

Pass the card's `revision` as `expected_revision` for `card_update`, `move_card` and `step_update`. Undo uses the revision returned by the move. A stale write returns JSON-RPC error `-32009` with `data.type` set to `revision_conflict`. Read the card again and compare it with the draft before submitting another edit. Omitting the revision retains unconditional writes.

For `card_create` and `comment_create`, give each intended creation a fresh random `idempotency_key` of 1 to 255 bytes. If the response is lost, repeat the identical request with the same key. The server rechecks access and returns the current resource. A different payload under the same key fails with `-32602`. An inaccessible or deleted resource cannot be replayed. If the original call lacked a key, read the destination before retrying.

Migration `20261228100000` stores a key digest, argument digest and resource ID per account, actor and operation. Receipts persist until the actor or account is deleted. To roll back, stop keyed writes and reconcile pending creates, then revert the code before removing the table. Dropping it removes retry protection for those requests.

### Card history and activity

Use `account_id` for account and board operations. Card operations take `card_id` as a UUID or a number within an account. For activity, board access, pins and cards, start at `page: 1` and follow `next_page` until null. The default limit is 25 and the maximum is 50.

On `card_list`, combine existing filters with `creator_id`, `closer_id`, `stale_before` (last activity), `created_after`, `created_before`, `closed_after` and `closed_before`. Use RFC 3339 timestamps with an offset. Lower bounds are inclusive and upper bounds are exclusive. Closure filters select currently closed cards. For a calendar window use `creation` or `closure` with `today`, `yesterday`, `thisweek`, `lastweek`, `thismonth`, `lastmonth`, `thisyear` or `lastyear`. For multiple values pass arrays of `board_ids`, `card_ids`, `column_ids`, `tag_ids`, `assignee_ids`, `creator_ids`, `closer_ids` or `terms`. Cards must have every tag in `tag_ids`. Omit it to skip tag filtering. An empty array matches no cards. Use `assignment_status: "unassigned"` for cards without assignees. Activity accepts `board_ids` and `creator_ids`.

Use `move_card` for columns and system states. **Moving between boards changes who can see the card.** The native move clears its workflow column and moves its history. When you can administer a private destination, Fizzy also grants its current assignees access to that board.

### Compact board reads

Pass `projection: "compact"` to `card_list` for board triage. Omit it for the existing full cards. Compact pages include one `boards` entry per board. Cards reference the board by ID and include the lane, assignees, tags, golden marker, checklist counts, last activity and link. Use `card_show` for details and `comment_list` for discussion.

To refresh a page, repeat its filters, sort, page and limit. Add `known` with up to 50 distinct `{id, fingerprint}` pairs from that compact page. The server checks access again. It returns changed or new `cards`, the complete page `order` and the caller's `missing` IDs. A page exit can mean a reorder, filter change, deletion or access loss. Never infer a deletion from an exit.

Replace the board summaries, remove missing rows, apply changes and follow `order`. If the page cannot be reconstructed, omit `known` and read it again. Refresh each loaded page when ordering changes. Pages are separate reads, so concurrent changes can still shift a boundary. See [measurements and limits](../../mcp/compact_boards.md).

### Attach a file to a card or comment

1. Call `attachment_create` with the destination account and board. Supply exactly one of `content_base64` (standard base64, no data URI) or `file`. You can include a filename, content type hint, caption and expected hex SHA-256. Empty files and files over 10 MiB (10,485,760 bytes) are rejected.
2. Insert the returned `embed` HTML into `description` for `card_create` or `card_update`, or `body` for `comment_create` or `comment_update`. Updates replace the entire field. Keep any existing content you want to retain. The upload alone leaves a pending blob. It creates no card or comment.
3. Read rendered HTML with `card_show`, `fetch` or `comment_list`. The upload result also includes `filename`, `content_type`, `byte_size`, `attachable_sgid` and `signed_id`. Treat signed identifiers as sensitive. Action Text uses the attachable SGID.

Example upload arguments for a three-byte text file

```json
{"account_id":"1234567","board_id":"03f5v9zkft4hj9qq0lsn9ohcm","filename":"note.txt","content_type":"text/plain","content_base64":"SGkK"}
```

The [Apps SDK file input](https://developers.openai.com/apps-sdk/reference/) is advertised as `_meta["openai/fileParams"] = ["file"]`. ChatGPT supplies `file.download_url` and `file.file_id`, optionally `file.file_name` and `file.mime_type`. Top-level `filename` and `content_type` override those hints. Without a name the fallback is `attachment`. Active Storage identifies the bytes.

Only HTTPS on port 443 at `files.oaiusercontent.com` and `files.openai.com` is accepted. The server sends a GET to the signed URL without the Fizzy token, pins a validated public IP, honors deployment network exclusions and refuses redirects and compressed responses. The URL and ChatGPT file ID are transient. Use base64 for other hosts. Pending files are scoped to the uploader and board. Existing embeds must belong to a published card or comment on the destination board. The embedded file follows the native record's visibility after attachment.

## MCP Apps (`io.modelcontextprotocol/ui`)

Fizzy implements the open MCP Apps extension (`io.modelcontextprotocol/ui`, MIME type `text/html;profile=mcp-app`) directly on `/mcp`:

- **Capability negotiation**: `/.well-known/mcp.json`, `server/discover`, and legacy `initialize` advertise `capabilities.extensions["io.modelcontextprotocol/ui"] = { mimeTypes: ["text/html;profile=mcp-app"] }`. Modern `2026-07-28` clients receive `_meta.ui` tool linkage and the `ui://fizzy/board-app` resource only when they declare `io.modelcontextprotocol/ui` in `clientCapabilities`; headless clients omit UI metadata and always receive full text and `structuredContent` fallbacks.
- **UI resource**: `ui://fizzy/board-app` serves a self-contained HTML bundle built from static Rails assets (`lib/mcp_apps`, drawn with Fizzy's own stylesheets and icons) with strict default-deny `_meta.ui.csp` (empty `connectDomains`, `resourceDomains`, `frameDomains`, `baseUriDomains`), an inline defense-in-depth CSP meta tag, and zero user/account/token data in the bundle.
- **Interactive capabilities and security**: Linked to `board_show`, `card_list`, and `card_show` via `_meta.ui.resourceUri`. Uses the standard JSON-RPC 2.0 `window.postMessage` bridge (`ui/initialize`, `ui/notifications/initialized`, `ui/notifications/tool-result`, `ui/notifications/size-changed`, `tools/call`, and optional `ui/request-display-mode` when the host advertises `"fullscreen"`). Card descriptions and comments are DOM-sanitized with a strict tag and URL-scheme allowlist (`http:`, `https:`, `mailto:`); the iframe validates `event.source === window.parent` and pins `event.origin` on initialization; tokens never enter the iframe; read-only tokens render read-only controls while the server enforces all authorization checks.

### Using the board app

Use **Fullscreen** on a board to view its lanes. Drag a card between lanes or open it and choose a destination with the keyboard or touchscreen. The list and status filters narrow the loaded cards. Follow **Load more cards** to see the next page.

Create cards in place. In the description editor, keep the existing attachment elements when editing surrounding text. Choosing a local file stages an upload for the card's board. Save the description to attach the file. If the host blocks file selection, use the conversation's file picker and the two-step upload flow above. Refresh after an interrupted write before repeating it.

## Rich Text HTML

Card descriptions and comment bodies are Action Text rich text fields. Send HTML in the `description` or `body` string when formatting matters:

```json
{
  "description": "<p>John birthday outing</p><ul><li>Load QR codes before leaving</li><li>Confirm parking entrance</li></ul><p><a href=\"https://example.com\">Venue info</a></p>"
}
```

Plain text is accepted, but Markdown is not the rich text format. Action Text sanitizes HTML when rendering.

## Column Colors

MCP `column_update` renames an active workflow column or changes its color:

```json
{
  "account_id": "1234567",
  "board_id": "03f5v9zkft4hj9qq0lsn9ohcm",
  "column_id": "03f5v9zkft4hj9qq0lsn9ohcn",
  "color": "Aqua"
}
```

Accepted color names are `Blue`, `Gray`, `Tan`, `Yellow`, `Lime`, `Aqua`, `Violet`, `Purple`, and `Pink`. The matching CSS variable values are accepted too.

## Golden Tickets

For agent workflow cards, use board-visible card state instead of hidden config.

A golden ticket is a normal card with:

- `#agent-instructions` tag
- card description as the agent prompt
- checklist steps for ordered work
- completion tag such as `#move-to-done`, `#close-on-complete`, or `#move-to-<column>`

MCP `card_create` and `card_update` accept helper fields for this:

```json
{
  "title": "Agent workflow",
  "description": "<p>Follow these board instructions.</p>",
  "tag_titles": ["#agent-instructions", "#move-to-done"],
  "steps": ["Read card context", "Update card with result"],
  "golden": true
}
```

`tag_titles` applies tags idempotently and strips leading `#`. `steps` creates missing checklist steps without duplicating existing matching step content. `golden` controls Fizzy's native golden marker. Individual steps can be created or marked completed via `step_create` and `step_update`.
