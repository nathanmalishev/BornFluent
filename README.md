# BornFluent

[![CI](https://github.com/nathanmalishev/BornFluent/actions/workflows/ci.yml/badge.svg)](https://github.com/nathanmalishev/BornFluent/actions/workflows/ci.yml)

BornFluent is an open-source, mobile-first Mandarin Chinese graded reader built with Elixir, Phoenix LiveView, and SQLite. Read illustrated stories graded by HSK level, listen with synchronized word highlighting, look up vocabulary in context, and review saved words with spaced repetition.

The repository ships with a complete, self-contained demo: **18 stories** (2 per HSK level 1–9), 54 chapters, 316 sentence audio clips, SVG covers, a 11,008-entry HSK 3.0 dictionary, and an offline content pipeline. No API keys or external services are needed to run or explore the app locally.

- **Live demo:** [bornfluent.fly.dev](https://bornfluent.fly.dev)
- **Source:** [github.com/nathanmalishev/BornFluent](https://github.com/nathanmalishev/BornFluent)

## Highlights

- **Library (`/`)**: filter stories by discrete HSK level 1–9, browse covers and chapter counts, and resume reading progress.
- **Immersive reader (`/stories/:id`)**: chapter tabs with prev/next buttons and horizontal swipe; pinyin off/smart/full; English translations; tone colors; adjustable font size; dark/light/warm themes; playback speed; tappable words with definitions and HSK badges; whole-chapter audio player with play/pause, 1-word and 10-word stepping arrows, word-based progress seeking, automatic next-chapter playback, and synchronized word highlighting across the chapter.
- **Vocabulary (`/vocab`)**: saved-word statistics, due-word summaries, status filters, search by Hanzi/pinyin/English, and learning/known/needs-practice tracking.
- **Flashcards (`/vocab/review`)**: up to 50 due words per session with Again/Hard/Good/Easy spaced repetition.
- **Accounts (`/users/register`, `/users/log-in`)**: username + password authentication with protected progress, vocabulary, settings, and account pages.
- **Settings (`/settings`)**: persisted reading and display preferences per user.
- **Content pipeline**: offline HSK vocabulary import and seed restoration, plus an optional provider-backed generation pipeline using DeepSeek for stories/verification and Azure AI Speech for audio and word timings.
- **Private media storage**: short-lived HMAC-signed local URLs in development/test; Cloudflare R2 with SigV4 presigned GET/PUT URLs in production. No public bucket URLs; uploads are never served as unauthenticated static files.

## Tech stack

- **Web:** Elixir, Phoenix 1.8, Phoenix LiveView 1.2, Bandit, Tailwind CSS v4, esbuild, colocated LiveView JS hooks
- **Database:** SQLite via `ecto_sqlite3` in WAL mode; Oban with the SQLite engine
- **Auth:** PBKDF2 password hashing and database-backed session tokens
- **Content providers:** DeepSeek (generation + independent AI verification) and Azure AI Speech (TTS + word-boundary timings), both behind behaviours with deterministic fakes for tests
- **Deployment:** Docker and Fly.io (`fly.toml`, `Dockerfile`, release scripts)
- **CI:** GitHub Actions (format, warnings-as-errors compile, dependency check, asset build, tests)

## Quick start

**Requirements:** Elixir `~> 1.17` with a compatible Erlang/OTP. Python 3 is only needed if you regenerate audio/content. No SQLite server or Node.js is required.

```bash
git clone https://github.com/nathanmalishev/BornFluent.git
cd BornFluent
mix setup       # deps.get, ecto.setup (create + migrate + seeds), assets.setup, assets.build
mix phx.server  # http://localhost:4000
```

`mix setup` seeds everything offline from committed fixtures — no `.env`, API keys, or network calls are needed:

1. Imports `priv/data/hsk_words.json` into `dictionary_entries` (11,092 source records → 11,008 unique entries).
2. Restores the 18 seed stories from `priv/repo/seed_data/stories.json`. Audio and covers live under `priv/static/uploads/seed/` and are served through short-lived signed `/uploads/seed/...` URLs.

There is **no seeded user account or password**. Create your own account at [`/users/register`](http://localhost:4000/users/register).

To reset the local database and re-seed (destructive for local dev data):

```bash
mix ecto.reset
```

For a guided browser walkthrough, see [`docs/MANUAL_VERIFICATION.md`](docs/MANUAL_VERIFICATION.md).

## Configuration

Values are never committed. A local `.env` is git-ignored and loaded by `config/runtime.exs` via Dotenvy when present (existing shell variables take precedence). The app and offline seeding run without any of these variables.

### Optional content generation / verification

Required only for `mix content.generate_stories`:

- `DEEPSEEK_API_KEY`
- `DEEPSEEK_BASE_URL` (default `https://api.deepseek.com`)
- `DEEPSEEK_MODEL` (default `deepseek-flash`)
- `DEEPSEEK_VERIFIER_MODEL` (default `deepseek-v4-pro`)
- `AZURE_SPEECH_KEY`
- `AZURE_SPEECH_REGION`
- `AZURE_SPEECH_VOICE` (default `zh-CN-XiaoxiaoNeural`)
- `AZURE_TTS_SCRIPT` (optional override for `scripts/azure_tts_timing.py`)

### Production runtime

Required by the production release:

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

Production requires all four `R2_*` variables and refuses to boot if any are missing. The R2 bucket is private; there is no `R2_PUBLIC_BASE_URL` configuration. See [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) for the full Fly.io launch checklist.

For local development, copy `.env.example` to `.env` and fill in values as needed (never commit `.env`).

### Test-only

- `MIX_TEST_PARTITION`
- `R2_LIVE_TEST=1` (runs the opt-in live R2 integration test; requires real `R2_*` credentials)

## Content commands

```bash
# Import/upsert HSK vocabulary (idempotent; verifies counts by default)
mix content.import_hsk

# Regenerate seed stories with the real paid pipeline (DeepSeek + Azure)
mix content.generate_stories --levels 1-9 --count 2
```

`mix content.generate_stories` supports `--levels`, `--count`, `--force`, `--manifest`, `--concurrency`, `--story-concurrency`, and `--max-attempts`. Without `--force`, slots already present in the committed manifest are skipped without API calls; with the current manifest, `--levels 1-9 --count 2` reports all 18 slots skipped.

`mix setup` and `mix ecto.reset` run `priv/repo/seeds.exs`, which re-imports the HSK dictionary and restores the saved manifest offline. Pipeline stages, validation rules, verification policy, seed counts, and licensing are documented in [`docs/CONTENT.md`](docs/CONTENT.md).

## Storage

All media is private in both development and production:

- **Development/test:** `LanguageApp.Storage.Local` writes files under `priv/static/uploads` and returns short-lived HMAC-signed `/uploads/<key>?expires=...&signature=...` GET/PUT URLs. Expired, tampered, wrong-method, and content-type-mismatched requests are rejected with `403`. Signed GETs support Range requests for audio playback.
- **Production:** `LanguageApp.Storage.R2` uses a private Cloudflare R2 bucket and SigV4 presigned GET/PUT URLs (default one-hour TTL). Server-side uploads/deletes call the R2 S3-compatible API directly.

## Testing and checks

```bash
mix test                      # ExUnit + LiveView tests; fake providers, no paid API calls
mix format --check-formatted  # formatting check
mix compile --warnings-as-errors
mix precommit                 # compile --warnings-as-errors, deps.unlock --unused, format, test
```

`mix test` uses the git-ignored SQLite test database `language_app_test.db` and does not call real LLM/TTS/storage APIs. Note that `mix precommit` runs `format` and `deps.unlock --unused`, so it may modify files in the working tree.

Focused storage checks:

```bash
mix test test/language_app/storage_test.exs test/language_app/storage/r2_test.exs test/language_app/storage/sig_v4_test.exs
mix test test/mix/tasks/content_tasks_test.exs

# Opt-in live R2 bucket check (real credentials required; excluded by default)
R2_LIVE_TEST=1 mix test test/language_app/storage/r2_live_test.exs
```

GitHub Actions runs compile, format, dependency, asset, and test checks on pushes to `main`/`master` and on pull requests.

## Project structure

```text
lib/language_app/          Contexts and domain logic
  accounts.ex              Users, sessions, registration/login
  library.ex               Stories, chapters, sentences, tokens, progress
  vocabulary.ex            Dictionary entries, saved words, SRS
  content/                 HSK import, generation pipeline, validation, verifier, TTS, Oban workers
  storage.ex               Storage behaviour + Local and R2 adapters
lib/language_app_web/      Phoenix endpoint, router, LiveViews, components, controllers
priv/data/                 HSK vocabulary dataset and attribution
priv/repo/seed_data/       Committed seed story manifest
priv/static/uploads/seed/  Committed seed audio and SVG covers
test/                      ExUnit, LiveView, storage, pipeline, and journey tests
docs/                      Content, verification, and maintainer documentation
scripts/                   Azure TTS timing helper
```

## Deployment

The repository includes a production-ready Docker/Fly.io setup (`fly.toml`, `Dockerfile`, and `rel/overlays/bin/*`). The reference app is deployed at [bornfluent.fly.dev](https://bornfluent.fly.dev) with SQLite on a persistent Fly volume mounted at `/data` and media in a private R2 bucket. Fly health checks use `GET /health`, which verifies SQLite connectivity. See [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) for the full checklist.

To self-host on Fly.io:

```bash
fly apps create <your-app-name>
fly volumes create data --region <region> --size 1 --app <your-app-name>
fly secrets set --app <your-app-name> \
  SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  R2_ACCOUNT_ID=... \
  R2_BUCKET=... \
  R2_ACCESS_KEY_ID=... \
  R2_SECRET_ACCESS_KEY=...
fly deploy --app <your-app-name> --config fly.toml --ha=false --yes
```

Update `app`, `primary_region`, and `PHX_HOST` in `fly.toml` for your deployment. On boot, `rel/overlays/bin/server` runs `LanguageApp.Release.setup/0` (migrations, plus offline seeding only when the database is empty) before starting Phoenix. Existing data is preserved across deploys.

The release image does not copy `scripts/` or install Python, so content generation tasks are intended to run locally or in CI, not inside the web container.

## Contributing

Contributions are welcome — bug reports, documentation fixes, tests, accessibility improvements, and new features. This is an open-source project and we want it to be easy to get started with.

1. **Start with an issue or discussion.** For anything beyond a small fix, open an issue describing the problem or proposal so the approach can be agreed before implementation.
2. **Fork and branch.** Keep changes focused and avoid unrelated formatting churn.
3. **Set up locally.** Run `mix setup`, then verify with `mix test`, `mix format --check-formatted`, and `mix compile --warnings-as-errors`.
4. **Include tests and docs.** Add or update ExUnit/LiveView tests for behavior changes and update relevant docs under `docs/`.
5. **Never commit secrets or generated local state.** Do not commit `.env`, API keys, `language_app_*.db`, or local uploads outside the seeded fixtures.
6. **Open a pull request.** Describe the motivation, the changes, how you tested them, and any follow-up work. CI must be green.

For security issues (especially credential leaks or auth/storage bugs), report them privately to the maintainers instead of opening a public issue with exploit details.

## Roadmap and known limitations

- Traditional Chinese display, user-submitted custom stories (text/photo import/OCR), AI conversation/pronunciation practice, and monetization are not implemented.
- No content-admin UI exists; seed generation runs via mix tasks, and Oban workers are implemented and tested but not exposed through a UI.
- Stories and audio are verified automatically, not by a human/native-speaker reviewer; spot-check content periodically.
- Local dev/test storage uses HMAC-signed short-lived URLs; production R2 requires real credentials and can be verified with the opt-in `R2_LIVE_TEST=1` integration test against a live private bucket.
- Audio playback and word-highlighting synchronization require a real browser check, especially on iOS Safari (autoplay/gesture restrictions).
- No password-reset/email flow, offline app shell, or in-app attribution/licensing screen yet; installable icons/manifest metadata are included.
- Several seed story English titles repeat across HSK levels; identify stories by Chinese title, HSK level, or id.

## License and attribution

This repository is open source and contributions are welcome. Third-party data, audio generation tooling, and assets keep their own licenses and attribution requirements:

- **HSK 3.0 vocabulary terms/pinyin/POS/traditional forms:** [`ivankra/hsk30`](https://github.com/ivankra/hsk30), MIT.
- **English definitions:** [CC-CEDICT](https://www.mdbg.net/chinese/dictionary?page=cc-cedict), **CC BY-SA 4.0** — attribution, license link, indication of changes, and share-alike apply to derived dictionary data.
- **Frequency ranks:** [`drkameleon/complete-hsk-vocabulary`](https://github.com/drkameleon/complete-hsk-vocabulary), MIT.
- **Full notices and required attribution text:** [`priv/data/ATTRIBUTION.md`](priv/data/ATTRIBUTION.md)
- **Vocabulary dataset notes and source snapshots:** [`priv/data/README.md`](priv/data/README.md)
- **Azure TTS timing script notes:** [`scripts/README_AZURE_TTS.md`](scripts/README_AZURE_TTS.md)

The CC-CEDICT attribution and license notice must be surfaced in any application or distribution that uses the derived dictionary data. See [`docs/CONTENT.md`](docs/CONTENT.md) for the complete content provenance and licensing summary.

## Documentation

- [Manual verification guide](docs/MANUAL_VERIFICATION.md) — browser walkthrough, DOM checks, and storage/deployment smoke checks
- [Deployment guide](docs/DEPLOYMENT.md) — Fly.io setup, secrets, R2 seeding, backups, and launch checklist
- [Content pipeline and licensing](docs/CONTENT.md) — seed data, generation, validation, verification, and audio timing contracts
- [Maintainer setup checklist](docs/OWNER_TASKS.md) — provider accounts, deployment setup, and project decisions
- [HSK vocabulary data notes](priv/data/README.md)
- [Attribution and licenses](priv/data/ATTRIBUTION.md)
- [Azure TTS timing script notes](scripts/README_AZURE_TTS.md)

## Acknowledgements

BornFluent is built with the Elixir and Phoenix communities' open-source tools, including Phoenix, Phoenix LiveView, Ecto, SQLite, Oban, Tailwind CSS, Heroicons, and Req. Thank you to the maintainers and contributors of the HSK/CC-CEDICT data projects listed above.
