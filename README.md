# LanguageApp — Mandarin Graded Reader

A mobile-first Mandarin Chinese graded-reading web app (MVP): browse illustrated stories graded by HSK level, read and listen with synchronized word highlighting, save vocabulary, and review with spaced-repetition flashcards.

The repo currently ships the MVP with **18 seeded stories** (2 per HSK level 1–9), each with 3 chapters, sentence audio, word timings, and SVG covers. The full content-generation pipeline and provider adapters are implemented behind fakeable behaviours.

## MVP features

- **Library (`/`)**: discrete HSK 1–9 filter pills, 2-column story grid, covers, chapter counts, and "Continue" progress for signed-in users.
- **Reader (`/stories/:id`)**: chapter tabs; pinyin off/smart/full; English translations; tone colors; four font sizes; dark/light/warm themes; playback speed; tappable words with definitions, pinyin and HSK badge; mark learning/known/needs practice; sentence audio player with play/pause, previous/next, seeking, speed, auto-advance, and synchronized word highlighting.
- **Vocabulary (`/vocab`)**: due-word summary, saved-word stats, status filters, search by Hanzi/pinyin/English, and known/needs-practice actions.
- **Flashcards (`/vocab/review`)**: up to 50 due words per session, reveal, and Again/Hard/Good/Easy spaced-repetition scheduling.
- **Settings (`/settings`)**: persisted reader/display preferences per user.
- **Account (`/account`)**: username/password registration, login, logout, protected routes, and learning stats.
- **Content**: offline HSK 3.0 import and seed-manifest restore; DeepSeek story generation, deterministic validation, independent AI verification, Azure Speech TTS with word timings, and deterministic SVG covers.
- **Storage**: signed local URLs in dev/test; Cloudflare R2 private bucket with SigV4 presigned GET/PUT URLs in production.

## Stack and decisions

- **Web**: Elixir, Phoenix 1.8, Phoenix LiveView 1.2, Bandit, Tailwind CSS v4, esbuild, colocated LiveView JS hooks.
- **Database**: SQLite (`ecto_sqlite3`) in WAL mode; Oban with the SQLite engine. Single-node MVP; no Postgres or database server required.
- **Auth**: username + password only (no email, no password-reset flow), PBKDF2 password hashing, database-backed session tokens.
- **HSK grading**: discrete HSK 3.0 levels 1–9 (no grouped bands, no HSK 0). The official combined HSK 7–9 list is split deterministically by frequency into 7/8/9; see [`priv/data/README.md`](priv/data/README.md).
- **Content providers**: DeepSeek for generation and independent AI verification; Azure AI Speech (`zh-CN-XiaoxiaoNeural`, via `scripts/azure_tts_timing.py`) for MP3 + word-boundary timings. Both sit behind behaviours with fakes used in tests.
- **Content review**: fully automated (deterministic validator + independent AI verifier); no human review gate. See [`docs/CONTENT.md`](docs/CONTENT.md).
- **Storage**: short-lived HMAC-signed `/uploads/...` URLs in dev/test; private R2 bucket with short-lived SigV4 presigned URLs in production. No public bucket URL is used; uploads are never served as unauthenticated static files.
- **Deployment**: Fly.io app `bornfluent` (org `languageorg`, region `sin`) with `fly.toml`, `Dockerfile`, and release scripts committed; SQLite runs on a persistent Fly volume mounted at `/data`, and seed media is stored in the private R2 bucket.
- **Language display**: Simplified Chinese only; Traditional display and other extended features are deferred to phase 2.

## Quickstart

Requirements: Elixir `~> 1.17` with a compatible Erlang/OTP, and Python 3 only if you regenerate audio/content. No database server and no Node.js are required.

```bash
mix setup       # deps.get, ecto.setup (create + migrate + seeds), assets.setup, assets.build
mix phx.server  # http://localhost:4000
```

`mix setup` seeds offline from committed fixtures — no `.env`, API keys, or network calls are needed:

1. Imports `priv/data/hsk_words.json` into `dictionary_entries` (11,092 source records → 11,008 unique entries).
2. Restores the 18 seed stories from `priv/repo/seed_data/stories.json`; audio and covers live under `priv/static/uploads/seed/` and are served through short-lived signed `/uploads/seed/...` URLs.

To reset the local database and re-seed (destructive for local dev data):

```bash
mix ecto.reset
```

There is **no seeded user account or password**. Register at `http://localhost:4000/users/register`.

Start the manual browser walkthrough: [`docs/MANUAL_VERIFICATION.md`](docs/MANUAL_VERIFICATION.md).

## Environment variables

Values are never committed or documented here. A local `.env` is git-ignored and is loaded by `config/runtime.exs` via Dotenvy when present (without overriding variables already set in the environment). The app and offline seeding run without any of these.

**Content generation / verification**

- `DEEPSEEK_API_KEY`
- `DEEPSEEK_BASE_URL` (default `https://api.deepseek.com`)
- `DEEPSEEK_MODEL` (default `deepseek-flash`)
- `DEEPSEEK_VERIFIER_MODEL` (default `deepseek-v4-pro`)
- `AZURE_SPEECH_KEY`
- `AZURE_SPEECH_REGION`
- `AZURE_SPEECH_VOICE` (default `zh-CN-XiaoxiaoNeural`)
- `AZURE_TTS_SCRIPT` (optional override for `scripts/azure_tts_timing.py`)

**Production runtime**

- `SECRET_KEY_BASE`
- `PHX_HOST`
- `DATABASE_PATH`
- `POOL_SIZE`
- `PORT`
- `PHX_SERVER`
- `DNS_CLUSTER_QUERY`
- `R2_ACCOUNT_ID`
- `R2_BUCKET`
- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`

**Test only**

- `MIX_TEST_PARTITION`
- `R2_LIVE_TEST` (set to `1` to run the opt-in live R2 integration test; requires real `R2_*` credentials)

The production runtime requires the four `R2_*` variables and raises on boot if any are missing; the bucket is private and there is no `R2_PUBLIC_BASE_URL` configuration. See [`docs/OWNER_TASKS.md`](docs/OWNER_TASKS.md) for owner account setup.

## Seeding and content commands

```bash
# Import/upsert HSK vocabulary (idempotent; verifies DB counts by default)
mix content.import_hsk

# Regenerate seed stories with the real paid pipeline (DeepSeek + Azure)
mix content.generate_stories --levels 1-9 --count 2
```

`mix content.generate_stories` options include `--levels`, `--count`, `--force`, `--manifest`, `--concurrency`, `--story-concurrency`, and `--max-attempts`. Without `--force`, slots already present in `priv/repo/seed_data/stories.json` are skipped without API calls. With the current manifest, `--levels 1-9 --count 2` skips all 18 slots. `--force` regenerates them in place and requires the provider keys above plus Python 3.

`mix setup` and `mix ecto.reset` run `priv/repo/seeds.exs`, which re-imports HSK and restores the saved manifest offline. Pipeline stages, validation rules, verification policy, seed counts, and licensing are documented in [`docs/CONTENT.md`](docs/CONTENT.md).

## Tests and checks

```bash
mix test                     # ExUnit + LiveView tests; fake providers, no paid API calls
mix format --check-formatted # formatting check
mix precommit                # compile --warnings-as-errors, deps.unlock --unused, format, test
```

`mix test` uses the git-ignored SQLite test database `language_app_test.db` and does not call real LLM/TTS/storage APIs. The live R2 integration test is excluded by default; run it explicitly with `R2_LIVE_TEST=1` and real `R2_*` credentials for a live private bucket (see below). Note that `mix precommit` runs `format` and `deps.unlock --unused`, so it may modify files in the working tree.

Useful focused checks:

```bash
mix test test/language_app/storage_test.exs test/language_app/storage/r2_test.exs test/language_app/storage/sig_v4_test.exs
mix test test/mix/tasks/content_tasks_test.exs

# Opt-in live R2 bucket check (real credentials required; not run by default)
R2_LIVE_TEST=1 mix test test/language_app/storage/r2_live_test.exs
```

For browser-based verification, browser/DOM hints, expected content counts, and known limitations, see [`docs/MANUAL_VERIFICATION.md`](docs/MANUAL_VERIFICATION.md).

## Known limitations / phase 2

- Traditional Chinese display, user-supplied custom stories (text/photo import/OCR), AI conversation practice, and monetization are not implemented.
- No content-admin UI exists; seed generation runs via mix tasks, and Oban workers for generation/audio/verification are implemented and tested but not exposed through a UI.
- Stories are verified automatically, not by a native-speaker/human reviewer; occasional issues can remain (spot-check content periodically).
- Local dev/test storage uses HMAC-signed short-lived `/uploads/...` GET/PUT URLs (unauthenticated or expired URLs are rejected). Production R2 presigned URLs require real credentials; an opt-in live integration test exists (`R2_LIVE_TEST=1 mix test test/language_app/storage/r2_live_test.exs`) but still requires an operator-supplied live private bucket to run.
- Audio playback and highlighting sync must be verified in a real browser, especially on iOS Safari (gesture/autoplay restrictions).
- No password-reset/email flow, no PWA/offline app shell, and no in-app attribution/licensing screen yet (notices are in [`priv/data/ATTRIBUTION.md`](priv/data/ATTRIBUTION.md)).

## Documentation and attribution

- Manual verification guide: [`docs/MANUAL_VERIFICATION.md`](docs/MANUAL_VERIFICATION.md)
- Content pipeline, seed data, and licensing notes: [`docs/CONTENT.md`](docs/CONTENT.md)
- Owner setup tasks, credentials, and decisions: [`docs/OWNER_TASKS.md`](docs/OWNER_TASKS.md)
- HSK vocabulary data notes: [`priv/data/README.md`](priv/data/README.md)
- Required licenses and attribution notices: [`priv/data/ATTRIBUTION.md`](priv/data/ATTRIBUTION.md) (HSK 3.0 terms from `ivankra/hsk30` MIT; definitions from CC-CEDICT CC BY-SA 4.0; frequency ranks from `drkameleon/complete-hsk-vocabulary` MIT)
- Azure TTS timing script notes: [`scripts/README_AZURE_TTS.md`](scripts/README_AZURE_TTS.md)

## Production deployment (Fly.io)

The committed `fly.toml` + `Dockerfile` + `rel/overlays/bin/server` define the production deployment:

- App: `bornfluent` (org `languageorg`, primary region `sin`), URL `https://bornfluent.fly.dev`
- Database: SQLite on a 1 GB Fly volume named `data`, mounted at `/data`, `DATABASE_PATH=/data/language_app_prod.db`
- Boot: `rel/overlays/bin/server` runs `LanguageApp.Release.setup()` (migrations, plus offline HSK/story seeding only when the database is empty) before starting Phoenix with `PHX_SERVER=true`
- Media: private Cloudflare R2 bucket (`R2_*` secrets below), with seed assets under `seed/...`
- Non-secret config lives in `fly.toml` (`[env]`, `[http_service]`, `[[mounts]]`, `[[vm]]`)

One-time setup (owner machine):

```bash
fly apps create bornfluent --org languageorg
fly volumes create data --region sin --size 1 --app bornfluent
fly secrets import --app bornfluent --stage   # pipe NAME=VALUE lines from your secret store/.env
fly deploy --app bornfluent --config fly.toml --ha=false --yes
```

Required production secrets (never commit these):

- `SECRET_KEY_BASE` — `mix phx.gen.secret`
- `R2_ACCOUNT_ID`
- `R2_BUCKET`
- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`

Optional (only if running content generation in production; not needed to serve seeded content): `DEEPSEEK_API_KEY`, `DEEPSEEK_BASE_URL`, `DEEPSEEK_MODEL`, `DEEPSEEK_VERIFIER_MODEL`, `AZURE_SPEECH_KEY`, `AZURE_SPEECH_REGION`, `AZURE_SPEECH_VOICE`. Note the release image does not copy `scripts/` or install Python, so generation tasks are intended to run locally/CI, not in the web container.

After deploying, `mix release` runs `LanguageApp.Release.setup()` on the mounted volume; existing data is preserved because seeding only runs when the database is empty.
