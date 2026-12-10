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
- **Comparison to official hosted Fizzy MCP (`fizzy.do/ai/tools`)**: The official hosted server (`https://mcp.fizzy.do/mcp`, `fizzy-mcp-server v0.2.6`) exposes 79 tools (28 reads, 39 reversible writes, 12 sensitive writes) over an account-bound OAuth session, filters `tools/list` by read/write scope, and uses `2026-07-28` MRTR confirmations (`input_required`) for 11 irreversible/public-exposure writes (9 deletes plus `publish_board` and `unpublish_board`). Its private Go source is not assumed accessible; public behavior is confirmed from `https://www.fizzy.do/ai/tools`, `basecamp/fizzy`, `basecamp/mcp`, and `basecamp/fizzy-cli`.
- **MRTR (`input_required` / SEP-2322) deferral**: Self-hosted `/mcp` currently exposes only read tools and reversible write tools — no permanent deletes or public board publishing. Rather than adding destructive delete/publish tools solely to demonstrate MRTR or breaking reversible writes for existing clients, MRTR is intentionally deferred. If a sensitive irreversible operation is added later, it must bind short-lived AEAD/signed `requestState` to token, account, operation, and canonical arguments, reauthorize on retry, handle decline/cancel and replay/tampering, and fail closed for legacy clients that do not support MRTR.

## Tools and scopes

Read tools require the `read` scope. Mutating tools require `read write` (or a `Read + Write` personal access token) and are omitted from `tools/list` for read-only tokens. Set `FIZZY_MCP_READ_ONLY=true` to disable all write tools server-wide regardless of token scope, or `FIZZY_MCP_DISABLED_TOOLS` to disable specific tools. See [`docs/mcp/upstream_comparison.md`](../../mcp/upstream_comparison.md) for the verified comparison against 37signals' hosted MCP server, upstream CLI MCP, and local packaging.

Read tools (12):

- `search`, `fetch` (OpenAI Company Knowledge / connector compatible schemas preserved)
- `identity_show`, `account_list`
- `board_list`, `board_show`
- `column_list`
- `card_list` (supports `board_id`, `column_id`, `indexed_by`, `sorted_by`, `tag`, `assignee_id`, `query`, `limit`, `page`)
- `card_show`
- `user_list`, `tag_list` (account- or board-scoped, paginated)
- `comment_list` (paginated)

Mutating tools (8):

- `column_update`
- `card_create`, `card_update`, `move_card`
- `card_assign` (toggles or explicitly sets assignment for active board members)
- `step_create`, `step_update` (creates or toggles/renames individual checklist steps)
- `comment_create`

All tools declare `outputSchema` (with nullable `["object", "null"]` for `card.column` and `["integer", "null"]` for `next_page`) and complete `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`). Argument types are strictly validated and malformed types return JSON-RPC `-32602`.

## MCP Apps (`io.modelcontextprotocol/ui`)

Fizzy implements the open MCP Apps extension (`io.modelcontextprotocol/ui`, MIME type `text/html;profile=mcp-app`) directly on `/mcp`:

- **Capability negotiation**: `/.well-known/mcp.json`, `server/discover`, and legacy `initialize` advertise `capabilities.extensions["io.modelcontextprotocol/ui"] = { mimeTypes: ["text/html;profile=mcp-app"] }`. Modern `2026-07-28` clients receive `_meta.ui` tool linkage and the `ui://fizzy/board-app` resource only when they declare `io.modelcontextprotocol/ui` in `clientCapabilities`; headless clients omit UI metadata and always receive full text and `structuredContent` fallbacks.
- **UI resource**: `ui://fizzy/board-app` serves a self-contained HTML bundle built from static Rails assets (`app/assets/mcp_apps/board_app.css` and `app/assets/mcp_apps/board_app.js`) with strict default-deny `_meta.ui.csp` (empty `connectDomains`, `resourceDomains`, `frameDomains`, `baseUriDomains`), an inline defense-in-depth CSP meta tag, and zero user/account/token data in the bundle.
- **Interactive capabilities and security**: Linked to `board_show`, `card_list`, and `card_show` via `_meta.ui.resourceUri`. Uses the standard JSON-RPC 2.0 `window.postMessage` bridge (`ui/initialize`, `ui/notifications/initialized`, `ui/notifications/tool-result`, `ui/notifications/size-changed`, `tools/call`, and optional `ui/request-display-mode` when the host advertises `"fullscreen"`). Card descriptions and comments are DOM-sanitized with a strict tag and URL-scheme allowlist (`http:`, `https:`, `mailto:`); the iframe validates `event.source === window.parent` and pins `event.origin` on initialization; tokens never enter the iframe; read-only tokens render read-only controls while the server enforces all authorization checks.

## Rich Text HTML

Card descriptions and comment bodies are Action Text rich text fields. Send HTML in the `description` or `body` string when formatting matters:

```json
{
  "description": "<p>John birthday outing</p><ul><li>Load QR codes before leaving</li><li>Confirm parking entrance</li></ul><p><a href=\"https://example.com\">Venue info</a></p>"
}
```

Plain text is accepted, but Markdown is not the rich text format. HTML is sanitized before storage.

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
