# Deployment — BornFluent on Fly.io

**Live deployment:** [https://bornfluent.fly.dev](https://bornfluent.fly.dev)

This repo includes production deployment files:

- `Dockerfile` — multi-stage Elixir release build (assets built + digested, OTP release)
- `.dockerignore`
- `fly.toml` — app config (`bornfluent`, region `sin`, port `8080`), HTTP health check at `/health`, persistent volume `data` mounted at `/data`
- `lib/language_app/release.ex` + `rel/overlays/bin/{migrate,server}` — migrations + empty-DB seeding run automatically at boot inside the app machine (with the SQLite volume attached)
- `.env.example` — all environment variables (copy to `.env` for local dev only; prod uses Fly secrets)
- `.github/workflows/ci.yml` — CI running assets build + `mix precommit`

## 1. Create app + volume

The production app already exists as `bornfluent` in org `languageorg` (region `sin`). For a fresh environment:

```bash
flyctl auth login
fly apps create bornfluent --org languageorg
fly volumes create data --region sin --size 1 --app bornfluent
```

The volume `data` is mounted at `/data`. `fly.toml` already declares the mount and sets `DATABASE_PATH=/data/language_app_prod.db`.

## 2. Set production secrets

```bash
flyctl secrets set \
  SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  PHX_HOST="your-domain.example" \
  R2_ACCOUNT_ID="..." \
  R2_BUCKET="..." \
  R2_ACCESS_KEY_ID="..." \
  R2_SECRET_ACCESS_KEY="..."
```

- `PHX_HOST` must be the real public hostname (custom domain or `*.fly.dev`); canonical URLs, sitemap URLs, and Open Graph URLs use it. Update `[env] PHX_HOST` in `fly.toml` for the default `fly.dev` host too.
- `PHX_SERVER=true`, `PORT=8080`, `DATABASE_PATH`, and `POOL_SIZE` are set in `fly.toml`.
- Do not commit secrets; `.env` is ignored and never loaded in production.
- Optional: `PBKDF2_ROUNDS` (integer >= 210000).

## 3. Populate Cloudflare R2 with seed content

Production uses the private R2 bucket for all audio/covers. Before first boot, upload the tracked seed assets to the bucket so `seed/...` keys resolve:

```bash
aws s3 sync priv/static/uploads/seed "s3://$R2_BUCKET/seed" \
  --endpoint-url "https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com"
```

(or use `wrangler r2 object put` / the Cloudflare dashboard). Keep the bucket private — the app serves short-lived presigned URLs.

The SQLite database is migrated and seeded automatically on boot: `rel/overlays/bin/server` runs `LanguageApp.Release.setup()` before starting Phoenix. `setup/0` runs migrations and seeds HSK vocabulary + seed stories only when the database is empty, so existing data on the volume is preserved across deploys.

## 4. Deploy

```bash
flyctl deploy --app bornfluent --config fly.toml --ha=false --yes
```

What happens:
1. Docker build compiles deps, installs Tailwind/esbuild, compiles, builds + digests static assets, assembles OTP release.
2. `/app/bin/server` runs `LanguageApp.Release.setup()` (migrate + seed only if empty) then starts the server with `PHX_SERVER=true`.
3. Fly health checks hit `GET /health`, which verifies SQLite connectivity (`200 ok` / `503 unavailable`).

Set Fly health check path to `/health` (already in `fly.toml`); `/health` is excluded from forced HTTPS redirects in `config/prod.exs`.

## 5. Domain, TLS, and SEO

- Attach a custom domain: `flyctl certs add your-domain.example`, then configure DNS (A/AAAA or CNAME per Fly instructions).
- Update `PHX_HOST` secret (and `fly.toml` env) to the custom domain and redeploy.
- Verify `https://your-domain.example/robots.txt`, `/sitemap.xml`, `/health`, and a story page's canonical/OG tags.
- Submit `https://your-domain.example/sitemap.xml` in Google Search Console.
- Test the social card with a validator (e.g. OpenGraph.xyz / X card validator) using the live URL.
- Ensure HSTS is active (`force_ssl` is enabled in prod) and check no mixed-content warnings.

## 6. Backups (SQLite)

The SQLite database lives on the Fly volume. At minimum take periodic volume snapshots (`flyctl volumes snapshots list data`).

Recommended: continuous replication with Litestream to the same/another R2 bucket. Example sidecar/entrypoint approach:

1. Build or install `litestream` in the image (or run as a separate Fly process/group sharing the volume).
2. `litestream.yml` pointing at `/data/language_app_prod.db` with an R2 S3 replica (`endpoint`, bucket, access key/secret from secrets).
3. Run `litestream replicate` alongside the app (e.g. as a Fly process group), and test restore into a temporary volume before relying on it.

Also verify restore at least once: restore the latest snapshot to a new volume, point a staging machine at it, and confirm stories/users load.

## 7. Monitoring & operations

- Fly logs: `flyctl logs`
- Health: `flyctl checks list` (ensure `/health` is green)
- Set up an external uptime monitor against `/health` and optionally error tracking (Sentry/Bugsnag) via logger backend.
- Review provider dashboards/budget alerts for DeepSeek/Azure/R2.
- Keep `mix precommit` green in CI; dependency updates via `/skill:phx-deps-update`.
- Content pipeline runs are manual/offline; production Oban queues are lightweight.

## 8. Rollback

```bash
flyctl releases                 # list releases
flyctl releases rollback <id>   # roll back app image
```

Database migrations are additive; if a rollback requires a schema change, restore the volume snapshot or run `LanguageApp.Release.rollback/2` carefully.
