# BornFluent

[![CI](https://github.com/nathanmalishev/BornFluent/actions/workflows/ci.yml/badge.svg)](https://github.com/nathanmalishev/BornFluent/actions/workflows/ci.yml)
[![Live demo](https://img.shields.io/badge/live%20demo-bornfluent.app-E85A2A)](https://bornfluent.app)

**Try it live:** [https://bornfluent.app](https://bornfluent.app)

BornFluent is a source-available, mobile-first graded reader for Mandarin Chinese, Russian, Spanish, and French built with Elixir, Phoenix LiveView, and SQLite. Read illustrated stories graded by HSK/CEFR level, listen with synchronized word highlighting, look up vocabulary in context, and review saved words with spaced repetition.

The repository ships with a complete, self-contained demo: **156 Chinese stories** across HSK levels 1–9 (310 chapters, with sentence, chapter and standalone word audio clips), an 11,008-entry HSK 3.0 dictionary, plus curated Russian (19 stories), Spanish (37 stories, 549-entry dictionary), and French (19 stories, 520-entry dictionary / 4,685 inflected forms) starter fixtures across CEFR A1–C2, with covers and audio. Coverage of the HSK vocabulary pool is reported by `mix content.coverage`, and the Spanish seed stories cover all 549 Spanish dictionary entries at or below their CEFR level. No API keys or external services are needed to run or explore the app locally.

- **Live demo:** [bornfluent.app](https://bornfluent.app)
- **Source:** [github.com/nathanmalishev/BornFluent](https://github.com/nathanmalishev/BornFluent)

## Highlights

- **Languages (`/zh`, `/ru`, `/es`, `/fr`, default `/`)**: first-time visitors choose Mandarin Chinese, Russian, Spanish, or French on a dedicated onboarding screen (`/welcome`); the choice is remembered and can be changed anytime in Settings (`/settings`). Tone-only tools are hidden for Russian, Spanish, and French; the listening game and number games work for Chinese, Spanish, and French. French has no reading-aid/pinyin overlay (French orthography already carries accents). Existing Chinese URLs/content remain unchanged. See [`docs/CONTENT.md`](docs/CONTENT.md) for Russian/Spanish/French vocabulary and seed notes (all three starter fixtures are curated offline content).
- **Library (`/`)**: filter stories by discrete HSK level 1–9 (or CEFR A1–C2 for Russian, Spanish, and French), browse covers and chapter counts, and resume reading progress.
- **Immersive reader (`/stories/:id`)**: chapter tabs with prev/next buttons and horizontal swipe; pinyin off/smart/full; English translations; tone colors; adjustable font size; soft white/dark/warm themes; playback speed; tappable words with definitions and HSK badges; whole-chapter audio player with play/pause, 1-word and 10-word stepping arrows, word-based progress seeking, automatic next-chapter playback, and synchronized word highlighting across the chapter.
- **Vocabulary (`/vocab`)**: saved-word statistics, due-word summaries, status filters, search by Hanzi/pinyin/English, and learning/known/needs-practice tracking.
- **Flashcards (`/vocab/review`)**: up to 50 due words per session with Again/Hard/Good/Easy spaced repetition and Read / Listen / Both study modes. Word audio uses standalone per-word clips (with legacy sentence-clip and browser speech-synthesis fallbacks), and cards can replay the original reference sentence where the learner heard the word; imported words without a reference sentence omit sentence playback.
- **Accounts (`/users/register`, `/users/log-in`)**: username + password authentication with protected progress, vocabulary, settings, and account pages.
- **Settings (`/settings`)**: persisted reading and display preferences per user.
- **Custom stories (`/custom`) & community (`/community`)**: signed-in learners agree to the custom-story Terms of Service, then use a 3-step wizard: choose a story kind (**Prompt**, **Custom Word List**, or **Known Word List only**) → enter details (optional **Story** vs **Dialogue** format, story name, HSK preference, vocabulary preference, main narrator voice — other character voices are chosen randomly with gender-aware role matching) → view **Your custom stories** with live generation status. Custom word/phrase pools are unlimited in size and any HSK level; phrases that tokenize into known HSK words such as 对了 are accepted, unrecognized words are discarded and listed below the input instead of blocking submission, and higher-level words get a non-blocking HSK suggestion. For every custom word-list story the selected words are the **primary mandate**: the generator builds the plot around as many selected words as possible, generates three candidates and picks the one with the highest selected-word coverage, and never fails merely because a selected or generated word is above the chosen HSK level or not in the dictionary. In “My Word List only”, learners can optionally pick one or more vocabulary categories (tags) so the story is generated from those categories' words instead of the entire saved word list; the selected categories are persisted on the request and restored through the wizard URL. Generation runs through Oban (story draft, voice with default-voice fallback, AI verification, auto-publish) and published stories appear in the community browser, where signed-in learners can upvote them (one toggleable upvote per user and story). Reading or listening to community-generated stories also requires accepting the custom-story terms (persisted per user, or per session for guests).
- **Content pipeline**: offline HSK vocabulary import and seed restoration, plus an optional provider-backed generation pipeline using DeepSeek for stories/verification and Azure AI Speech for sentence audio, standalone per-word audio, and word timings. `mix content.publish` generates the next stories per HSK level, updates the manifest/assets, and deploys to Fly; boot sync restores only new stories and uploads missing media to R2 automatically. Standalone clips for the full HSK dictionary have been generated under `priv/static/uploads/seed/audio/words/` and are used by flashcards and the tone guesser; `mix content.generate_word_audio --all --prefix seed` regenerates or backfills missing clips.
- **Private media storage**: short-lived HMAC-signed local URLs in development/test; Cloudflare R2 with SigV4 presigned GET/PUT URLs in production. No public bucket URLs; uploads are never served as unauthenticated static files.

## Tech stack

- **Web:** Elixir, Phoenix 1.8, Phoenix LiveView 1.2, Bandit, Tailwind CSS v4, esbuild, colocated LiveView JS hooks
- **Database:** SQLite via `ecto_sqlite3` in WAL mode; Oban with the SQLite engine
- **Auth:** PBKDF2 password hashing, database-backed 14-day session tokens, and a matching persistent 14-day signed session cookie (so logins survive deployments and browser restarts)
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
2. Restores the 156 seed stories from `priv/repo/seed_data/stories.json`. Audio and covers live under `priv/static/uploads/seed/` and are served through short-lived signed `/uploads/seed/...` URLs.
3. Ships standalone pronunciation clips for the HSK dictionary under `priv/static/uploads/seed/audio/words/` (one deterministic-hash MP3 per word, ~11,000 clips / ~112 MB). `mix setup` and release boot link every dictionary entry that has a committed clip, so flashcards and the tone guesser use pregenerated audio for the whole dictionary. The full dictionary backfill is reproducible with `mix content.generate_word_audio --all --prefix seed --concurrency 8` (requires a seeded dictionary and Azure Speech credentials).
4. Imports and restores the Russian, Spanish, and French starter fixtures when present (`priv/data/{ru,es,fr}/words.json`; `priv/repo/seed_data/{ru,es,fr}/stories.json`). Spanish commits 549 dictionary entries / 3,971 forms, 37 stories, 37 SVG covers, and 2,175 MP3 clips under `priv/static/uploads/es/seed/` (word, number, target/English sentence, and chapter audio). All Spanish standalone word/number clips use the pinned default female voice `es-ES-ElviraNeural`; `scripts/es_generate_audio.py` reproduces the committed offline audio with `edge-tts`. French commits 520 dictionary entries / 4,685 inflected forms (CEFR A1 271, A2 71, B1 54, B2 33, C1 47, C2 44), 19 stories across 57 chapters (4/3/3/3/3/3 distribution per level), 19 SVG covers, and 1,516 MP3 clips under `priv/static/uploads/fr/seed/` (520 word, 369 number, 285 French + 285 English sentence, and 57 chapter clips). All French standalone word/number clips use the pinned default female voice `fr-FR-DeniseNeural`; `scripts/fr_generate_audio.py` reproduces the committed offline audio with `edge-tts`.

`mix setup` intentionally creates **no user accounts**. For local manual testing you can seed deterministic accounts on top of the content seed:

```bash
mix dev.seed
```

This is idempotent and refuses to run in production. Newly created local accounts use password `password1234`; existing accounts keep their current password:

- `learner` — fresh empty account for testing empty/registration states
- `learner_active` — populated account with accepted custom-story terms, sample vocabulary (known/learning/practice/saved, including due words), one story in progress, one completed story, and non-default reader settings
- `demo` — mobile API/contract demo account (default settings, terms accepted, 150 credits, sample vocabulary with deterministic due dates, and progress for manifest stories 1 and 2)
- `demo_writer` — author of the seeded published community story (`你好！`)

The `/api/v1` mobile API (bearer auth, catalog/dictionary, public Range-capable media, sync, community, custom stories, listening, and speaking practice) is available alongside the web app. The mobile contract suite can be run against a seeded dev server:

```bash
mix dev.seed
PRACTICE_ENABLED=false PORT=4010 mix phx.server
cd /Users/nathan/coding/language_device/app && API_BASE_URL=http://localhost:4010 npm run test:contract
```

You can also create your own account at [`/users/register`](http://localhost:4000/users/register). New workmux worktrees run `mix setup` and `mix dev.seed` automatically via [`.workmux.yaml`](.workmux.yaml) so each worktree has its own seeded SQLite database. For an existing worktree that is already set up, run `mix dev.seed` alone to add accounts and missing content incrementally without rebuilding existing stories or clearing reading progress.

To reset the local database and re-seed (destructive for local dev data):

```bash
mix ecto.reset
mix dev.seed  # optional: recreate the local dev accounts
```

For a guided browser walkthrough, see [`docs/MANUAL_VERIFICATION.md`](docs/MANUAL_VERIFICATION.md).

## Configuration

Values are never committed. A local `.env` is git-ignored and loaded by `config/runtime.exs` via Dotenvy when present (existing shell variables take precedence). The app and offline seeding run without any of these variables.

### Optional content generation / verification

Required only for `mix content.generate_stories` / `mix content.publish`:

- `DEEPSEEK_API_KEY`
- `DEEPSEEK_BASE_URL` (default `https://api.deepseek.com`)
- `DEEPSEEK_MODEL` (default `deepseek-flash`)
- `DEEPSEEK_VERIFIER_MODEL` (default `deepseek-v4-pro`)
- `AZURE_SPEECH_KEY`
- `AZURE_SPEECH_REGION`
- `AZURE_SPEECH_VOICE` (default `zh-CN-XiaoxiaoNeural`)
- `AZURE_TTS_SCRIPT` (optional override for `scripts/azure_tts_timing.py`)

### Admin portal

- `ADMIN_PREFIX` (default `admin`) — single-segment URL prefix for the admin portal (for example `/admin`).
- `ADMIN_USERNAME` / `ADMIN_PASSWORD` — required HTTP Basic Auth credentials. When either is missing or blank, admin requests are denied with 401.

The portal at `/<ADMIN_PREFIX>` is protected by HTTP Basic Auth only (no learner account login), and shows an overview dashboard, a user directory with per-user reading/vocabulary detail, the official Oban Web dashboard embedded at `/<ADMIN_PREFIX>/oban`, and (when `dev_routes` is enabled) embedded LiveDashboard and Swoosh mailbox views with the admin navigation kept alongside.

### Production runtime

Required by the production release:

- `SECRET_KEY_BASE`
- `PHX_HOST`
- `DATABASE_PATH`
- `POOL_SIZE`
- `PORT`
- `PHX_SERVER`
- `DNS_CLUSTER_QUERY`
- `ADMIN_USERNAME`
- `ADMIN_PASSWORD`
- `TURNSTILE_SITE_KEY`
- `TURNSTILE_SECRET_KEY`
- `R2_ACCOUNT_ID`
- `R2_BUCKET`
- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`

Production requires all four `R2_*` variables and both `TURNSTILE_*` variables, and refuses to boot if required values are missing. Set `ADMIN_USERNAME` and `ADMIN_PASSWORD` to enable the admin portal; without them admin requests receive 401. The R2 bucket is private; there is no `R2_PUBLIC_BASE_URL` configuration. See [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) for the full Fly.io launch checklist.

For local development, copy `.env.example` to `.env` and fill in values as needed (never commit `.env`).

### Test-only

- `MIX_TEST_PARTITION`
- `R2_LIVE_TEST=1` (runs the opt-in live R2 integration test; requires real `R2_*` credentials)

## Publishing content

### Day-to-day publishing (TL;DR)

Once the app is deployed and your local `.env` is configured, publishing a new batch of stories is one command:

```bash
mix content.publish
```

This defaults to **one new story per HSK level (1–9)**, then deploys to Fly. After the deploy boots, those stories are live in the Library and readable at `/stories/:id`. You do **not** manually upload audio/covers to R2 or touch the production database.

**One-time prerequisites (publisher machine):**

- `mix setup` has been run (dependencies + local tooling).
- Python 3 is installed (used by `scripts/azure_tts_timing.py` for Azure word timings).
- `.env` (git-ignored) has the content provider keys: `DEEPSEEK_API_KEY`, `AZURE_SPEECH_KEY`, `AZURE_SPEECH_REGION` (and optional overrides listed under [Configuration](#configuration)).
- `fly` CLI is installed and authenticated (`fly auth login`) for the default `bornfluent` app; the Fly app, `/data` volume, and secrets already exist (see [Deployment](#deployment)).
- For a fork/self-hosted app with a different Fly app name, use `mix content.publish --no-deploy` and run your own `fly deploy --app <your-app-name> --config fly.toml --ha=false --yes`.

**What `mix content.publish` does:**

1. Computes the next story slot(s) per HSK level from `priv/repo/seed_data/stories.json` (existing slots are preserved).
2. Runs the real pipeline: DeepSeek story generation → deterministic validation → independent AI verifier → Azure Speech audio + word timings → cover image; saves the updated manifest and assets under `priv/static/uploads/seed/`.
3. If any story fails verification/generation, exits non-zero and **does not deploy**.
4. Runs `fly deploy --app bornfluent --config fly.toml --ha=false --yes`. On boot, the release migrates SQLite, restores only manifest stories missing from the DB (existing stories untouched), and uploads missing/changed seed assets to R2 automatically in a background task after Phoenix starts (so large seed catalogs never block health checks). Existing users, progress, vocabulary, and settings are preserved because they live on the Fly volume (`/data`) and are never reset by deploy.

**Useful variations:**

```bash
# Add 2 new stories per level for HSK 1-3 only, then deploy
mix content.publish --levels 1-3 --add 2

# Generate locally without deploying (no Fly CLI required)
mix content.publish --levels 1-3 --add 1 --no-deploy

# Deploy to a different Fly app after local generation
mix content.publish --no-deploy
fly deploy --app <your-app-name> --config fly.toml --ha=false --yes
```

**Safety rules:**

- Do **not** use `--force` to overwrite existing live stories; boot sync intentionally skips existing seed stories to preserve user progress. `--force` is for deliberate local regeneration/recovery only.
- `mix content.publish` deploys your local working tree (including the updated manifest/assets). It does **not** `git add`/`commit`/`push`; commit `priv/repo/seed_data/stories.json` and new files under `priv/static/uploads/seed/` afterward if you want the generated content tracked in Git.
- Never run `mix ecto.reset` or destroy the Fly volume in production. Take/verify a Fly volume snapshot before major schema/content changes.
- If a boot asset sync or generation step fails, the deploy/publish fails loudly; fix the provider/R2 issue and rerun.

### Manual content commands

```bash
# Import/upsert HSK vocabulary (idempotent; verifies counts by default)
mix content.import_hsk

# Import/upsert the Russian starter dictionary + morphology forms
mix content.import_russian

# Generate new Russian stories (uses priv/repo/seed_data/ru/stories.json, ru/seed assets)
mix content.generate_stories --language ru --levels 1-4 --add 2

# Import/upsert the Spanish starter dictionary + inflected forms
mix content.import_spanish

# Generate new Spanish stories (uses priv/repo/seed_data/es/stories.json, es/seed assets)
mix content.generate_stories --language es --levels 1-4 --add 2

# Pre-generate Spanish number clips (pinned es-ES-ElviraNeural voice)
mix content.generate_number_audio --language es --concurrency 8

# Import/upsert the French starter dictionary + inflected forms
mix content.import_french

# Generate new French stories (uses priv/repo/seed_data/fr/stories.json, fr/seed assets)
mix content.generate_stories --language fr --levels 1-4 --add 2

# Pre-generate French number clips (pinned fr-FR-DeniseNeural voice)
mix content.generate_number_audio --language fr --concurrency 8

# Automated publish: generate the next story for every HSK level, then deploy to Fly
mix content.publish

# Local-only generation for selected levels (no Fly CLI call, no deploy)
mix content.publish --levels 1-3 --add 1 --no-deploy

# Reference: regenerate/backfill seed stories with the real paid pipeline
mix content.generate_stories --levels 1-9 --count 2
mix content.generate_stories --levels 1-3 --add 1

# Generate/backfill standalone pronunciation clips for the full dictionary
# (run `mix setup` or `mix content.import_hsk` first so dictionary entries exist)
mix content.generate_word_audio --all --prefix seed --concurrency 8
```

`mix content.generate_word_audio --all --prefix seed` generates one MP3 per dictionary entry missing `audio_url`, writes it under `priv/static/uploads/seed/audio/words/<hash>.mp3`, and updates `dictionary_entries.audio_url`. Existing clips are skipped and the approximate Azure TTS cost for the full missing set is under $1.

### Automated story publishing

`mix content.publish` is the one-command workflow for adding new stories and shipping them to production:

1. For each requested level (`--levels`, default `1-9`) it computes the next `--add` sequential slugs (`hsk<level>-<index>`, default `--add 1`) after the highest existing slot in the manifest, preserving all existing manifest entries.
2. It runs the real content pipeline for those slots (DeepSeek generation, deterministic validation, independent AI verifier, Azure Speech audio + timings, SVG covers) with `--concurrency 4`, `--story-concurrency 2`, `--max-attempts 4`, saving the manifest (`--manifest priv/repo/seed_data/stories.json`) and seed assets locally after every successful story.
3. If any story fails, it prints a summary, exits non-zero, and does **not** deploy.
4. If new stories were generated (and deploy is not skipped), it runs `fly deploy --app bornfluent --config fly.toml --ha=false --yes` with streamed output. On boot, `LanguageApp.Release.setup/0` migrates the SQLite DB, restores only newly added manifest stories (new stories get new IDs), and uploads missing/changed seed media to R2. Existing stories, users, `user_word_progress`, `user_story_progress`, and `user_settings` are never touched, and no manual R2 upload or DB insertion is needed.
5. Use `--no-deploy` or `--skip-deploy` to generate locally only; it works without the `fly` CLI and never contacts Fly.

`mix content.publish` requires the provider keys above (`DEEPSEEK_API_KEY`, `AZURE_SPEECH_KEY`, `AZURE_SPEECH_REGION`), uses the local working tree files for the deploy, and does **not** run `git add`, `git commit`, or `git push`. Commit the updated manifest and `priv/static/uploads/seed/**` assets afterward if you want the generated content tracked for reproducibility.

`mix content.generate_stories` remains available with `--levels`, `--count`, `--add`, `--force`, `--manifest`, `--concurrency`, `--story-concurrency`, and `--max-attempts`. Without `--force`, slots already present in the committed manifest are skipped without API calls; with the current manifest, `--levels 1-9 --count 2` reports all 18 slots skipped. `--add N` (also usable from `content.generate_stories`) appends the next N sequential slots per level and is mutually exclusive with `--count`. Use `--force` only for deliberate local regeneration/recovery: it is not a production update mechanism, and existing live seed story content is intentionally skipped by boot sync to preserve user progress.

`mix setup` and `mix ecto.reset` run `priv/repo/seeds.exs`, which re-imports the HSK dictionary and restores the saved manifest offline. Pipeline stages, validation rules, verification policy, seed counts, and licensing are documented in [`docs/CONTENT.md`](docs/CONTENT.md).

## Storage

All media is private in both development and production:

- **Development/test:** `LanguageApp.Storage.Local` writes files under `priv/static/uploads` and returns short-lived HMAC-signed `/uploads/<key>?expires=...&signature=...` GET/PUT URLs. Expired, tampered, wrong-method, and content-type-mismatched requests are rejected with `403`. Signed GETs support Range requests for audio playback.
- **Production:** `LanguageApp.Storage.R2` uses a private Cloudflare R2 bucket and SigV4 presigned GET/PUT URLs. Presigned GET URLs quantize their signing time to a 24-hour cache window (URL stable across renders, valid for `window + expires_in` from the window start, falling back to exact-time signing when that would exceed R2's 7-day presign limit) so browsers can cache/revalidate audio/covers; presigned PUT URLs keep a short one-hour TTL. Server-side uploads store `cache-control: public, max-age=0, must-revalidate` (replaceable keys revalidate via ETag; pass `cache_control:` to `put/4` for immutable content-versioned keys) and call the R2 S3-compatible API directly. After Phoenix starts, a background task calls `SeedAssets.sync!/1`, which skips unchanged files via an R2 manifest cache and verifies/uploads missing or changed files with signed `HEAD`/`PUT` requests (ETag vs local MD5); failures are logged loudly without blocking boot. To give already-uploaded objects the cache-control metadata once (sync skips unchanged files), run `mix storage.backfill_cache_control` (or `LanguageApp.Release.backfill_cache_control()` inside the release).

## Testing and checks

```bash
mix test                      # ExUnit + LiveView tests; fake providers, no paid API calls
mix format --check-formatted  # formatting check
mix compile --warnings-as-errors
mix precommit                 # compile --warnings-as-errors, deps.unlock --unused, format, test
```

`mix test` uses the git-ignored SQLite test database `language_app_test.db` and does not call real LLM/TTS/storage APIs. Note that `mix precommit` runs `format` and `deps.unlock --unused`, so it may modify files in the working tree.

Focused content/storage checks:

```bash
mix test test/language_app/storage_test.exs test/language_app/storage/r2_test.exs test/language_app/storage/sig_v4_test.exs
mix test test/language_app/content/seed_manifest_test.exs test/language_app/content/seed_assets_test.exs test/language_app/release_test.exs
mix test test/mix/tasks/content_tasks_test.exs test/mix/tasks/content_publish_test.exs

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

The repository includes a production-ready Docker/Fly.io setup (`fly.toml`, `Dockerfile`, and `rel/overlays/bin/*`). The reference app is deployed at [bornfluent.app](https://bornfluent.app) with SQLite on a persistent Fly volume mounted at `/data` and media in a private R2 bucket. Fly health checks use `GET /health`, which verifies SQLite connectivity; `GET /ping` returns JSON with the runtime app version, and both responses include an `X-App-Version` header. See [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) for the full checklist.

To self-host on Fly.io:

```bash
fly apps create <your-app-name>
fly volumes create data --region <region> --size 2 --app <your-app-name>
fly secrets set --app <your-app-name> \
  SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  ADMIN_USERNAME="..." \
  ADMIN_PASSWORD="..." \
  TURNSTILE_SITE_KEY="..." \
  TURNSTILE_SECRET_KEY="..." \
  R2_ACCOUNT_ID=... \
  R2_BUCKET=... \
  R2_ACCESS_KEY_ID=... \
  R2_SECRET_ACCESS_KEY=...
fly deploy --app <your-app-name> --config fly.toml --ha=false --yes
```

For existing deployments, do **not** regenerate `SECRET_KEY_BASE` during upgrades (it invalidates existing sessions); set only newly required secrets such as `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY` as described in [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md).

Update `app`, `primary_region`, and `PHX_HOST` in `fly.toml` for your deployment. On boot, `rel/overlays/bin/server` runs `LanguageApp.Release.setup/0` before starting Phoenix:

1. applies pending Ecto migrations;
2. imports the HSK dictionary only when `dictionary_entries` is empty;
3. incrementally restores only seed manifest stories that are missing from the database. Existing seed stories (matched by `source: "seed"` + `cover_image_url`, falling back to `hsk_level` + `title_zh`) are skipped untouched, new stories get new IDs, and existing stories/chapters/sentences/tokens, users, `user_word_progress`, `user_story_progress`, and `user_settings` are never modified;
4. uploads missing/changed seed media from `priv/static/uploads/seed/**` (included in the image by `.dockerignore`) to R2 using signed `HEAD` ETag comparisons, raising if any upload fails so a deploy fails loudly instead of serving missing covers/audio. It logs a concise summary (counts only, no secrets).

The SQLite database lives on the persistent Fly volume (`/data`, recommended 2 GB; volume size can be extended but not shrunk), so users and progress persist across deploys. Fly has a single-Machine/single-volume setup here (downtime on deploy/host failure). Configure longer snapshot retention (`fly volumes snapshots` / `--snapshot-retention 14`) and run the scheduled WAL-safe backup worker (`LanguageApp.Backup.Worker`, daily Oban cron) or `mix release.backup`, which uploads `VACUUM INTO` snapshots to private R2 under `backups/db/`. Never destroy the volume. `mix content.publish` defaults to deploying `--app bornfluent`; self-hosters can run `mix content.publish --no-deploy` and deploy to their own app name with their own `fly deploy` command.

The release image does not copy `scripts/` or install Python, so content generation tasks are intended to run locally or in CI, not inside the web container.

### Versioning and releases

The CI workflow (`.github/workflows/ci.yml`) includes a `release` job that runs after the quality and test jobs pass on every push/merge to `main`:

1. Runs `mix version.bump` to increment the patch version in `mix.exs` (use `mix version.bump --part minor` or `--part major` locally for larger bumps).
2. Commits the bump as `chore(release): vX.Y.Z [skip ci]`.
3. Creates and pushes the git tag `vX.Y.Z` for that release.

The runtime version comes from the OTP application release, so `GET /ping` returns it live:

```bash
curl -s https://bornfluent.app/ping
# {"status":"ok","version":"0.1.1"}
```

`GET /health` keeps the lightweight plain-text `ok`/`unavailable` response for Fly health checks and includes the same `X-App-Version` header. The release job uses the workflow's `contents: write` permission; if branch protection blocks direct pushes to `main`, allow GitHub Actions or configure a release app token.

## Contributing

Contributions are welcome — bug reports, documentation fixes, tests, accessibility improvements, and new features. This is a source-available project; code is published for transparency and personal use, and all contributors agree to the [CLA](CLA.md).

1. **Start with an issue or discussion.** For anything beyond a small fix, open an issue describing the problem or proposal so the approach can be agreed before implementation.
2. **Fork and branch.** Fork only to prepare and submit a contribution (see `LICENSE`). Keep changes focused and avoid unrelated formatting churn.
3. **Set up locally.** Run `mix setup`, then verify with `mix test`, `mix format --check-formatted`, and `mix compile --warnings-as-errors`.
4. **Include tests and docs.** Add or update ExUnit/LiveView tests for behavior changes and update relevant docs under `docs/`.
5. **Never commit secrets or generated local state.** Do not commit `.env`, API keys, `language_app_*.db`, or local uploads outside the seeded fixtures.
6. **Open a pull request.** Describe the motivation, the changes, how you tested them, and any follow-up work. CI must be green.

For security issues (especially credential leaks or auth/storage bugs), report them privately to the maintainers instead of opening a public issue with exploit details.

## Roadmap and known limitations

- Traditional Chinese display, photo-based custom story import/OCR, AI conversation/pronunciation practice, and monetization are not implemented.
- The admin portal supports inspecting users, learning activity, and Oban jobs (plus embedded dev tools in development); seed generation and content publishing still run via mix tasks (`mix content.publish` / `mix content.generate_stories`). Learner custom stories are available at `/custom` (Prompt, Custom Word List, Known Word List only; Story or Dialogue format) and browse at `/community`.
- Boot sync only adds missing seed stories; updating the content of an already-seeded story in production is not automated (it is skipped to preserve existing progress). Use a deliberate maintenance/migration path if live story content must change, and do not rely on `--force` to update production stories.
- Stories and audio are verified automatically, not by a human/native-speaker reviewer; spot-check content periodically.
- Local dev/test storage uses HMAC-signed short-lived URLs; production R2 requires real credentials and can be verified with the opt-in `R2_LIVE_TEST=1` integration test against a live private bucket.
- Audio playback and word-highlighting synchronization require a real browser check, especially on iOS Safari (autoplay/gesture restrictions).
- No password-reset/email flow, offline app shell, or in-app attribution/licensing screen yet; installable icons/manifest metadata are included.
- Several seed story English titles repeat across HSK levels; identify stories by Chinese title, HSK level, or id.

## License and attribution

BornFluent is **source-available** under the [BornFluent Source-Available License](LICENSE) (Version 1.1). You may view, run, and modify it for personal, non-commercial use (including self-hosting a private instance); commercial use, paid or hosted third-party services, resale, redistribution, and app-store distribution require written permission from the Owner. The BornFluent name and logo are trademarks — see [TRADEMARK.md](TRADEMARK.md). Contributions are welcome subject to [CLA.md](CLA.md). Versions published before this license remain under their original licenses.

Third-party data, audio generation tooling, and assets keep their own licenses and attribution requirements:

- **HSK 3.0 vocabulary terms/pinyin/POS/traditional forms:** [`ivankra/hsk30`](https://github.com/ivankra/hsk30), MIT.
- **English definitions:** [CC-CEDICT](https://www.mdbg.net/chinese/dictionary?page=cc-cedict), **CC BY-SA 4.0** — attribution, license link, indication of changes, and share-alike apply to derived dictionary data.
- **Frequency ranks:** [`drkameleon/complete-hsk-vocabulary`](https://github.com/drkameleon/complete-hsk-vocabulary), MIT.
- **Full notices and required attribution text:** [`priv/data/ATTRIBUTION.md`](priv/data/ATTRIBUTION.md)
- **Vocabulary dataset notes and source snapshots:** [`priv/data/README.md`](priv/data/README.md)
- **Azure TTS timing script notes:** [`scripts/README_AZURE_TTS.md`](scripts/README_AZURE_TTS.md)

The CC-CEDICT attribution and license notice must be surfaced in any application or distribution that uses the derived dictionary data. See [`docs/CONTENT.md`](docs/CONTENT.md) for the complete content provenance and licensing summary.

## Documentation

- [License](LICENSE)
- [Manual verification guide](docs/MANUAL_VERIFICATION.md) — browser walkthrough, DOM checks, and storage/deployment smoke checks
- [Deployment guide](docs/DEPLOYMENT.md) — Fly.io setup, secrets, R2 seeding, backups, and launch checklist
- [Content pipeline and licensing](docs/CONTENT.md) — seed data, generation, validation, verification, and audio timing contracts
- [Mobile app API instructions](docs/MOBILE_API.md) — contract + implementation guide for the `/api/v1` backend used by the BornFluent iOS/Android/mobile-web app
- [Maintainer setup checklist](docs/OWNER_TASKS.md) — provider accounts, deployment setup, and project decisions
- [HSK vocabulary data notes](priv/data/README.md)
- [Attribution and licenses](priv/data/ATTRIBUTION.md)
- [Azure TTS timing script notes](scripts/README_AZURE_TTS.md)

## Acknowledgements

BornFluent is built with the Elixir and Phoenix communities' open-source tools, including Phoenix, Phoenix LiveView, Ecto, SQLite, Oban, Tailwind CSS, Heroicons, and Req. Thank you to the maintainers and contributors of the HSK/CC-CEDICT data projects listed above.
