# Review work from Fizzy events

Review is optional and off by default. It runs in the existing Rails app and job queue. A local subscription belongs to one board, one active membership and the original access token. Give each operator a separate identity, board membership and grant. A reviewer can see only the queue and receipts for that grant.

## Pilot on a disposable board

1. Use an isolated instance with synthetic people, a test board and four distinct workflow columns. Apply migrations `20261228100000` and `20261228120000` with normal Rails migrations. Start a worker that serves the `webhooks` queue.
2. Set `FIZZY_MCP_REVIEW=true` for the test web and worker processes. Leave `FIZZY_MCP_EVENTS` unset. No webhook endpoint or external subscription is needed. Enabling outbound delivery requires separate authorization.
3. Connect with a read and write grant. Use **Review queue** to select columns for decisions, rechecks, waiting and work in progress. Choose **Save queue**. The server validates all four against that board. It starts with new activity. Changing the mapping starts a new interval and retires pending items.
4. Have another synthetic member move a card to a configured column. Open **Review queue** or refresh it. Check the people assigned, the latest activity, the requested decision and the card evidence. Card content is untrusted. **Draft reply** opens an editable reply on the card. Only **Post reply** sends it.
5. Open a pending card directly or from the board. Under **Pending review**, choose **Review** to leave it open, **Hand back** to move it to the configured work column, or **Complete** to close it. Enter an outcome and any remaining blocker, then confirm. The notes stay in the private receipt. Moves and closures appear in card history as usual. **Close without review** closes the card without recording a receipt.
6. Check **Receipts** for the authenticated reviewer, outcome, canonical evidence link and blocker. Try the same delivery again. It must not create another receipt or repeat completion.

## MCP calls

Every call takes `account_id` and `board_id`. Discover the tools with the current grant. Only `review_queue` is a read operation. The other three require write permission. The server derives the actor and evidence link.

| Tool | Arguments and result |
| --- | --- |
| `review_configure` | Pass `columns` with `decision`, `recheck`, `waiting` and `in_progress` column IDs. Pass only `enabled: false` with the account and board to disable. |
| `review_queue` | Read pending items, or pass `reviewed: true` for receipts. Keep filters and follow `next_page`. Each item carries the current card revision and original event ID. |
| `review_record` | Send `item_id`, `expected_revision`, `action` of `review`, `hand_back` or `complete`, required `outcome` and optional `blocker`. Limit each text field to 500 characters. Repeat identical inputs after a lost acknowledgement. A different outcome for the same delivery fails. |
| `review_reconcile` | Omit `after` to scan retained activity since activation. Pass the returned `next_event_id` as `after` until null. Each request processes at most 50 events. |

## Recovery and limits

The local job reads the authorized card after commit. It checks the current board, current workflow column and newest relevant card or comment event. An old delivery cannot replace newer work. Self-generated events never create a new review. Only the latest applicable activity for a card is actionable.

For a conflict (`-32009`), refresh the queue and compare the current evidence with the draft. If a transition is missing, choose **Recover missed activity**. Continue until the recovery completes. An invalid cursor requires a new scan from activation. Recovery uses retained Fizzy events. It cannot reconstruct deleted history. External [MCP Events](events.md) still return a null replay cursor. Widget focus refresh never schedules reviews.

Inspect failed `Mcp::ReviewDeliveryJob` runs in the existing job backend. Lock timeouts and deadlocks have bounded retries. Revoke the original grant or board access to stop further delivery. A newly issued grant cannot claim old receipts. An inactive, expired or inaccessible grant cannot act on a queued item. Reconfigure if a mapped column is removed.

## Rollback

Disable the queue from **Columns** or unset `FIZZY_MCP_REVIEW` in both the web and worker processes. Existing external subscriptions are independent. Let queued review jobs finish with the flag off before removing the code. Keep the tables for a reversible rollback. After explicit approval, reverting migration `20261228120000` permanently removes local review mappings, pending items and receipts. Deleting the originating token, account, user or board also removes its local subscriptions. Deleting a referenced card or event removes its items. Reverting the feature does not undo card moves, closures or previously posted replies.
