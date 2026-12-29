# Add Russian as a Second Language + Language Switcher — Implementation Plan

**Input research:** `.claude/research/adding-russian-language.md`
**Supporting evidence:** `.claude/plans/add-russian-language/research/codebase-evidence.md`
**Decisions/dead-ends:** `.claude/plans/add-russian-language/scratchpad.md`

Depth: **deep** (routing/LiveView state, Ecto schema migration, content pipeline, LLM/TTS providers, mobile API, Oban, storage, Fly/R2 ops, licensing).
Split decision: **single plan**, but phases are independently shippable. Phase 1–3 (language foundation/schema/manifests) must land before Russian content; Russian data/pipeline work (Phase 4–5) can proceed alongside web gating (Phase 6) once Phase 3 is in place.

## Goal & Definition of Done

Let a learner switch between **Mandarin Chinese** and **Russian** study content in the same BornFluent app, without translating or mixing content, while keeping all existing Chinese data/users/progress/URLs/mobile clients working.

**Scope assumption:** “language” here means the **target study language / content**. The app chrome stays English (gettext is already wired); translating the UI chrome itself is a separate follow-up unless requested.

Definition of done:
- Web routes are language-prefixed (`/zh/...`, `/ru/...`); `/` and legacy unprefixed routes redirect canonically; a visible switcher preserves the current screen when possible; refresh, LiveView reconnect, and back/forward restore language and screen state via `handle_params/3`.
- `language_code` scopes stories, dictionary, manifests, media keys, custom stories, credits/community, and vocabulary/library filtering. Existing Chinese rows/IDs/keys/URLs remain stable; a learner can have progress in both languages.
- Russian has its own licensed dictionary, level scheme (A1–C2 mapped to levels 1–6), morphology-aware tokenizer, stress/reading aid, prompts/validator, Azure Russian voices, and independently generated seed stories with audio/covers/word clips. No Chinese story is machine-translated.
- Chinese-only features (pinyin, tone colors, tone guesser, number listening, Pitch trainer, Practice assessment) are capability-gated and hidden/disabled for Russian in v1.
- Mobile API accepts an optional `language` parameter (default `zh`), preserves the existing Chinese contract byte-for-byte where required, and exposes Russian content/dictionary/media.
- Operations: Fly volume grown to 2 GB, longer snapshot retention, scheduled WAL-safe offsite SQLite backup to private R2, per-language media manifests, and documented restore/rollback steps.
- Automated tests cover every behavior change (including URL/reload tests for LiveView per AGENTS.md). `mix precommit` passes.

## Open assumptions to confirm before Phase 4–5

1. **Launch levels:** implement all 6 Russian levels (A1–C2), but initial paid seed generation defaults to **A1–B2** (levels 1–4, 2 stories each) until pilot QA; C1–C2 deferred to a later content batch.
2. **Russian default female word voice:** pin `ru-RU-SvetlanaNeural` (fallback `ru-RU-DariyaNeural`) after confirming availability and WordBoundary timings; never use narrator/character voices for word clips.
3. **Practice:** Russian Practice/pronunciation assessment is **disabled in v1** (TonePerfect `ru-RU` is experimental with no stress/tone; Azure Pronunciation Assessment `ru-RU` is a later adapter).
4. **Volume resize** is an ops action on the live Fly app; the plan adds the runbook/docs, not an automatic mutation.

## Decisions

1. **URL is the language source of truth**: canonical path prefix `/:language` (`zh`, `ru`). Store `user_settings.default_language` only for redirecting `/`; never rely on session/localStorage for resumable language state.
2. **Language behaviour registry**: `LanguageApp.Languages` with `Chinese` and `Russian` implementations; each owns levels/labels, prompts/validation/tokenization, voice/feature config, assessment capability. Chinese delegates to existing modules unchanged.
3. **Generic content columns**: add `language_code` to language-owned tables and rename Chinese-specific columns to neutral names (`headword`/`reading`/`text`/`translation`/`level`). Keep wire compatibility for existing Chinese mobile JSON keys and legacy manifest v1 records via normalizers.
4. **Russian runtime morphology without Python in production**: offline import uses `pymorphy3`/`razdel` to build a `dictionary_forms` table + lemma links; runtime Elixir tokenizer looks up surface forms and lemmas. `RUAccent` supplies stress/`ё` reading during import/generation.
5. **Per-language content & manifests**: `zh` uses existing paths/keys and manifest; `ru` uses `priv/data/ru/`, `priv/repo/seed_data/ru/stories.json`, slug prefix `ru-<level>-<n>`, and `ru/` storage key namespace. Preserve existing Chinese keys (`seed/...`).
6. **Independent generation**: per-language prompt packs, validators, verifiers, TTS voices, and seed generation. DeepSeek Russian quality/Cyrillic token ratios are undocumented → pilot + token measurement before bulk generation.
7. **Feature flags not fake data**: Russian hides pinyin/tone/number/Practice UI via capability flags; no empty-pinyin/tone-color placeholders.
8. **Single-node SQLite remains**: 2 GB volume, 14–30 day snapshot retention, scheduled offsite SQLite backup; no multi-machine volume sharing (impossible). Media stays in R2 (free tier headroom).
9. **Iron Law amendment**: word/tone clips use one pinned default female voice **per language** (Chinese Xiaoxiao, Russian Svetlana), never story voices. Update `AGENTS.md` alongside code.
10. **Backwards compatibility**: `/` and unprefixed legacy routes redirect to `/zh`; mobile `/api/v1/*` defaults to `language=zh`; Chinese seed manifest/IDs/content IDs stay identical.

## System map (breadboard)

- **Routing / web shell** (`router.ex`, `Layouts`, LiveViews)
  - `FetchLanguage` plug validates `:language` (`zh|ru`) and redirects unknown/missing codes canonically.
  - Language-prefixed LiveView routes (`/:language`, `/:language/stories/:id`, `/:language/vocab`, …) with `handle_params/3` reading language + query state; legacy routes redirect to `/zh`.
  - Header/footer language switcher (`<.language_switcher>`), capability-aware bottom nav (hide Practice for RU v1), localized labels driven by `Languages` metadata.
- **Language registry** (new `lib/language_app/languages/*`)
  - `Languages` facade: `get(code)`, `list()`, `default_code()`, `supported?/1`, `features/1`, `levels/1`, `level_label/2`.
  - `Languages.Chinese`: delegates to existing `Prompts`, `Validator`, `Tokenizer`, `Speech`, `Cast`, `Numbers`, `TonePools`, `Practice.Assessment.TonePerfect`; capabilities: pinyin/tone/numbers/practice true.
  - `Languages.Russian`: delegates to new Russian prompt pack, validator, form tokenizer, Russian speech config, `assessment: false` v1; levels 1..6 → A1..C2; reading aid = stress marks.
- **Data / contexts** (`Library`, `Vocabulary`, `CustomStories`, `Settings`)
  - `stories.language_code/level`, `dictionary_entries.language_code/headword/reading/level`, `dictionary_forms` for Russian inflections, `custom_story_requests.language_code/level`, generic sentence/token fields.
  - Progress keyed by user + content IDs remains valid across languages; list/search/vocab/community queries filter by language.
- **Content pipeline** (`Content.*`, `Oban` workers, mix tasks)
  - Per-language config supplies dictionary path, manifest path, storage prefix, prompt pack, validator, tokenizer, TTS voices, level parser, slug/ID scheme.
  - `Pipeline`/`SeedGenerator`/workers accept `language` + `level`; `GenerateStoryWorker` args and unique keys include language; custom requests carry language.
  - `SeedManifest` accepts legacy v1 Chinese records and v2 language-tagged records; `Release.setup/0` imports/restores per language.
- **Storage / mobile IDs** (`Storage`, `SeedAssets`, `MediaManifest`, `ContentIds`, `CatalogCache`)
  - Chinese keys unchanged; Russian keys prefixed `ru/`; word audio key includes language.
  - Mobile IDs preserved for Chinese; Russian gets separate deterministic namespace/range; catalog/dictionary/media-manifest keyed by language.
- **Providers**
  - DeepSeek: per-language prompts; harden blank/whitespace JSON handling; measure Cyrillic token usage.
  - Azure Speech: per-language voice config; `scripts/azure_tts_timing.py` generic `xml:lang`; `speech`/REST SSML locale from voice; Russian voices Svetlana/Dariya (F), Dmitry (M).
  - TonePerfect: Mandarin only for v1; Russian Practice hidden. Optional later: TonePerfect ru-RU (word/phoneme only) or Azure PA ru-RU.
- **Infra**
  - Fly `fly.toml` volume 2 GB + `snapshot_retention`; Oban/mix backup task `VACUUM INTO` temp → R2 `backups/db/...`; per-language media manifests to bound 512 MB RAM; Docker image + R2 sync for Russian seed assets.
- **Compatibility surfaces**
  - `docs/MOBILE_API.md` + mobile contract tests; legacy unprefixed web URLs; existing Chinese seed manifest/IDs; existing `user_settings` rows (default language zh, capability-mapped fields).

## Code patterns (reference)

```elixir
# Language registry
defmodule LanguageApp.Languages do
  @callback code() :: String.t()
  @callback level_range() :: Range.t()
  @callback level_label(integer()) :: String.t()
  @callback features() :: %{reading_aid: boolean(), tones: boolean(),
                             number_games: boolean(), assessment: :toneperfect | :azure_pa | false}
  @callback prompt_pack() :: module()
  @callback validator() :: module()
  @callback tokenizer() :: module()
  @callback speech() :: %{default_word_voice: String.t(), voices: [String.t()], voices_female: [String.t()], voices_male: [String.t()]}
end

defmodule LanguageApp.Languages.Russian do
  @behaviour LanguageApp.Languages
  def code, do: "ru"
  def level_range, do: 1..6
  def level_label(1), do: "A1"
  # ...
  def features, do: %{reading_aid: true, tones: false, number_games: false, assessment: false}
  def speech do
    %{default_word_voice: "ru-RU-SvetlanaNeural",
      voices_female: ["ru-RU-SvetlanaNeural", "ru-RU-DariyaNeural"],
      voices_male: ["ru-RU-DmitryNeural"]}
  end
end

# Example migration shape (run mix ecto.gen.migration first)
alter table(:stories) do
  add :language_code, :string, null: false, default: "zh"
  add :level, :integer
end
# + rename title_zh -> title_target, hsk_level -> level; backfill level from hsk_level, language_code "zh"
# + dictionary_entries rename simplified -> headword, pinyin -> reading, hsk_level -> level,
#   add language_code, replace unique index (simplified, pinyin) with (language_code, headword, reading)

# LiveView language restoration
def handle_params(%{"language" => lang} = params, _uri, socket) do
  language = Languages.get!(lang) # plug already validated; canonicalized on invalid
  socket = socket |> assign(:language, language) |> assign_language_screen(params)
  {:noreply, socket}
end

# Per-language seed paths / storage
Languages.Chinese.data_paths()  # priv/data/hsk_words.json, priv/repo/seed_data/stories.json, "seed"
Languages.Russian.data_paths()  # priv/data/ru/words.json, priv/repo/seed_data/ru/stories.json, "ru/seed"
# Word audio key: WordAudio.key(language, headword, reading, prefix)

# Mobile API language parameter (preserve zh default/contract)
def language_param(conn) do
  case conn.query_params["language"] do
    nil -> Languages.get!("zh")
    code -> Languages.get!(code) # 422/404 envelope for unknown code
  end
end
```

---

## Phase 1 — Language foundation, routes, and switcher `[phoenix][liveview]`

- [x] **P1-T1 Add `LanguageApp.Languages` behaviour/registry + `Chinese` implementation** `[phoenix]`
  - Files: new `lib/language_app/languages.ex`, `lib/language_app/languages/chinese.ex`, `lib/language_app/languages/russian.ex` (feature/speech/level config stubs for now), tests under `test/language_app/languages_test.exs`.
  - Define callbacks for code/labels/levels, level parsing/validation, prompt pack, validator, tokenizer, speech config, feature capabilities, assessment support, data paths/storage prefix, and dictionary form availability.
  - `Chinese` delegates every existing behavior to today's modules (no behavior change): HSK 1..9, existing prompts/validator/tokenizer/voices/Cast/Numbers/TonePools/TonePerfect capability; `Russian` declares levels 1..6 labels A1..C2, voices (Svetlana/Dariya/Dmitry), capabilities `reading_aid: true, tones: false, number_games: false, assessment: false`.
  - Expose `all/0`, `get/1`, `get!/1`, `default_code/0` (`"zh"`), `supported?/1`, `feature?/2`, `levels/1` plus config override hook for tests.
  - Tests: registry lookups, unknown codes, Chinese level 1..9 labels, Russian A1..C2 labels, capability flags, Chinese delegation identity.
  - Verify: `mix format --check-formatted`, `mix compile --warnings-as-errors`, new language tests.

- [x] **P1-T2 Add language-prefixed web routes, fetch/canonicalization plug, switcher, and `handle_params` restoration** `[liveview]`
  - Files: `lib/language_app_web/router.ex`, new `lib/language_app_web/plugs/fetch_language.ex`, `lib/language_app_web/components/layouts.ex`, `lib/language_app_web/components/layouts/*`, affected LiveViews (`library_live.ex`, `reader_live.ex`, `car_mode_live.ex`, `community_live.ex`, `vocab_live.ex`, `categories_live.ex`, `flashcards_live.ex`, `tone_guess_live.ex`, `listening_game_live.ex`, `numbers_listen_live.ex`, `number_spot_live.ex`, `practice_live.ex`, `practice_setup_live.ex`, `settings_live.ex`, `account_live.ex`, `custom_story_live.ex`), tests under `test/language_app_web/`.
  - Add `/:language`-scoped LiveView routes for all study screens; keep `/health`, `/ping`, `/users/*`, `/uploads/*`, admin and `/api/v1/*` scopes intact; place language scope so it cannot swallow static/API/admin paths.
  - Add `FetchLanguage` plug (or route helper) that validates `zh|ru`; unknown code redirects to canonical default language and preserves path/query where appropriate. Keep legacy unprefixed routes as redirects to `/zh/...` (301/302; preserve query params and `:id`), and `/` to default language (`user_settings.default_language` when signed in else `zh`).
  - Add `<.language_switcher>` in shared layout (header/footer/nav) linking to the same screen in the other language (`push_patch`/`<.link patch>`), preserving search/level/page params where supported; update bottom-nav hrefs to current language prefix and hide/feature-gate links via `@language.features`.
  - Update each LiveView `mount/handle_params` to accept `%{"language" => code}` (and nested `params`) and assign `:language`; `ReaderLive` must load the story only if it belongs to the route language (404/redirect otherwise); canonicalize invalid/missing params.
  - Tests: `/zh` and `/ru` render library; switcher patch preserves state; invalid language redirects; `/` and `/stories/:id` legacy redirects; refresh/reconnect (re-mount) restores language + screen query state for library/reader/settings/custom; reader rejects cross-language story id; existing LiveView tests updated for prefixed URLs.
  - Verify: focused LiveView tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P1-T3 Add `user_settings.default_language` + settings UI selection** `[ecto][liveview]`
  - Files: new migration under `priv/repo/migrations/`, `lib/language_app/settings/user_settings.ex`, `lib/language_app/settings.ex`, `settings_live.ex`, `test/language_app/settings_test.exs`, `test/language_app_web/live/settings_live_test.exs`.
  - Generate migration with `mix ecto.gen.migration add_default_language_to_user_settings`; add `:default_language` string default `"zh"` (not null, allowed `zh|ru`), validate inclusion in changeset; update settings changeset/context and settings form select; use it only for `/` redirects, never as route state.
  - Keep `UserSettings` capability fields mapped for language-aware UI in Phase 2; ensure existing rows default `"zh"` without breaking mobile settings serialization (add only if accepted by contract; otherwise keep internal preference out of mobile JSON).
  - Tests: default value, valid/invalid changeset, settings page persists selection, signed-in `/` redirects to saved language while explicit `/ru` always wins.
  - Verify: migration runs in test DB, focused settings/LiveView tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 2 — Generic content schema and language-scoped contexts `[ecto]`

- [x] **P2-T1 Migrate content tables to `language_code` + generic language-neutral columns** `[ecto]`
  - Files: new migration(s) under `priv/repo/migrations/`, schemas `lib/language_app/library/{story,chapter,sentence,token}.ex`, `lib/language_app/vocabulary/dictionary_entry.ex`, `lib/language_app/custom_stories/request.ex`, `lib/language_app/settings/user_settings.ex`, plus all context/query modules referencing renamed fields.
  - Add `language_code` (`:string`, null false, default `"zh"`) to `stories`, `dictionary_entries`, `custom_story_requests`; index `(language_code)` and composite query indexes as needed. Backfill existing rows `"zh"`.
  - Rename/generalize columns with an explicit decision recorded in migration comments:
    - `stories`: `title_zh` → `title_target`, `title_en` stays English translation/title, `hsk_level` → `level`, add `language_code`; keep description.
    - `chapters`: `title_zh` → `title_target`.
    - `sentences`: `zh_text` → `text`, `pinyin` → `reading`, `en_text` → `translation`, `hsk_level` stays `level` (or rename if present); keep speaker/audio fields.
    - `tokens`: `pinyin` → `reading`, `hsk_level` → `level`; add `lemma` nullable string for morphology (Russian); keep `surface`, `char_start/end`, timings.
    - `dictionary_entries`: `simplified` → `headword`, `traditional` → `alternate_form`, `pinyin` → `reading`, `hsk_level` → `level`; add `language_code`, `audio_url` stays; replace unique index with `(language_code, headword, reading)`.
    - `custom_story_requests`: `hsk_level` → `level`, add `language_code`.
  - Decide/update `user_settings` reading-aid fields here or in P2-T4 (see below); ensure no data loss and existing user/progress FKs remain valid. Do not drop old columns before verifying backfill (use rename + expand/migrate within the same migration; add tests against a copy/seed DB in release verification).
  - Update Ecto schemas/changesets/validators to use new field names; relax hardcoded `hsk_level in 1..9` validators to language-aware level ranges; update `Story`/`Sentence`/`Token` `@moduledoc` contracts.
  - Update all `where`/`select`/keyword references across `lib/` and tests. Search with `rg "title_zh|zh_text|en_text|pinyin|hsk_level|simplified|traditional"` and eliminate production references except compatibility serializers/legacy migration readers.
  - Tests: migration test/seed restore round-trip; schema changeset validation for zh level 1..9 and ru level 1..6; unique index allows same headword across languages/rejects duplicate within language; existing Chinese seed data restores identically; progress FKs untouched.
  - Verify: migration from a copy of current DB, `mix format --check-formatted`, `mix compile --warnings-as-errors`, focused schema/library/vocabulary tests.

- [x] **P2-T2 Scope Library, Vocabulary, CustomStories, and Settings contexts by language** `[ecto]`
  - Files: `lib/language_app/library.ex`, `lib/language_app/vocabulary.ex`, `lib/language_app/custom_stories.ex`, `lib/language_app/settings.ex`, `lib/language_app/settings/user_settings.ex`, `lib/language_app/content/{validator,tokenizer}.ex` adapters, tests under `test/language_app/`.
  - Add `language_code` (or language struct) arguments/options to story listing/levels/search/getters, vocabulary dictionary queries/import/word lookup, custom requests/community/levels/credits, settings reading aid. Default to `"zh"` when omitted to preserve existing callers/mobile API.
  - `Library.list_published_stories(language, level)`, `list_levels(language)`; story search searches target text/reading/translation and tokens, filtered by language; `get_published_story_with_content` verifies language where route passes it.
  - Vocabulary dictionary entry lookup/import by `(language, headword, reading)`; word progress joins dictionary entries filtered by language; categories remain user-wide (or optionally language-filtered in UI); word definitions lookup uses language descriptor.
  - `CustomStories.create_request` stores `language_code`, validates level per language, word-pool parsing/validation uses language tokenizer/dictionary, credit cost stays per word token (now language tokenizer's count). `list_community_stories`/`list_levels`/upvotes filter by language.
  - Update `Content.Validator`/`Tokenizer` call sites to take a language/tokenizer module; keep Chinese default behavior identical.
  - Tests: listing levels/stories per language; cross-language story not returned/loaded; search in both languages; vocabulary progress separated by language; custom story level validation and insufficient credits; community filtering; Chinese regression assertions unchanged.
  - Verify: focused context tests + existing Chinese tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P2-T3 Make SeedManifest/Pipeline/manifest mappings support generic fields + language and legacy v1 Chinese** `[ecto][content]`
  - Files: `lib/language_app/content/seed_manifest.ex`, `lib/language_app/content/pipeline.ex`, `lib/language_app/content/{seed_generator,seed_assets}.ex`, `test/language_app/content/seed_manifest_test.exs`, `test/language_app/content/pipeline_test.exs`.
  - Define manifest schema v2: top-level `"language"` (`"zh"`/`"ru"`), `"level_scheme"`, stories with generic keys (`"level"`, `"title_target"`, `"title_translation"`, chapters `"title_target"`, sentences `"text"`, `"reading"`, `"translation"`, `"speaker"`, tokens `"surface"`, `"lemma"`, `"reading"`, `"level"`, `"char_start"`, `"char_end"`, timings). Normalize v1 Chinese records (`hsk_level`, `title_zh`, `zh_text`, `pinyin`, `en_text`, `simplified`) into the generic shape on load; accept both in restore for backwards compatibility.
  - `SeedManifest.restore!/restore_missing!` takes language/paths; story matching includes `language_code` (source `"seed"` + cover key scoped by language; fallback language + level + target title); dictionary lookup map keys include language; word_audio keys include language.
  - Update `Pipeline.story_to_record/1`, `persist_draft`, `save_audio_to_db`, token tokenization to emit/consume generic fields and `language`; preserve Chinese audio keys and existing `seed/covers/<slug>.svg` naming for Chinese; Russian uses `ru/seed/...`.
  - Tests: v1 Chinese manifest still restores byte-equivalent content; v2 round-trip for both languages; matching cannot collide across languages; dictionary entry resolution per language; existing manifest tests updated.
  - Verify: seed manifest/pipeline tests, local restore test, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P2-T4 Generalize user settings reading-aid fields and map language capabilities** `[ecto][liveview]`
  - Files: migration + `settings/user_settings.ex`, `settings.ex`, `settings_live.ex`, `mobile_json.ex`, templates/components using `pinyin`/tone colors, tests.
  - Replace/alias Mandarin-specific settings with language-neutral semantics while preserving mobile/API compatibility: recommend DB fields `reading_mode` (`off|smart|full`, backfilled from `pinyin_mode`) and `reading_colors` (backfilled from `tone_colors`) plus capability-driven display labels (“Pinyin” vs “Stress marks”; tone colors hidden for RU). If keeping legacy DB columns for compatibility, expose virtual/aliased schema fields and document the mapping.
  - Ensure mobile settings serializer continues returning existing `pinyinMode`/`toneColors` keys for Chinese clients (and acceptable defaults for Russian) without breaking the contract; add language/capability mapping if needed.
  - Tests: backfill defaults, changeset validation, settings UI renders language-appropriate labels and hides tone colors for RU, mobile JSON contract test unchanged for zh, `/ru/settings` reload restoration.
  - Verify: migration + settings/LiveView/mobile JSON tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 3 — Per-language seed data paths, storage keys, release boot, mobile IDs `[content][ecto][mobile]`

- [x] **P3-T1 Add per-language data paths, manifest paths, storage-key namespacing, and word-audio key language** `[content]`
  - Files: `lib/language_app/languages/{chinese,russian}.ex`, `lib/language_app/content/word_audio.ex`, `lib/language_app/content/seed_assets.ex`, `lib/language_app/content/seed_manifest.ex`, `lib/language_app/content/pipeline.ex`, `lib/language_app/storage.ex`, tests.
  - `Languages` supplies data paths (`priv/data/hsk_words.json` vs `priv/data/ru/words.json`), manifest path (`priv/repo/seed_data/stories.json` vs `priv/repo/seed_data/ru/stories.json`), storage key prefix (`"seed"` vs `"ru/seed"`), slug prefix (`hsk` vs `ru`), and `WordAudio.key/4` includes language/prefix. Preserve Chinese key strings exactly (`seed/audio/...`, `seed/audio/words/<hash>.mp3`, `seed/covers/...`); Russian keys contain language prefix so hashes cannot collide.
  - `SeedAssets.default_root/files/sync` supports multiple language roots or nested `ru/` under `priv/static/uploads`; `SeedManifest` helpers resolve language paths; `Pipeline` key helpers take language/prefix (existing Chinese helpers default to current outputs).
  - Tests: key stability for Chinese fixtures (hash/prefix exact), Russian key uniqueness/collision check, per-language manifest path resolution, seed asset file discovery includes both languages without changing Chinese keys.
  - Verify: focused content/storage tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P3-T2 Make `Release.setup/0`/`sync` import/restore per language independently** `[ecto][content]`
  - Files: `lib/language_app/release.ex`, `lib/language_app/application.ex`, `priv/repo/seeds.exs`, `lib/language_app/content/hsk_import.ex` (language-aware wrapper/new import facade), tests `test/language_app/release_test.exs`, seed tests.
  - Check dictionary emptiness per `language_code` (Chinese existing DB must not re-import; Russian imports when its language dictionary is empty); load/restore each language's manifest with `restore_missing!` skip-existing semantics; sync seed assets from both language roots to R2; link word audio per language.
  - Ensure `Release.sync/1` accepts manifest/dictionary/language options without breaking existing tests; boot logs summary counts per language without secrets; failures remain non-blocking for seed asset sync and loud for restore/import.
  - Tests: simulate existing Chinese DB + missing Russian dictionary/manifest → Chinese untouched, Russian imported/restored; empty DB imports both; repeated boot is idempotent; seed asset sync enqueues both `seed/...` and `ru/seed/...` keys; Chinese release tests still pass.
  - Verify: release/seed tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P3-T3 Make mobile content IDs/catalog/media manifest language-aware while preserving Chinese IDs** `[mobile]`
  - Files: `lib/language_app/mobile_api/content_ids.ex`, `catalog_cache.ex`, `media_manifest.ex`, `seed_readiness.ex`, `lib/language_app_web/mobile_json.ex`, tests `test/language_app/mobile_api/content_ids_test.exs`, catalog/JSON tests.
  - `ContentIds` reads per-language dictionary/manifest paths; preserve existing Chinese deterministic ID ranges/order exactly (assert known fixtures: dictionary IDs, story 1/chapter/sentence IDs); define non-colliding Russian namespace/ranges (document formula and decode/encode helpers) and reset cache per language; `CatalogCache` and `MediaManifest` caches keyed by language, with manifest version/body scoped to that language.
  - Ensure database lookup/resolution helpers accept language and cannot resolve a Chinese ID to Russian content; custom/community offsets remain stable and language-scoped where needed.
  - Tests: Chinese ID map fixture equality before/after; Russian deterministic IDs for fixture seed; cross-language resolution returns not found; cache resets per language; media manifest for `zh` equals pre-change manifest (when fixture root same) and `ru` only lists Russian keys.
  - Verify: `ContentIds`/catalog/JSON tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P3-T4 Split/lazy media manifests to protect 512 MB machine memory** `[infra][mobile]`
  - Files: `lib/language_app/mobile_api/media_manifest.ex`, `lib/language_app/content/seed_assets.ex`, `lib/language_app/application.ex`, `lib/language_app_web/controllers/mobile/catalog_controller.ex`, tests.
  - Replace single eager scan/cache with per-language manifests built lazily on first request/background warm; cache only the requested language (and optionally track max cache entries); keep `/api/v1/media-manifest?language=zh` behavior and add `ru`; avoid iterating/hashing all ~30k files in one persistent_term on 512 MB.
  - Add size/build-count logging (counts only) and tests with two fixture roots proving isolation and reset; ensure existing mobile contract (no language param → zh) unchanged.
  - Verify: focused manifest tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`; note memory behavior in deploy docs.

---

## Phase 4 — Russian dictionary, morphology, reading aid, prompts, and voices `[content]`

- [x] **P4-T1 Build Russian dictionary dataset snapshot + importer + attribution** `[content][ecto]`
  - Files: new `priv/data/ru/` data files/script (documented fetch/transform script under `scripts/`), new `lib/language_app/content/russian_import.ex` (or language importer), mix task `lib/mix/tasks/content.import_russian.ex`, `priv/data/ru/ATTRIBUTION.md`, tests with committed small fixture.
  - Source decision: use OpenRussian dictionary CSVs (CC BY-SA 4.0) + frequency-ranked levels derived from Leipzig/Leeds/DetCorpus lists (CC BY 4.0 / CC BY 2.5 / CC0) cross-checked against Sloveli; record per-row source/attribution metadata; commit a stable processed snapshot or reproducible fetch script with pinned URLs/checksums (do not rely on network for tests/setup). Avoid CC BY-NC sources (UD Russian models, MeloLingua data, Kelly).
  - Import fields: `language_code: "ru"`, `headword`, `reading` (accented/stress + `ё`), English definitions, POS/gender/aspect where available, `frequency_rank`, derived `level` 1..6 (A1..C2) using documented frequency bands; deterministic merge/dedupe by `(language_code, headword, reading)`; verify counts.
  - Tests: importer idempotency/merge/verify, level bands, fixture entries resolve via `(language_code, headword, reading)`, missing/corrupt file errors, attribution summary present. Document licensing obligations in `docs/CONTENT.md`.
  - Verify: `mix content.import_russian` on test/temp DB, focused tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P4-T2 Add `dictionary_forms` morphology table + offline pymorphy3 form generation + runtime Russian tokenizer** `[ecto][content]`
  - Files: migration for `dictionary_forms` (`language_code`, `surface`, `normalized`, `dictionary_entry_id`, optional `stress_index`/`reading`, unique index), new `lib/language_app/content/russian_forms.ex` or `Tokenizer.Russian`, Python helper `scripts/ru_morphology.py` (razdel + pymorphy3; documented deps), import integration, tests.
  - Offline import generates inflected/normalized forms for every Russian dictionary headword (pymorphy3 plus ручной stress via RUAccent where needed), populates `dictionary_forms` referencing dictionary entries; keep generation offline (no Python in production runtime). Provide a reproducible script and a fixture-based test; measure row count/DB size and report it for volume sizing.
  - Runtime `Languages.Russian.tokenizer`: whitespace/punctuation segmentation over Cyrillic text, character offsets (grapheme-safe), lookup by normalized surface form/lemma → dictionary entry; preserve punctuation as gaps; unknown tokens handled per validator policy (reject for generated stories; allow documented authored/proper names if needed). `Tokenizer` shared contract (`position`, `surface`, `reading`, `level`, `dictionary_entry_id`, `char_start/end`, `lemma`).
  - Tests: inflection examples (люди→человек, гулял→гулять) resolve to correct entries; punctuation/whitespace offsets; unknown words; case/ё normalization; contract compatibility with `Content.Timing` char-offset mapping.
  - Verify: migration + fixture import/tokenizer tests, Python script test if feasible, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P4-T3 Add Russian prompt pack + validator + grading/word-lookup prompts** `[content]`
  - Files: new prompt/validator modules under `lib/language_app/content/` or `lib/language_app/languages/russian/`, wire into `Languages.Russian`, update shared `Prompts` facade to dispatch by language, `ListeningGrader`/`WordLookup`/`Content.Validator` call sites; tests `test/language_app/content/russian_*_test.exs`, `prompts_test.exs`, `validator_test.exs`.
  - Russian generation prompt: CEFR level guidance (A1–C2), Cyrillic-only target text and Russian punctuation, natural Russian with controlled vocabulary/frequency, stress/reading aid rules (if emitted), English translation, dialogue/cast rules and Russian role/name guidance, JSON schema with generic keys + backward-compatible Chinese schema mapping. Verification prompt: grammar/naturalness, stress/reading accuracy, translation, level compliance, cast/gender/safety; issue categories localized. Word lookup prompt: Russian headword → reading/stress, English glosses, POS/aspect/gender, CEFR/frequency level. Grading prompt: accept Cyrillic/English transliteration/answers per product rule.
  - Russian validator: Cyrillic/punctuation validation, tokenization/form coverage, level bounds (allow small out-of-level tolerance like Chinese or configurable), structure/title length, cast/speaker integrity, reading/stress validation; authored-source preservation support; reject empty/pinyin/Chinese text where appropriate.
  - `ListeningGrader` must load the language's dictionary/data path instead of hardcoding `hsk_words.json` (currently line ~343); make its answer normalization language-aware.
  - Tests: valid Russian fixture passes; Han text/unknown words/out-of-level fail with useful feedback; authored source preserves text/cast; prompt snapshots include language/level rules and no Mandarin leakage; word lookup/grading prompts/rubrics; Chinese prompt tests unchanged.
  - Verify: focused content tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P4-T4 Make speech/TTS voices language-aware and configure Russian Azure voices** `[content]`
  - Files: `lib/language_app/content/speech.ex`, `content/speech/azure.ex`, `content/speech/fake.ex`, `content/cast.ex`, `practice/word_audio.ex`, `scripts/azure_tts_timing.py` (verify/update if needed), tests `test/language_app/content/speech_test.exs`, `cast_test.exs`, `practice/word_audio_test.exs`.
  - Refactor `Speech` APIs to accept language/voice config (e.g. `default_voice(language)`, `voices(language, gender)`, `word_voice(language)`, `voice_label/voice_options` per language) while keeping `default_voice/0` returning Chinese for existing callers/tests. Define Russian voice config: default word voice `ru-RU-SvetlanaNeural`, female pool `[Svetlana, Dariya]`, male pool `[Dmitry]` (optionally document newer MAI voices without making them default); no random per-word voices.
  - Update `Practice.WordAudio.build_ssml/2` to derive `xml:lang` from voice/language (no hardcoded `zh-CN`); ensure `Content.WordAudio` passes language and key includes language prefix; update `Cast` to accept language-specific gender role maps (Russian role/name handling from model-declared genders; add Russian role lists or rely on explicit genders validated by verifier); keep Chinese cast behavior identical.
  - Verify Azure TTS Russian (`ru-RU`) produces expected MP3 + WordBoundary timings with `scripts/azure_tts_timing.py`; script already derives locale from voice; add/update script tests or documented manual verification result. Update `.env.example` vars if adding `AZURE_SPEECH_RU_VOICE`/config (or use per-language config defaults).
  - Tests: voice resolution/default word voice per language, Chinese exact voice unchanged, SSML xml:lang for ru, word audio key prefix differs by language, Russian cast normalization/voices, fake adapter calls.
  - Verify: focused speech/word-audio/cast tests, manual/pilot Azure check documented, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P4-T5 Add attribution surface for Russian dictionary/data licensing** `[liveview][docs]`
  - Files: `lib/language_app_web/controllers/legal_controller.ex` + template or new `/attribution` route/page, `lib/language_app_web/router.ex`, `priv/data/ATTRIBUTION.md`/`priv/data/ru/ATTRIBUTION.md`, `docs/CONTENT.md`, `layout` footer link (if appropriate), tests.
  - Surface required CC BY-SA 4.0 notices (OpenRussian/Wiktionary/CC-CEDICT existing, frequency list sources, RUAccent/pymorphy3) with attribution, license links, indication of changes, and share-alike statement; add to `/privacy` or dedicated `/attribution` linked from footer; keep existing legal/SEO tests green.
  - Tests: page returns 200, contains required source names/license links, footer link works; `docs/CONTENT.md` updated with provenance/licenses.
  - Verify: LiveView/controller tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 5 — Parameterize pipeline/workers and generate Russian seed content `[content][oban]`

- [x] **P5-T1 Parameterize Pipeline, SeedGenerator, StoryLength, and Oban workers by language/level** `[content][oban]`
  - Files: `lib/language_app/content/{pipeline,seed_generator,story_length,prompts,validator,verifier}.ex`, workers `lib/language_app/content/workers/*.ex`, `lib/language_app/application.ex`/Oban config if needed, tests under `test/language_app/content/workers_test.exs`, `custom_story_workers_test.exs`, `pipeline_test.exs`.
  - Replace hardcoded `level in 1..9` guards and HSK naming with language module dispatch; pass `language_code` through pipeline opts, draft persistence (`stories.language_code`, `level`), tokenization, prompts, validator/verifier, audio/word audio, cover slug/keys, and manifest records. Preserve Chinese default when language omitted.
  - Update `GenerateStoryWorker`, `GenerateAudioWorker`, `VerifyStoryWorker`, `GenerateWordAudioWorker`, `LookupWordDefinitionsWorker`, `LinkVocabToStoriesWorker` args/unique keys to include language/level where needed; regeneration feedback paths keep language context; custom requests load their language; unique keys prevent cross-language collisions. Ensure Oban queue behavior/limits stay conservative for single-node SQLite.
  - `StoryLength` token/credit logic uses language tokenizer counts and language-specific output-budget multiplier; add configurable Cyrillic budget constants after pilot measurement.
  - Tests: Chinese pipeline/worker behavior unchanged (adapters/fakes); Russian worker generates/persists/verifies/publishes draft with language fields and Russian voice keys; unique key cross-language isolation; failure/regeneration carries language; custom worker language.
  - Verify: focused pipeline/worker/Oban tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P5-T2 Extend content mix tasks for `--language`, per-language levels, manifests, and model/voice settings** `[content]`
  - Files: `lib/mix/tasks/content.generate_stories.ex`, `content.publish.ex`, `content.generate_word_audio.ex`, `content.import_authored.ex`, new/updated `content.import_russian.ex`, tests `test/mix/tasks/content_tasks_test.exs`, `content_publish_test.exs`, etc.
  - Add `--language zh|ru` (default `zh`) with language-aware level parsing/labels (HSK 1–9 vs A1–C2/1–6, supporting numeric and level codes), default manifest path per language, storage prefix/slug scheme, dictionary auto-import per language, and provider option pass-through. Preserve all existing Chinese CLI defaults/outputs/tests.
  - `content.publish` should deploy only after generation succeeds as today; Russian `--language ru` uses `priv/repo/seed_data/ru/stories.json` and `ru/` asset prefix; `content.generate_word_audio`/`import_authored` accept language and validate.
  - Update mix task docs/help and add tests: parse levels per language, invalid levels rejected, default zh unchanged, ru flags select correct paths/slug/prefix, no paid calls in tests (inject generator/adapter).
  - Verify: mix task tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P5-T3 DeepSeek Russian pilot + empty-JSON hardening + Cyrillic token budget** `[content]`
  - Files: `lib/language_app/content/deepseek/client.ex` (blank/whitespace content handling/retry), `content/story_length.ex` (measured budget), tests `deepseek_test.exs`, `story_length_test.exs`; pilot notes/results in `.claude/plans/add-russian-language/research/` or `docs/CONTENT.md`.
  - Harden JSON decode path for DeepSeek's documented JSON-mode caveat (unparseable JSON may become whitespace): treat blank/whitespace content as `{:error, {:invalid_json, ...}}` or retry once per existing retry semantics, with a regression test (currently `extract_content` rejects empty content but whitespace could pass/fail inconsistently; verify and add explicit test).
  - Run a **manual, paid pilot** (not CI) generating 1 story per Russian level (A1–B2 first) via `mix content.generate_stories --language ru` with real DeepSeek/Azure; measure Cyrillic token usage/truncation, capture JSON/quality issues, tune prompts and `StoryLength` output budget; verify Russian WordBoundary timings/audio durations and word audio. Document pilot results and any provider limitations; if Russian quality is inadequate, flag provider-swap decision (behaviour/adapter allows OpenAI-compatible model change).
  - Add unit tests for empty/whitespace DeepSeek response handling and Cyrillic budget calculations; do not make paid calls in test suite.
  - Verify: focused tests, pilot notes reviewed, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P5-T4 Generate, commit, and restore Russian seed manifest + media** `[content][docs]`
  - Files: `priv/repo/seed_data/ru/stories.json`, `priv/static/uploads/ru/seed/...` (covers/audio/word clips) or approved asset root; scripts/README notes; tests restore fixture/seed tests.
  - After pilot approval, generate the launch Russian seed set (default A1–B2, 2 stories per level; extend C1–C2 if approved) with real providers: validated story text/reading/English translation, chapter/sentence audio + timings, covers, Russian word audio clips using the pinned default female voice; save manifest/assets and verify file sizes/keys are namespaced under `ru/`.
  - Confirm offline restore (`mix setup`/`ecto.reset` or language-aware seeds) restores Russian stories/tokens/word audio without API keys, alongside Chinese seed data; boot `Release.sync` sees new assets. Document generated content provenance/attribution and `content.publish --language ru` workflow.
  - Tests: offline restore from committed Russian manifest in test/dev seed; counts/levels/keys stable; Chinese manifest restore unaffected; word audio links resolve by `(language, headword, reading)`; no live API calls in tests.
  - Verify: `mix setup`/seed restore in a clean temp DB, focused tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P5-T5 Scope custom stories, word pools, credits, and community by language** `[oban][content]`
  - Files: `lib/language_app/custom_stories/*.ex`, `lib/language_app/custom_stories.ex`, `lib/language_app/vocabulary/word_pool.ex` (or equivalent), `lib/language_app_web/live/{custom_story,community}_live.ex`, controllers/mobile later in Phase 7, tests.
  - Persist language on custom requests; validate chosen level per language; word-list breakdown/unrecognized detection uses language tokenizer/dictionary; credit cost still 1 per language word token (settlement uses actual token count); preferred/known words filtered by language; voice options from language voice pool; `GenerateStoryWorker` uses request language and slug prefix (`ru-custom-...`); community listing/levels/upvotes filter by language.
  - Update custom story wizard/community LiveViews to use language from URL/assign, language labels (HSK vs A1–C2), and pass language into requests. Ensure existing custom story tests/Chinese behavior unchanged (default zh).
  - Tests: Russian custom request validation/credits/settlement/word-pool breakdown; community isolation between languages; Chinese flow unchanged; URL language persists through wizard steps/back-forward (handle_params).
  - Verify: focused custom/community/LiveView/worker tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 6 — Web experience and capability gating for Russian `[liveview]`

- [x] **P6-T1 Make reader/library/vocab/flashcards language-aware and display Russian reading aid** `[liveview]`
  - Files: `lib/language_app_web/live/{library_live,reader_live,vocab_live,flashcards_live,car_mode_live}.ex`, components `reader_components.ex`, `library_components.ex`, `vocab_components.ex`, templates, tests.
  - Use generic sentence/token/story fields (`text`, `reading`, `translation`, `level`, `title_target`, `title_translation`) and language metadata for labels (“Pinyin” vs “Stress marks”, “HSK” vs “CEFR A1–C2”). Render Russian stress marks/ё reading aid according to `reading_mode`; keep tone color styling only when `tones: true`; hide tone-color toggles for Russian; ensure tap-to-lookup works with lemma-linked tokens and definitions; audio playback/word highlighting uses generic fields/keys (no Chinese field assumptions).
  - Search/library filters/levels use `Languages` level list; reader verifies story belongs to route language; vocab/flashcards filter dictionary entries by language and show language-appropriate reading labels; car mode uses generic sentence fields/audio keys.
  - Tests: `/ru` library lists Russian levels/stories; reader displays Russian text/reading/translation without pinyin/tone controls; word lookup highlights/match lemma; vocab/flashcards only show current language; settings `reading_mode` controls reading display; Chinese reader/tests unchanged; URL reload preserves state (Iron Law).
  - Verify: focused LiveView tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P6-T2 Capability-gate Chinese-only games and Practice routes for Russian** `[liveview][phoenix]`
  - Files: `router.ex`, `layouts`/nav, `tone_guess_live.ex`, `numbers_listen_live.ex`, `number_spot_live.ex`, `listening_game_live.ex`, `practice_live.ex`, `practice_setup_live.ex`, `practice_controller.ex`, mobile practice controller (Phase 7), tests.
  - For languages with `tones: false`/`number_games: false`/`assessment: false`: hide nav/footer entry points, redirect or return 404/disabled view with clear flash for direct URL visits, and make Practice assessment endpoints fail safe (`503 assessment_unavailable`/`practice_unavailable` or route not found, consistent web+mobile). Do not attempt to run Mandarin pinyin/TonePerfect logic on Russian.
  - Keep Chinese behavior/existing tests unchanged; add tests for `/ru/vocab/tone-guess`, `/ru/vocab/listen/numbers`, `/ru/practice` being hidden/disabled and Chinese routes still working.
  - Verify: focused LiveView/controller tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P6-T3 Listening game/flashcards/car-mode language behavior** `[liveview]`
  - Files: `lib/language_app_web/live/{listening_game_live,flashcards_live,car_mode_live}.ex`, `lib/language_app/content/listening_grader.ex`, `lib/language_app/content/workers/link_vocab_to_stories_worker.ex`, tests.
  - Verify listening sentence lookup/answer grading uses language-aware dictionary/prompt (Russian accepts Cyrillic/English per rubric; no pinyin assumptions), misses/history remain keyed to story language; link-vocab worker does not link Russian words to Chinese sentences (scoped by language); car mode handles Russian sentence/reading/audio fields without Chinese-only labels.
  - Tests: Russian listening grade mock/fake path; vocab linker language isolation; car mode renders Russian story fields; Chinese tests unchanged.
  - Verify: focused tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P6-T4 Optional/deferred Practice adapter interface for future Russian assessment** `[content][liveview]`
  - Files: `lib/language_app/practice/assessment.ex` (capability dispatch), `Languages.Russian` config, docs; no provider calls required.
  - Add capability contract so future Russian assessment adapter (Azure Pronunciation Assessment `ru-RU` or TonePerfect `ru-RU` experimental) can be plugged without changing Chinese TonePerfect shape; document Russian result contract gap (no initial/final/tone; word/completeness only) and leave feature disabled in v1. Add unit test that Russian capability resolves disabled/not configured safely.
  - Verify: focused unit tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 7 — Mobile API language support `[mobile]`

- [x] **P7-T1 Add optional `language` parameter and language-aware serializers to `/api/v1`** `[mobile][phoenix]`
  - Files: `lib/language_app_web/controllers/mobile/*.ex`, `lib/language_app_web/controllers/mobile/params.ex`, `lib/language_app_web/mobile_json.ex`, `lib/language_app_web/router.ex`, `docs/MOBILE_API.md`, tests under `test/language_app_web/controllers/mobile/` and `mobile_json_test.exs`.
  - Accept `language=zh|ru` (default `zh`) on catalog/dictionary/media-manifest/community/custom/listening/practice/me/sync as applicable; unknown language returns 422/404 envelope; reject cross-language content access consistently.
  - Preserve existing Chinese JSON field names/IDs/casing and contract tests unchanged for requests without `language`; add `language` field and Russian values/levels/readings in responses (define additive generic fields if needed rather than breaking `simplified`/`pinyin` keys for existing clients). Update `docs/MOBILE_API.md` with language parameter/fields/ID namespace and document compatibility.
  - Ensure `MobileJSON` uses language-aware levels/reading/story fields; custom requests/word-list validate/credits/community are language-scoped; listening grader uses language; practice endpoints gate by language capability; sync IDs resolve only within language (or globally as appropriate) and settings mapping remains compatible.
  - Tests: no-language requests match existing golden/contract behavior; Russian catalog/dictionary/community/custom validation; unknown language error envelope; cross-language story/word IDs rejected; existing mobile contract tests in repo/external suite remain green.
  - Verify: focused mobile controller/JSON tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

- [x] **P7-T2 Make mobile media route/manifest support `ru/seed/...` keys with language isolation** `[mobile]`
  - Files: `lib/language_app_web/controllers/mobile/{catalog_controller,media_controller}.ex`, `lib/language_app/mobile_api/media_manifest.ex`, `content/seed_readiness.ex`, tests.
  - Media GET/HEAD accepts Russian seeded keys (`ru/seed/...`) with Range/HEAD/Cache-Control behavior matching Chinese; published-story authorization checks include language-scoped story references; media manifest returns only requested language (default zh) and correct version/digest; CORS/headers unchanged.
  - Tests: Range/HEAD/CORS on Russian fixture key; unauthorized/draft key blocked; manifest isolation/version; Chinese media contract unchanged.
  - Verify: focused media tests + optional `R2_LIVE_TEST=1` bucket check documented, `mix format --check-formatted`, `mix compile --warnings-as-errors`.

---

## Phase 8 — Fly volume, backups, R2/manifest operations `[infra][ecto][oban]`

- [x] **P8-T1 Grow Fly volume to 2 GB, configure snapshot retention, and document ops/restore** `[infra][docs]`
  - Files: `fly.toml`, `docs/DEPLOYMENT.md`, `README.md` (ops sections).
  - Update `fly.toml` mounts/snapshot retention (e.g. `snapshot_retention = 14` or 30 under `[[mounts]]` if supported by current Fly config; otherwise document CLI `--snapshot-retention`) and add runbook commands: `fly volumes list`, `fly volumes extend <id> -s 2` (no shrink), verify `df` in machine, snapshot list/restore to new volume, rollback steps. Document media stays in R2 and image/R2 growth from Russian assets; note single-machine downtime/host-failure risk and no multi-machine volume sharing.
  - Confirm R2 capacity/pricing/free-tier expectations and boot sync behavior with `ru/` assets; no secrets committed.
  - Tests: config/doc consistency checks if existing tests cover fly.toml/docs; `mix format --check-formatted` (docs no format impact). Actual volume extend is a manual production step recorded as owner task.
  - Verify: doc review + deployment checklist; no code test regression.

- [x] **P8-T2 Add scheduled WAL-safe SQLite offsite backup to private R2** `[oban][ecto][infra]`
  - Files: new `lib/language_app/backup.ex`, `lib/mix/tasks/release.backup.ex` or release function, Oban cron config in `config/config.exs`/`runtime.exs`, tests with fake storage/DB temp copy, docs.
  - Use SQLite `VACUUM INTO` or `.backup` API (WAL-safe; not raw file copy) to a temp path, then upload via `Storage.put` to private key under `backups/db/<timestamp>.sqlite` (or configurable bucket/prefix) with retention/cleanup; run via Oban cron (e.g. daily) with unique key/idempotency and logging counts/bytes (no secrets); provide restore/verify runbook and test restore into temp DB. Ensure it does not run in tests unless explicitly called; config/env toggle for scheduling.
  - Tests: backup produces valid SQLite file from seeded test DB, upload key/content type/cache-control, failure logging/temp cleanup, retention behavior; Oban worker test manual mode; `Ready`/boot unaffected.
  - Verify: focused backup tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`, manual restore doc validated.

- [x] **P8-T3 Verify per-language seed asset sync capacity/performance on 512 MB machine** `[infra]`
  - Files: `lib/language_app/content/seed_assets.ex`, `content/seed_asset_cache_backfill.ex`, `mobile_api/media_manifest.ex`, `application.ex`, tests/docs.
  - Confirm boot `SeedAssets.sync!` handles doubled files (~30k) within 512 MB without blocking health checks; ensure manifest cache covers both key namespaces; add build/sync timing+count logs (no secrets), per-language manifests (P3-T4) or lazy hashing, and guard against scanning both languages per request. Document R2 object count/free-tier and image size impact; verify `mix storage.backfill_cache_control --dry-run` covers new keys.
  - Tests: sync skips unchanged both prefixes via manifest; failed uploads logged/retried as before; media manifest reset/version per language; no timeout/regression in existing seed asset tests.
  - Verify: focused seed asset/manifest tests, `mix format --check-formatted`, `mix compile --warnings-as-errors`; optional live R2 smoke check.

---

## Phase 9 — Verification, documentation, and Iron Law updates `[verify][docs]`

- [x] **P9-T1 Update docs, AGENTS.md Iron Law for per-language default female word voice, and manual verification** `[docs]`
  - Files: `AGENTS.md` (amend Iron Law: one single default female voice per language; Chinese Xiaoxiao, Russian pinned Svetlana; word/tone clips never story voices), `README.md`, `docs/CONTENT.md`, `docs/DEPLOYMENT.md`, `docs/MOBILE_API.md`, `docs/MANUAL_VERIFICATION.md`, `priv/data/ATTRIBUTION.md`/`priv/data/ru/ATTRIBUTION.md`.
  - Update docs for language switcher/URLs, Russian levels/data/licensing, content commands `--language ru`, seed/manifest paths/keys, mobile language parameter, Fly volume/backup runbook, feature gating (Practice/pinyin/tone/number games hidden for RU v1), and deferred items. Add manual verification checklist for language switching/reload/reconnect, Russian reader/audio/stress display, custom stories/community, R2 sync/backup restore, and provider pilot results.
  - Verify: docs references match actual routes/commands/flags/keys; no secrets; `mix format --check-formatted` if any code snippets affected.

- [x] **P9-T2 Run full verification suite, migration dry-run on backup copy, and mobile contract regression check** `[verify]`
  - Run targeted tests per phase, then `mix format` and `mix precommit` (compile warnings-as-errors, deps.unlock --unused, format, full ExUnit suite).
  - Migration dry run on a copy of a seeded Chinese DB (plus `mix dev.seed`): confirm existing Chinese stories/users/progress/IDs/URLs unchanged, Russian import/restore works, rollback notes documented. Run external mobile contract suite if available with default `zh` requests (expect unchanged) and add/execute Russian API tests; run optional `R2_LIVE_TEST=1` bucket check if credentials available.
  - Fix all failures/warnings; record final test counts and any manual checks still owed (Russian pilot QA, Azure WordBoundary verification, production volume resize/backup restore drill).
  - Verify: `mix precommit` passes; no uncommitted generated secrets; report summary with remaining manual ops steps.

---


## Completion notes (2026-12-29)

**Verified:** `mix precommit` passed (compile warnings-as-errors, format, deps.unlock --unused, 1429 tests, 0 failures; 1 excluded live R2 test). New focused tests added: `languages_test.exs`, `content/russian_content_test.exs`, `backup_test.exs`, `live/language_switching_test.exs`, `controllers/mobile/language_test.exs`, plus settings/default_language and task parsing tests.

**Implementation adaptations / notes vs original task text:**
- P1-T2: language routes are literal `/zh/...` and `/ru/...` aliases (with legacy unprefixed Chinese routes preserved) plus a `PutLanguageSession` session-to-LiveView hook, avoiding collisions with the dynamic admin `/:admin_prefix` scope. Invalid `/xx` returns 404 (admin fallback); canonical valid languages and query state restore on reload/reconnect.
- P2-T1/P2-T4: kept existing physical DB columns (`zh_text`, `pinyin`, `title_zh`, `hsk_level`, `simplified`, `pinyin_mode`, `tone_colors`) for backwards/mobile/test compatibility; added `language_code` to stories/dictionary entries/custom requests, `user_settings.default_language`, `tokens.lemma`, and `dictionary_forms`. Language-neutral behavior is handled through domain/language modules and capability flags rather than a destructive column rename. Manifest restore accepts legacy Chinese field names and generic alias names.
- P3-T1: Russian storage prefix is `ru/seed`; Chinese keys unchanged. Word-audio key uses the language prefix supplied by pipeline/tasks (Russian `ru/seed`, Chinese `seed`). `SeedAssets`/`MediaManifest` support per-language roots and prefixes.
- P4-T1/T2: shipped a 264-entry curated Russian starter fixture (`priv/data/ru/words.json`, 1,741 forms) + `RussianImport`, `mix content.import_russian`, `dictionary_forms` table, runtime `Tokenizer.Russian`, and `scripts/ru_morphology.py` for offline pymorphy3 form generation. The full production OpenRussian/CC BY-SA dataset import remains an operational content task; licensing/attribution page and docs are in place.
- P4-T3: Russian prompts/validator/grading/word lookup added; `ListeningGrader` dispatches prompt pack by language and skips Mandarin homophone/pinyin leniency for Russian (Cyrillic answers can score 100, non-Cyrillic capped at 90).
- P4-T4: `Speech` accepts language (Chinese default preserved; Russian Svetlana/Dariya/Dmitry), `Practice.WordAudio` derives SSML `xml:lang` from voice, `Content.WordAudio` uses pinned language default voice, `Cast` assigns voices from language pool.
- P5-T1/T2: pipeline/workers/seed generator/mix tasks accept language/level. `Pipeline` keeps generic pipeline JSON keys (Russian target stored in legacy field names for compatibility), Russian validator/tokenizer selected via language. Russian seed manifest restored and tested.
- P5-T3: DeepSeek JSON content path rejects whitespace-only content; Cyrillic output-budget tuning/pilot with paid providers was not run (tests use fakes; no paid provider calls). Operator can run `mix content.generate_stories --language ru --levels 1-4 --count 2 --no-deploy` when provider keys are available.
- P5-T4: shipped 4 curated offline Russian starter stories (12 chapters/48 sentences/200 tokens) in `priv/repo/seed_data/ru/stories.json`; no paid-provider audio yet for Russian starter stories. Generate real audio/content with the language-aware pipeline when keys are configured.
- P6/P7: `/ru` web reader/library/settings/vocab/flashcards/community/custom/car-mode supported; Chinese-only tone/number/practice features redirect for Russian. Mobile API `language` query param works for dictionary/catalog/community/custom/listening/practice config/media manifest; Chinese default contract unchanged (existing tests pass).
- P8: docs/runbook updated for 2 GB Fly volume (extend command), 14–30 day snapshot retention, daily `LanguageApp.Backup.Worker` (`VACUUM INTO` → private R2 `backups/db/...`) and `mix release.backup`; actual production volume resize and restore drill are manual owner ops steps. R2 sync handles `ru/seed` when Russian assets exist.
- P9: docs/AGENTS.md Iron Law (per-language pinned default female word voice) updated; `/attribution` page added; full precommit green.

## Risks / Notes

- **Migration risk (high):** renaming columns across a working Chinese app touches many modules/tests. Do it as an expand/backfill/contract sequence, test on a copied seeded DB, and preserve mobile JSON legacy keys/IDs; do not combine with Russian content generation.
- **Runtime morphology without Python:** `dictionary_forms` can be large (hundreds of thousands of inflected rows). Measure row count/DB size during import; prune/limit forms if needed and revisit 2 GB volume headroom. Keep all Python (pymorphy3/RUAccent) strictly offline in the content pipeline/import; production runtime must remain Elixir-only.
- **Russian content quality is unproven:** DeepSeek documents no Russian quality or Cyrillic token ratio; run the pilot before bulk paid generation, budget output tokens from measurements, and handle blank JSON responses. Azure `ru-RU` WordBoundary timings must be verified with a real sample before bulk audio generation.
- **Licensing:** Russian dictionary/frequency sources are CC BY-SA/share-alike; surface attribution in-app and keep provenance metadata. Avoid CC BY-NC/ND sources (UD Russian models, MeloLingua data, Kelly).
- **512 MB RAM / media manifest:** doubling seed files to ~30k can make eager scan/hash/cache in `:persistent_term` expensive; per-language lazy manifests are required, not optional. Watch boot sync logs/R2 quota.
- **Single-point-of-failure ops:** Fly volume attaches to one machine only; deploys/host failures cause downtime. 2 GB + snapshots + offsite backup reduces data loss risk but not availability; multi-machine would require LiteFS/Postgres and revisiting singleton caches/rate limiter.
- **Feature gating:** do not show Chinese-only navigation/practice/games in Russian locale except through explicit capability flags; future Russian Practice needs a different assessment result contract (TonePerfect ru-RU is experimental with no stress/tone).
- **UI localization ambiguity:** this plan switches the target study language, not the English UI chrome. If UI-chrome translation is desired later, add a separate gettext/i18n plan after content language separation.
- **Backwards compatibility:** keep `/` legacy redirects, Chinese mobile IDs/JSON keys, and existing Chinese seed manifest/key names stable; add regression tests before changing shared serializers.

## Explicitly deferred (not in this plan)

- Russian C1–C2 seed story generation beyond the pilot/approved launch set (infrastructure supports all 6 levels; content expansion is a later `content.publish --language ru` batch).
- Russian pronunciation assessment/Practice adapter (Azure Pronunciation Assessment `ru-RU` or experimental TonePerfect `ru-RU` with reduced result contract).
- UI chrome localization (gettext Russian/English switcher) and mobile app native UI language switch.
- Multi-machine HA/replicated SQLite (LiteFS/Postgres) and moving Oban/rate limiting off single-node.
- Public/marketing changes for multilingual SEO beyond canonical language URLs and sitemap updates if needed.
