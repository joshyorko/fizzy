# MCP Events

Review after [the UI PR](https://github.com/joshyorko/fizzy/pull/226). Apply migration 20261227140000 before enabling delivery. [OpenAI MCP Events](https://developers.openai.com/plugins/build/mcp-events) describes the webhook protocol.

MCP Events are opt-in. Set `FIZZY_MCP_EVENTS=true` to advertise event capability and enable `events/list`, `events/subscribe`, and `events/unsubscribe`. The default is disabled. Subscriptions are scoped to the authenticated identity, account, and originating access-token record. A refresh of that record retains the subscription ID. A new grant needs a new subscription. Creating or refreshing requires write permission. An authenticated original grant can unsubscribe even when server writes are disabled.

The first version publishes committed card publication/update/movement/assignment/completion and comment creation activity, plus card attachment additions. Event filters accept `account_id`, `board_id`, `card_id`, and `user_id`; multi-account identities must select an account. Every delivery rechecks account membership, board access, original grant status, expiry, and filters. Events are not replayable: responses and deliveries return a null cursor.

Callback URLs and signing-key material are encrypted with purpose-bound Rails key-generator encryptors. The callback must use HTTPS, resolve only to public addresses, and answer a fresh signed challenge. Connections pin the checked IP, verify TLS, and do not follow redirects. Delivery payloads contain scoped IDs and event actions. They exclude titles, bodies and files. Delivery IDs are stable across bounded retries. `410` and `413` responses are not retried; transient network, `408`, `425`, `429`, and `5xx` failures receive at most five attempts.

Refresh sends the same deterministic subscription ID and replaces the current signing secret. During the next 15 minutes, deliveries include both old and new Standard Webhooks signatures. An omitted or null `ttlMs` grants 30 days. Finite lifetimes are clamped to one hour through 90 days. Successful challenges are cached for up to five minutes per grant, account, callback and key. Callbacks require HTTPS on port 443.

The [local review queue](review.md) consumes committed activity under its own flag. It verifies the authorized card's current lane before acting. A move webhook carries no authoritative destination. For external consumers, read the card again with the original grant.

## Rollback

Disable events with `FIZZY_MCP_EVENTS=false` (or unset it) and drain the webhooks queue before rolling back the migration. In the target Rails environment, run `bin/rails db:migrate:down VERSION=20261227140000`. This drops `mcp_event_subscriptions` and permanently removes subscription state and encrypted callback credentials. Existing MCP tools remain available.

## Wire notes

The server handles `events/list`, `events/subscribe`, and `events/unsubscribe` on the authenticated `/mcp` endpoint for Streamable HTTP and MCP 2.0 HTTP. Callback requests use Standard Webhooks headers: `webhook-id`, `webhook-timestamp`, `webhook-signature`, and `X-MCP-Subscription-Id`. No live subscription or callback is created by tests.
