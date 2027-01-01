# Deployment — BornFluent on Fly.io

**Live deployment:** [https://bornfluent.app](https://bornfluent.app)

This repo includes production deployment files:

- `Dockerfile` — multi-stage Elixir release build (assets built + digested, OTP release)
- `.dockerignore`
- `fly.toml` — app config (`bornfluent`, region `sin`, port `8080`), HTTP health check at `/health`, persistent volume `data` mounted at `/data` (recommended 2 GB; see §6)
- `lib/language_app/release.ex` + `rel/overlays/bin/{migrate,server}` — migrations + empty-DB seeding run automatically at boot inside the app machine (with the SQLite volume attached)
- `.env.example` — all environment variables (copy to `.env` for local dev only; prod uses Fly secrets)
- `.github/workflows/ci.yml` — CI quality/tests plus a release job that bumps `mix.exs`, commits `chore(release): vX.Y.Z [skip ci]`, and pushes tag `vX.Y.Z` on every merge to `main`

## 1. Create app + volume

The production app already exists as `bornfluent` in org `languageorg` (region `sin`). For a fresh environment:

```bash
flyctl auth login
fly apps create bornfluent --org languageorg
fly volumes create data --region sin --size 2 --app bornfluent --snapshot-retention 14
```

The volume `data` is mounted at `/data`. `fly.toml` already declares the mount and sets `DATABASE_PATH=/data/language_app_prod.db`. A volume attaches to one Machine only; the current single-Machine SQLite setup has downtime on deploys/host failures and should be paired with offsite backups. To grow an existing 1 GB volume (online, cannot shrink):

```bash
fly volumes list --app bornfluent
fly volumes extend <volume-id> --size 2 --app bornfluent
```

Raise snapshot retention with `fly volumes snapshots` settings or `--snapshot-retention 14/30`; keep snapshots as a convenience, not the only backup.

## 2. Set production secrets

Provision these secrets **before** deploying a release that includes the Turnstile startup guard; otherwise the app refuses to boot.

### Fresh deployment

```bash
flyctl secrets set \
  SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  PHX_HOST="your-domain.example" \
  ADMIN_USERNAME="..." \
  ADMIN_PASSWORD="..." \
  TURNSTILE_SITE_KEY="..." \
  TURNSTILE_SECRET_KEY="..." \
  TONEPERFECT_API_KEY="tp_live_..." \
  R2_ACCOUNT_ID="..." \
  R2_BUCKET="..." \
  R2_ACCESS_KEY_ID="..." \
  R2_SECRET_ACCESS_KEY="..."
```

### Existing deployment upgrade

Do **not** regenerate `SECRET_KEY_BASE` — changing it invalidates existing signed session cookies and signs every user out. Set only the newly required secrets:

```bash
flyctl secrets set \
  TURNSTILE_SITE_KEY="..." \
  TURNSTILE_SECRET_KEY="..."
```

If the admin portal was not previously enabled, also set `ADMIN_USERNAME` and `ADMIN_PASSWORD`. If the portal remains disabled, it stays closed with 401 responses.

- `PHX_HOST` must be the real public hostname (custom domain or `*.fly.dev`); canonical URLs, sitemap URLs, and Open Graph URLs use it. Update `[env] PHX_HOST` in `fly.toml` for the default `fly.dev` host too.
- `PHX_SERVER=true`, `PORT=8080`, `DATABASE_PATH`, and `POOL_SIZE` are set in `fly.toml`.
- `ADMIN_USERNAME` / `ADMIN_PASSWORD` are HTTP Basic Auth credentials for the admin portal at `/<ADMIN_PREFIX>`. Admin access requires only these credentials (no learner account login); if either is missing, admin requests return 401. `ADMIN_PREFIX` must be a single path segment and cannot be `zh`, `ru`, `es`, or `fr` (reserved language route prefixes); move any existing configuration to another prefix such as `admin` before deploying.
- `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY` come from the Cloudflare Turnstile dashboard. Both are **required in production** for registration verification; the app fails closed at boot when either is missing.
- Do not commit secrets; `.env` is ignored and never loaded in production.
- Optional: `PBKDF2_ROUNDS` (integer >= 210000).

### TonePerfect pronunciation assessment (Practice)

- Set `TONEPERFECT_API_KEY` as a Fly secret with a **live** key (`tp_live_...`). Test keys (`tp_test_...`) return a fixed fixture, 0 credits and are for local dev/CI request-path wiring only; never use a test key in production. Optional `TONEPERFECT_BASE_URL` overrides `https://api.toneperfect.app`.
- When `TONEPERFECT_API_KEY` is missing, Practice fails safe: items remain browsable, recording/assessment is disabled, `/practice` shows `#practice-disabled-notice`, and `POST /practice/assess` returns `503 {"error":{"code":"practice_unavailable"}}`; the app boots without a key.
- Optional word model audio reuses existing `AZURE_SPEECH_KEY`/`AZURE_SPEECH_REGION` via Azure TTS REST (`Practice.WordAudio`); if absent, Listen is hidden and practice still works. No Python is required at runtime.
- Never log or commit keys: `config :phoenix, :filter_parameters` filters authorization/key fields, and adapter logs/metrics never include audio, raw payloads, or API keys.
- Key setup and vendor review are owner tasks — see `docs/OWNER_TASKS.md` §2.8.
- Rollback: set `PRACTICE_ENABLED=false` in Fly secrets/env (or remove `TONEPERFECT_API_KEY`) and redeploy/restart; Practice recording/assessment returns 503 `practice_unavailable` while items stay browsable. The flag is read in `config/runtime.exs` and covered by tests.

### Practice launch checklist

- [ ] Production `TONEPERFECT_API_KEY` set to a live `tp_live_…` key (never a `tp_test_…` key); `PRACTICE_ENABLED` left true.
- [ ] Optional `AZURE_SPEECH_KEY`/`AZURE_SPEECH_REGION` set (word model audio); verify Listen async/cache manually if word audio is desired at launch.
- [ ] `/privacy` and `/terms` practice sections live with TonePerfect privacy/terms links and owner sign-off.
- [ ] Live validation report (`docs/PITCH_TRAINER_VALIDATION.md`) reviewed; native/learner recordings + device/browser manual matrix completed (`docs/MANUAL_VERIFICATION.md` §11).
- [ ] Rollback verified in staging/production: `PRACTICE_ENABLED=false` or missing key disables recording/assessment safely (`503 practice_unavailable`, items browsable).
- [ ] TonePerfect/Azure budget/usage alerts configured; `language_app.practice.assess.*` metrics and error logs monitored.

## 3. Populate Cloudflare R2 with seed content

Production uses the private R2 bucket for all audio/covers. Before first boot, upload the tracked seed assets to the bucket so `seed/...` keys resolve:

```bash
aws s3 sync priv/static/uploads/seed "s3://$R2_BUCKET/seed" \
  --endpoint-url "https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com"
```

(or use `wrangler r2 object put` / the Cloudflare dashboard). Keep the bucket private — the app serves short-lived presigned URLs.

Seed assets uploaded through the app store `cache-control: public, max-age=0, must-revalidate` (replaceable keys revalidate via ETag). Boot-time sync skips unchanged ETag-matching objects, so after upgrading to cache-control metadata re-upload existing objects once (identical bytes, metadata only):

```bash
mix storage.backfill_cache_control --dry-run   # count first
mix storage.backfill_cache_control             # requires R2_* env vars
# or inside the production release:
/app/bin/language_app eval 'LanguageApp.Release.backfill_cache_control()'
```

The SQLite database is migrated and seeded automatically on boot: `rel/overlays/bin/server` runs `LanguageApp.Release.setup()` before starting Phoenix. `setup/0` runs migrations and seeds HSK vocabulary + seed stories only when the database is empty, so existing data on the volume is preserved across deploys. Seed media sync to R2 runs in a background task after Phoenix starts, using an R2 manifest cache to skip unchanged files. Session tokens also live in that database, and the signed session cookie is persistent for the same 14-day window, so signed-in users stay signed in across deploys and browser restarts as long as `SECRET_KEY_BASE` is unchanged and the volume is intact.

## 4. Deploy

```bash
flyctl deploy --app bornfluent --config fly.toml --ha=false --yes
```

What happens:
1. Docker build compiles deps, installs Tailwind/esbuild, compiles, builds + digests static assets, assembles OTP release.
2. `/app/bin/server` runs `LanguageApp.Release.setup()` (migrate + seed only if empty) then starts the server with `PHX_SERVER=true`. Seed media sync runs in the background after Phoenix starts listening, so it never blocks health checks.
3. Fly health checks hit `GET /health`, which verifies SQLite connectivity (`200 ok` / `503 unavailable`, plus `X-App-Version`). `GET /ping` returns JSON `{"status":"ok","version":"x.y.z"}` for a quick versioned health check.

Set Fly health check path to `/health` (already in `fly.toml`); `/health` and `/ping` are excluded from forced HTTPS redirects in `config/prod.exs`.

## 5. Domain, TLS, and SEO

**Canonical domain:** `https://bornfluent.app` (with `www.bornfluent.app` permanently redirecting to the apex via `LanguageAppWeb.Plugs.CanonicalHost`).

DNS records currently required at the registrar (Namecheap):

| Type | Host | Value |
| --- | --- | --- |
| A | `@` | `66.241.124.95` |
| AAAA | `@` | `2a09:8280:1::25b:9ac5:0` |
| TXT | `_fly-ownership` | `app-8m2l6r8` |
| CNAME | `www` | `8m2l6r8.bornfluent.fly.dev` |
| TXT | `_fly-ownership.www` | `app-8m2l6r8` |

Fly certificate commands (already created for `bornfluent.app` and `www.bornfluent.app`):

```bash
flyctl certs add bornfluent.app --app bornfluent
flyctl certs add www.bornfluent.app --app bornfluent
flyctl certs check bornfluent.app --app bornfluent
flyctl certs check www.bornfluent.app --app bornfluent
```

- Set the runtime `PHX_HOST` to the new domain. Fly secrets override `[env]` values in `fly.toml`, so if a `PHX_HOST` secret exists, update it (`flyctl secrets set PHX_HOST=bornfluent.app --app bornfluent`) or remove it so the `fly.toml` value applies (`flyctl secrets unset PHX_HOST --app bornfluent`).
- `PHX_HOST = "bornfluent.app"` is set in `fly.toml`; redeploy with `flyctl deploy --app bornfluent --config fly.toml --ha=false --yes`.
- Verify `https://bornfluent.app/robots.txt`, `/sitemap.xml`, `/llms.txt`, `/health`, the marketing page at `/`, and a story page's canonical/OG tags.
- Submit `https://bornfluent.app/sitemap.xml` in Google Search Console.
- Test the social card with a validator (e.g. OpenGraph.xyz / X card validator) using the live URL.
- Ensure HSTS is active (`force_ssl` is enabled in prod) and check no mixed-content warnings.

## 6. Backups (SQLite) & 2 GB volume

The SQLite database lives on the single-attached Fly volume (`/data`). Use both:

1. **Fly volume snapshots:** daily incremental snapshots, default retention 5 days — set retention to 14–30 days (`--snapshot-retention`). Restore with `fly volumes create <name> --snapshot-id <snap> -s 2 --app bornfluent`.
2. **WAL-safe offsite SQLite backups:** `LanguageApp.Backup.Worker` runs daily via Oban cron and executes SQLite `VACUUM INTO` (WAL-safe), then uploads to private R2 under `backups/db/language_app_<timestamp>.sqlite`. Manual run: `mix release.backup` locally, or against a running release use `/app/bin/language_app rpc 'LanguageApp.Backup.run()'` (starts the release applications, including upload dependencies; `eval` does not start them). Restore by downloading the object from R2 and copying it into a new volume before starting the app.
3. **Capacity:** Russian, Spanish, and French content add starter dictionary entries/forms, stories, and media in R2 (not the volume); Spanish adds 549 entries, 3,971 forms, 37 stories, and ~50 MB of committed clips under `priv/static/uploads/es/seed/` synced to R2 as `es/seed/...`, and French adds 520 entries, 4,685 forms, 19 stories, and ~31 MB of committed clips (1,516 MP3s + 19 SVG covers) under `priv/static/uploads/fr/seed/` synced to R2 as `fr/seed/...`. Per-user progress is the main DB growth driver. Keep the volume at 2 GB headroom and monitor disk usage; never run `mix ecto.reset` or destroy the volume in production. R2 media fits comfortably in the free tier (10 GB, ~1M Class A / 10M Class B operations); Russian, Spanish, and French media sync in the background on boot.
4. **Single-node caveat:** a volume cannot attach to multiple Machines. HA would require LiteFS/replication or Managed Postgres; current single-node SQLite is an explicit accepted trade-off.

Verify restore at least once: restore a snapshot or R2 backup to a new volume, point a staging machine at it, and confirm stories/users load.

## 7. Monitoring & operations

- Fly logs: `flyctl logs`
- Health: `flyctl checks list` (ensure `/health` is green)
- Set up an external uptime monitor against `/health` and optionally error tracking (Sentry/Bugsnag) via logger backend.
- Review provider dashboards/budget alerts for DeepSeek/Azure/R2 and TonePerfect credits (Starter $10/2,500 credits; 1 credit per started 15 s; failed/unassessable requests are free). Consider a monthly credit budget alert/admin check; v1 logs/persists `billing.credits` per attempt and emits telemetry.
- Practice operations: telemetry event `[:language_app, :practice, :assess]` (`duration_ms`, `credits`, `status`, `test?`; metadata provider/kind/engine_route/attempt_id) feeds `language_app.practice.assess.*` metrics (`duration_ms`, `credits`, `count`, tags provider/kind). Provider failures (402/429/5xx/timeouts/network errors) log warn/error with `attempt_id` and request id only — never audio, keys, or full provider payloads. There is intentionally no runtime `/v1/status` polling or `Practice.status/0` network call; check TonePerfect vendor status/dashboard externally. Reference pitch contours are dev-only (`mix practice.contours`; Python/librosa never runs in production).
- Rate limiting is single-node ETS (`LanguageApp.RateLimiter`, default 30 Practice assessments / 10 min per user) plus a global 2-slot concurrency gate (`LanguageApp.Practice.Concurrency`, matching TonePerfect's 2 concurrent/account limit). Scale-out toward multiple Fly machines would need a shared limiter; current SQLite single-node MVP is fine.
- Keep `mix precommit` green in CI; dependency updates via `/skill:phx-deps-update`.
- Content pipeline runs are manual/offline; production Oban queues are lightweight.

## 8. Versioning, tags, and health checks

Every merge/push to `main` runs the `release` job after CI quality and tests pass (`.github/workflows/ci.yml`):

- bumps the patch version in `mix.exs` with `mix version.bump` (e.g. `0.1.0` -> `0.1.1`);
- commits the bump as `chore(release): vX.Y.Z [skip ci]`;
- pushes the commit back to `main` and pushes the `vX.Y.Z` git tag.

The release job uses `contents: write` with the repository `GITHUB_TOKEN`; if `main` is branch-protected, allow GitHub Actions to bypass or use a release token. The `[skip ci]` marker prevents the version-bump commit from triggering another release.

Local/manual bumps:

```bash
mix version.bump                 # patch (default)
mix version.bump --part minor
mix version.bump --part major
```

Runtime version endpoint:

```bash
curl -s https://bornfluent.app/ping
# {"status":"ok","version":"0.1.1"}

curl -i https://bornfluent.app/health
# HTTP/2 200
# x-app-version: 0.1.1
# ok
```

The version is read from the OTP application version baked into the release (`LanguageApp.version/0`), so deploying a tagged release makes it visible immediately.

## 9. Rollback

```bash
flyctl releases                 # list releases
flyctl releases rollback <id>   # roll back app image
```

Database migrations are additive; if a rollback requires a schema change, restore the volume snapshot or run `LanguageApp.Release.rollback/2` carefully.
