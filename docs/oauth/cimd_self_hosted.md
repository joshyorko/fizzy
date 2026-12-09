# Self-Hosted OAuth Client ID Metadata Documents (CIMD)

This self-hosted deployment (`config/deploy.yml`) uses upstream Fizzy's two-tier Client ID Metadata Documents implementation (`Oauth::ClientMetadata`):

```yaml
OAUTH_ACCEPTANCE_ENABLED: true
OAUTH_CIMD_ENABLED: true
OAUTH_CIMD_OPEN_REGISTRATION: true
OAUTH_CIMD_ALLOWED_HOSTS: "mcp.claude.ai claude.ai claude.com chatgpt.com www.perplexity.ai platform.muse.ai executor.sh"
```

## Recognized Tier vs. Open Tier

| Safeguard | Recognized Tier (`OAUTH_CIMD_ALLOWED_HOSTS`) | Open Tier (`OAUTH_CIMD_OPEN_REGISTRATION=true`) |
| --- | --- | --- |
| Authenticated intake (`require_authentication`) | Required before any metadata fetch | Required before any metadata fetch |
| `GET` consent never persists DB row | Enforced (`persist: false`) | Enforced (`persist: false`) |
| Strict `https://` URL shape (no query/fragment/userinfo/dot-segments) | Enforced (`Oauth::ClientMetadata::Url`) | Enforced (`Oauth::ClientMetadata::Url`) |
| SSRF / DNS rebinding / no redirects (`Surfguard :iana_special_use`, pinned `http.ipaddr`, `max_retries = 0`, 3s total deadline, 5 KB body / 16 KB wire cap) | Enforced (`Oauth::ClientMetadata::Fetcher`) | Enforced (`Oauth::ClientMetadata::Fetcher`) |
| Document validation (`client_id == URL`, no `client_secret*`, `token_endpoint_auth_method: none`, `authorization_code` grant, bounded `redirect_uris`) | Enforced (`Oauth::ClientMetadata::Document`) | Enforced (`Oauth::ClientMetadata::Document`) |
| PKCE `S256`, exact `redirect_uri`, RFC 8707 `resource` audience & account binding | Enforced | Enforced |
| Pre-consent open-redirect protection (`vetted_redirect?`) | Enforced (errors rendered locally for self-registered HTTPS clients) | Enforced |
| Emergency blocklist (`OAUTH_CIMD_BLOCKED_DOMAINS`) | Enforced (blocks before fetch and invalidates provisioned rows) | Enforced (blocks before fetch and invalidates provisioned rows) |
| Consent screen & Connected Apps warning | None ("Name set by the app at `<host>`") | Explicit warning ("We don't know this app. Only authorize it if you trust `<host>`") + "Unrecognized developer" badge |
| Fetch budgets | 6/min per URL + 60/hr per host (per signed-in user) | 6/min per URL (per user) + 60/hr per registrable domain (site-wide via `PublicSuffix`) |
| Cross-process concurrency lease (`Oauth::ClientMetadata::FetchLease`) | 6 slots via SQLite `flock` in `/rails/storage/oauth_cimd_fetch_lease` (+ per-process `Bulkhead::LIMIT = 2`) | Same (auto-enabled when `OAUTH_CIMD_OPEN_REGISTRATION=true`, fail-fast / fail-closed) |
| Active open-tier grant cap (`Oauth::ClientMetadata::GRANT_CAP`) | Exempt | 20 active open-tier apps per identity |
| Idle unconnected client sweep (`Oauth::Client.cleanup`) | 24 hours after last use | 24 hours after last use |

## Operational Controls & Rollback

- **Emergency domain block (either tier)**: Set `OAUTH_CIMD_BLOCKED_DOMAINS` (space-separated, case-insensitive, matches domain and subdomains) in `config/deploy.yml` and redeploy. Blocks new authorizations before fetch and stops already-provisioned clients from resolving.
- **Revert to strict allowlist-only intake**: Set `OAUTH_CIMD_OPEN_REGISTRATION: false` (or remove it) in `config/deploy.yml` and redeploy. Recognized hosts (including `executor.sh`, Claude, ChatGPT, Perplexity, Muse) and existing dynamically registered clients (`fzy_...`) continue working; any unrecognized host is refused as an unknown client before fetch.
- **Redeploy command** (after merging to `self-hosted`, when ready): `bin/kamal deploy` (or trigger `.github/workflows/deploy-self-hosted.yml`).
