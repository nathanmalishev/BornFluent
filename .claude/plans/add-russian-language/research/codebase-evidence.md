# Codebase Evidence — Add Russian & Language Switcher

Captured from the current checkout (no code changes). Primary research with
external sources is `.claude/research/adding-russian-language.md`.

## Routing & LiveView

- `lib/language_app_web/router.ex` declares all routes unprefixed:
  - public LiveViews: `/`, `/car-mode`, `/stories/:id`, `/community`
  - auth LiveViews: `/vocab`, `/vocab/categories`, `/vocab/review`, `/vocab/tone-guess`,
    `/vocab/listen`, `/vocab/listen/numbers`, `/vocab/listen/numbers/spot`, `/practice`,
    `/practice/setup`, `/settings`, `/account`, `/custom`, `/custom/new/:kind`, `/custom/stories`
  - static/controller routes: `/health`, `/ping`, `/privacy`, `/terms`, `/users/*`,
    `/uploads/*`; admin `/:admin_prefix/...`; mobile `/api/v1/...` defined before catch-all.
- `Layouts.app/1` (`lib/language_app_web/components/layouts.ex`) renders global footer
  "BornFluent · Mandarin graded reader" and bottom nav links (`/`, `/vocab`, `/practice`,
  `/settings`, `/account`); no language switcher exists.
- `LibraryLive.handle_params/3` already parses URL query state (level/page) and uses
  `push_patch`; `ReaderLive` reads `%{"id" => id}` in `mount/3` and has no language param.
  `CustomStoryLive` handles `handle_params` for kind/details/stories.
- Existing LiveView tests: `test/language_app_web/live/*_live_test.exs` (library, reader,
  settings, vocab, custom_story, community, practice, tone_guess, listening, car_mode, etc.).
  `test/language_app_web/e2e_journey_test.exs` exercises cross-page flows.

## Schema & contexts (Chinese assumptions)

- Migrations under `priv/repo/migrations/` create:
  - `stories` (`title_zh`, `title_en`, `hsk_level`, `source`, `cast`, ...)
  - `chapters` (`title_zh`, `title_en`, `audio_url`, ...)
  - `sentences` (`zh_text`, `pinyin`, `en_text`, `speaker`, `audio_url`,
    `english_audio_url`, `audio_start_ms`, `audio_end_ms`, `hsk_level`)
  - `tokens` (`surface`, `dictionary_entry_id`, `pinyin`, `hsk_level`, `char_start`,
    `char_end`, `start_ms`, `end_ms`)
  - `dictionary_entries` (`simplified`, `traditional`, `pinyin`, `definitions`,
    `hsk_level`, `pos`, `frequency_rank`, `audio_url`) with unique index
    `(simplified, pinyin)`
  - `custom_story_requests` (`hsk_level`, `max_story_tokens`, `word_list`, ...)
  - `user_settings` (`pinyin_mode`, `show_english`, `tone_colors`, ...)
  - progress tables key by `user_id` + content IDs (`user_word_progress`,
    `user_story_progress`), so they inherit language via content rows.
- `UserSettings` schemas/casts `pinyin_mode`, `tone_colors`; defaults and tests live in
  `lib/language_app/settings/user_settings.ex`, `test/language_app/settings_test.exs`.
- `Library` (`lib/language_app/library.ex`) filters by `hsk_level`, excludes
  `source: "custom"`, searches `zh_text`/`pinyin`/`en_text`, returns `list_hsk_levels/0`.
- `Vocabulary` (`lib/language_app/vocabulary.ex`) imports words by `simplified`, queries
  dictionary by Chinese fields; `TonePools` embeds `priv/data/tone_pools.json` at compile time.
- `CustomStories` (`lib/language_app/custom_stories.ex`) validates word pools against the
  HSK dictionary, charges 1 credit per Chinese word token, enqueues
  `GenerateStoryWorker` with `hsk_level`; community and upvotes are unscoped by language.

## Content pipeline & provider adapters

- `LanguageApp.Content.Prompts`: single Mandarin/HSK prompt module, including hardcoded
  HSK level guidance, pinyin, `zh_text`/`en_text`, Chinese role nouns/genders, word lookup,
  listening grading. Prompt version constants live here.
- `LanguageApp.Content.Validator`: `\p{Han}`/Chinese punctuation checks, HSK token checks,
  role-noun casts, authored-source validation. `Tokenizer`: Han-only longest-match against
  `dictionary_entries`.
- `LanguageApp.Content.DeepSeek.Client` (via `DeepSeek` behaviour + `Fake`): OpenAI-compatible
  `POST /chat/completions`, JSON mode, retry logic; models from `DEEPSEEK_MODEL` /
  `DEEPSEEK_VERIFIER_MODEL`; no language switch. `WordLookup` uses `Prompts.word_lookup_messages`.
- `LanguageApp.Content.Speech`: default voice `zh-CN-XiaoxiaoNeural` via `default_voice/0`,
  curated `zh-CN-*` female/male pools, `story_voice`, `resolve_voice`, `voice_options`.
  `Speech.Azure` shells out to `scripts/azure_tts_timing.py` (already derives `xml:lang`
  from voice prefix) and normalizes timings via `Content.Timing` (grapheme offsets work for
  any script). `Content.WordAudio.key/3` hashes `simplified <> 0 <> pinyin` and stores
  `audio_url`; `practice/word_audio.ex` builds SSML with hardcoded `xml:lang='zh-CN'`.
- `Content.Pipeline`, `SeedGenerator`, `SeedManifest` (`priv/repo/seed_data/stories.json`),
  `HskImport` (`priv/data/hsk_words.json`), `Content.Cast` (Mandarin role-gender maps),
  `StoryLength` (Chinese word token budgets), `ContentIds` (mobile IDs from single HSK file
  + single manifest), `MediaManifest` (scans/hashes entire `priv/static/uploads/seed/**`
  into `:persistent_term`), `SeedAssets` (boot sync to R2, manifest cache).
- Oban workers: `GenerateStoryWorker`, `GenerateAudioWorker`, `VerifyStoryWorker`,
  `GenerateWordAudioWorker`, `LookupWordDefinitionsWorker`, `LinkVocabToStoriesWorker`;
  queues configured in `config/config.exs`; unique keys include `hsk_level`, `slug`,
  `request_id`.
- Mix tasks: `content.import_hsk`, `content.generate_stories` (levels 1–9 hardcoded),
  `content.publish`, `content.generate_word_audio`, `content.import_authored`; all assume
  HSK manifest path/flags.

## Practice & Chinese-only modules

- `Practice.Pinyin`, `Practice.Sandhi`, `Practice.ToneTargets`, `Practice.ChartPayload`,
  `Practice.Assessment.TonePerfect` (syllable initial/final/tone contract), word audio
  (`Practice.WordAudio` via Azure REST), reference contours, `LanguageApp.Numbers`,
  `TonePools`, `TonePairs`, `ListeningGrader` (loads `priv/data/hsk_words.json` at line ~343),
  `Content.ListeningGrader`/`Prompts.grade_answer_messages` (Mandarin rubric).
- LiveViews `PracticeLive`, `PracticeSetupLive`, `ToneGuessLive`, `FlashcardsLive`,
  `Reading/Listening` UIs display pinyin/tone colors/tone controls.

## Mobile API

- `lib/language_app_web/controllers/mobile/*` implements `/api/v1`; `MobileJSON`
  serializes fixed keys (`simplified`, `pinyin`, `hskLevel`, `titleZh`/`titleEn` etc.),
  `ContentIds` translates deterministic IDs from single HSK file/manifest;
  `CatalogCache` caches catalog/dictionary globally; `MediaManifest` exposes one
  `{version, keys}` list. `docs/MOBILE_API.md` is the contract; contract suite lives in
  `/Users/nathan/coding/language_device/app` (external).

## Release, storage, infra

- `fly.toml`: app `bornfluent`, region `sin`, 512 MB shared CPU 1x, single machine
  (`min_machines_running=1`, `auto_start_machines=true`, no HA flag in config), volume
  `data` mounted `/data`, `DATABASE_PATH=/data/language_app_prod.db`.
- `Dockerfile` builds Elixir release; copies `scripts/azure_tts_timing.py` and installs
  `python3`/`libsqlite3-0`; seed media under `priv/static/uploads/seed` packaged in image
  (currently ~234 MB, ~15k files) and synced to R2 by boot background task.
- `Release.setup/0` migrates DB, imports HSK only when `dictionary_entries` is empty,
  restores missing manifest stories, and starts background `SeedAssets.sync!/1` + word-audio
  linking; `Release.sync/1` takes manifest/dictionary paths.
- `.env.example` lists DeepSeek/Azure/TonePerfect/R2 config; `config/runtime.exs` reads env;
  `config/config.exs` configures Oban Lite, storage, Practice.
- Existing research/planning conventions in `.claude/plans/*` use phased checkboxes with
  `[tag]` routing and a System map/Decisions/Verification sections.
