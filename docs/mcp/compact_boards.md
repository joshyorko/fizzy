# Compact board measurements

In the Fizzy widget, choose **Compact cards** in settings before opening a board. Other clients can opt in per [card list request](../api/sections/mcp.md#compact-board-reads). Turn the preference off or omit `projection` and `known` to return to full lists. No migration is needed for this projection.

## Local SQLite results

Dakota ran commit `27b2552382a7f26ba1ab6ea9b055f561e6778c15` with Ruby 4.0.10. Each sample read every page of one synthetic board through the Rails MCP endpoint with widget capabilities. The two formats used identical rows, filters and page size. The script checked every response, distinct IDs, row count, order and equal triage facts. All 28 measured reads succeeded.

| Cards | Projection | Body bytes | SQL statements | Requests | Median ms | Range ms | Median CPU ms |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 16 | full | 227,568 | 98 | 1 | 107.6 | 89.9 to 113 | 106.9 |
| 16 | compact | 23,083 | 18 | 1 | 15.1 | 14.4 to 24.2 | 15 |
| 61 | full | 867,345 | 348 | 3 | 398 | 379.4 to 476.1 | 395.4 |
| 61 | compact | 87,439 | 53 | 3 | 53.7 | 47.5 to 67.3 | 53.5 |

The compact response reduced serialized bytes by 89.9% on both fixtures. Bytes include the full JSON-RPC envelope, text fallback, structured result and metadata before compression. Counts exclude cached queries, schema lookups and transaction control. Each mode had one warm-up followed by seven measured reads in alternating order. The test used 25 rows per page.

The 16-card profile showed 17 loads each for tags, steps and storage blobs on the full path. Compact reads preloaded tags and steps once and skipped blob rendering. Process CPU time was close to wall time. Rails request handling, query work, serialization and local response parsing are included. Network transit, chat model latency, browser painting and production MySQL are outside this measurement.

## Repeat the comparison

Use a disposable test checkout with the locked bundle. The test creates long Action Text descriptions, a shared synthetic image, comments, assignments, tags and checklist items. It prints counts and timings only.

```sh
RAILS_ENV=test DATABASE_ADAPTER=sqlite PARALLEL_WORKERS=1 CI_PROGRESS_BAR=0 bundle exec ruby -Itest script/benchmark_mcp_board.rb
```

Each compact refresh still evaluates the authorized page. A fingerprint covers the returned card facts, including related names, and the card revision. Board names and links refresh separately in the board summary. The protocol has no durable snapshot or whole-board cursor. Recheck loaded pages after a concurrent reorder. The widget retries overlapping pages once and discards duplicate IDs.
