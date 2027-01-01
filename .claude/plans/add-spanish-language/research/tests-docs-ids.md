# Spanish language ("es") — tests, docs, fixtures, IDs, SEO, seeds research

Read-only analysis of assumptions that must be updated for Spanish (`es`, CEFR 1..6 / A1..C2).
Default language remains Chinese (`zh`, HSK 1..9). Spanish follows Russian's CEFR/feature shape but has its own data files, storage prefix (`es/seed`), voice(s), and routes.

## 1. Test files requiring Spanish updates

### 1.1 Core language registry — `test/language_app/languages_test.exs`
- L5: alias `LanguageApp.Languages.{Chinese, Russian}` -> add `Spanish`.
- L7-21: registry test named `"exposes Chinese and Russian"`, asserts `supported?("zh"/"ru"/"RU")`, `get("ru") == Russian`, `code_or_default`. Add `Spanish`, `supported?("es")`, `supported?("ES")`, `get("es")`, `code_or_default("es")`, keep `refute supported?("fr")` and `"xx"` raise.
- L23-34: levels/labels test. Add `Languages.levels(Spanish) == Enum.to_list(1..6)`, `level_label(Spanish, 1) == "A1"`, `6 == "C2"`, `parse_level(Spanish, "A1") == 1`, `"b2" == 4`, `"5" == 5`, `"99" == nil`.
- L36-44: feature flags. Add Spanish assertions (tones/tone_guesser/number_games/assessment false; reading_aid/reading-aid label per design; custom_stories/car_mode true). Do not only assert Russian.
- L46-56: data paths/speech. Add `Languages.data(Spanish).dictionary_path == "priv/data/es/words.json"`, `manifest_path == "priv/repo/seed_data/es/stories.json"`, `storage_prefix == "es/seed"`, and `Languages.speech(Spanish).default_word_voice == <pinned es voice>` (Iron Law: standalone word audio uses `Speech.default_voice/0`/per-language default female voice).

### 1.2 Spanish content tests (new, modelled on `test/language_app/content/russian_content_test.exs`)
Existing Russian test (522 lines) is the template; add `test/language_app/content/spanish_content_test.exs` mirroring:
- L18-34 dictionary import + inflected forms/lemma resolution (`language_code: "es"`).
- L35-83 prompts/validator/pipeline (`language: "es"`), prompt version `es-...`, generic JSON fields (`zh_text` target text, `pinyin` stress/reading aid, `en_text`).
- L84-94 speech config/default voice/SSML locale/word-audio key under `es/seed`.
- L96-124 seed manifest integrity: **update counts** to Spanish manifest's actual story_count/stories_by_level; keep cover/audio assertions.
- L126-159 restore with language scoping: assert `list_published_stories(nil, language: "es")`, and `language: "zh"`/`"ru"` isolation.
- L209-283 listening grading/custom request levels 1..6/custom title field.
- L285-367 tokenizer/validator specifics (Spanish accents/punctuation; no Cyrillic assumptions).
- L368-454 full pipeline writes `es/seed` assets and restores tokens by lemma.
- L465-521 validator tolerance/out-of-level behaviour.

### 1.3 Import + mix tasks
- `test/language_app/content/russian_import_test.exs` is the blueprint; add `spanish_import_test.exs` (or extend) for `SpanishImport.import_file!/verify/mix content.import_spanish`, `language_code: "es"`, CEFR A1..C2 labels, idempotency, missing/invalid JSON/record failures.
- `test/mix/tasks/content_tasks_test.exs`:
  - L30-43 Russian level parsing and `next_slot_slugs(..., "ru")`; add Spanish equivalents (`"1-6"`, `"A1,B2,a2"`, `"7"` raises, `next_slot_slugs(..., "es")`).
  - L543-551 asserts `--coverage` only supported for `zh` with `--language ru`; add/es case if relevant.
- `test/mix/tasks/content_publish_test.exs` L70-77 rejects `--coverage` for `ru`; add `--language es` coverage rejection (unless implementation extends coverage).
- Task source messages hard-code `(expected zh or ru)` at `lib/mix/tasks/content.generate_stories.ex:86`, `content.generate_word_audio.ex:66`, `content.publish.ex:185`; update to include `es` and add tests asserting `--language es` is accepted / invalid language rejected.
- `content.generate_stories.ex`/`content.publish.ex` default levels assume `language == "ru" -> "1-6"`; update for `es` and test. `content.coverage` remains Chinese-only.

### 1.4 Onboarding & switching (LiveView/controller)
`test/language_app_web/live/language_onboarding_test.exs`:
- L38-44 welcome chooser must expose `#welcome-language-es[name='language'][value='es']`.
- L54-75 add `"choosing Spanish stores the session language and survives reload"` (POST /welcome -> `/es`, session `language_code == "es"`, greeting/contents Spanish, reconnect `/es`, `/welcome` redirect `/es`, unprefixed `/` live_redirect `/es`).
- L104-145 signed-in persistence/login/logout tests currently only `ru`; add `es` variants.
- L91-102 invalid `xx` still 422; assert `es` accepted.

`test/language_app_web/live/language_switching_test.exs`:
- L7/16 fixtures only ru; add `spanish_story_fixture` with `language_code: "es"`.
- L40-68 switching/library isolation test; add `/es` library isolation and `/es?q=<spanish>` reload restoration.
- L70-78 reader cross-language rejection; add `/es/stories/:id` accepts es story and rejects zh/ru story IDs.
- L80-82 unknown single segment 404: ensure `/es` is NOT treated as unknown (`"/xx"` remains 404).
- L84-95 zh-only features redirect for `es` users too.
- L97-106 signed-in `default_language: "es"` redirects unprefixed home to `/es` (test expected `{:live_redirect, to: "/es"}`).
- L108-114 attribution page test asserts "OpenRussian"/"HSK 3.0"; add Spanish license/attribution text.
- L117-133 settings language cards: add `#settings-language-es`, `aria-pressed`; switching to es -> `/es/settings`, persisted `default_language == "es"`.
- L135-149 switching back to Chinese; add es->zh or es->ru.
- L151-163 library no toggle / settings lists all three cards (`#settings-language-zh`, `-ru`, `-es`); check no test asserts only 2 cards.
- L165-187 route list/nav loop: add `/es/...` equivalents (`/es/settings`, `/es/account`, `/es/vocab`, `/es/vocab/tags`, `/es/community`, `/es/custom`, `/es/vocab/review`); bottom nav href `/es`, `/es/vocab`, `/es/settings`; Practice hidden.
- L189-198 settings switch when session differs; add es.
- L200-213 device/session es persistence on login.
- L215-222 home redirect preserves browse params for es (`/es?level=2&q=...`).
- L224-242 literal `/zh` prefix test; add literal `/es` browse/filter/search prefix preservation.
- L244-272 unprefixed story URL redirects to `/es/stories/:id` and preserves `?word=`.
- L274-284 literal `/es/vocab/review` keeps `/es` prefix on connected patches.
- L286-300 es library/vocab hides Chinese-only links and `/es/vocab/listen` redirects to `/es`.
- L302-341 es library/car mode/custom/flashcards show CEFR A1..C2 labels (filter/story/car/custom level options/flashcard level label), no "HSK".

Other LiveView tests touching language scoping (add es parity where behavior is language-generic):
- `test/language_app_web/live/library_live_test.exs:390-439` ru progress/new shelf; add es shelf/progress isolation.
- `test/language_app_web/live/car_mode_live_test.exs:49-84` source assertion pins `["/car-mode", "/zh/car-mode", "/ru/car-mode"]` and prefix loop; update source list to include `/es/car-mode` and add `{"/es","es"}`.
- `test/language_app_web/live/custom_story_live_test.exs:42-53` ru custom route; add es custom route/level labels.
- `test/language_app_web/live/flashcards_live_test.exs:17-55` ru review excludes zh cards and locale metadata; add es review isolation/locale.
- `test/language_app_web/live/vocab_live_test.exs:675-685` Russian import instructions/Cyrillic validation; add Spanish import instructions/validation (accented chars).
- `test/language_app/settings_test.exs:249-264` currently `"persists zh/ru and rejects unsupported languages"`; add valid `"es"` update and keep `"fr"` invalid (changes `UserSettings` validation `lib/language_app/settings/user_settings.ex:127`).
- `test/language_app_web/live/settings_live_test.exs:310-320` clicks `#settings-language-zh` only; add es card/click if selection behavior asserted.
- `test/language_app_web/live/admin_live_test.exs:85-92` reserved prefixes `ru`,`zh`; add `es` once `AdminRoutes` reserved list adds it.

### 1.5 Mobile API tests
`test/language_app_web/controllers/mobile/language_test.exs`:
- L6-25 dictionary defaults zh, supports ru; add `?language=es` returns Spanish entry, `audioKey` matches `es/seed/audio/words/...`, no Chinese entry; unknown `xx` still 422.
- L27-37 practice config disabled for es (`enabled: false`) and zh unchanged.
- L39-61 media manifest `MediaManifest.manifest("es")` lists `es/seed/...` keys; needs app env/config key for es root (currently hard-coded `mobile_media_manifest_root_ru`; add `_es` config and support in `lib/language_app/mobile_api/media_manifest.ex:17,38-67`).
- L63-76 community levels for es returns `[1,2,3,4,5,6]` with count.

Additional mobile tests:
- `test/language_app_web/controllers/mobile/custom_story_controller_test.exs:580-610` requests filtered by language ru; add es request filtering.
- `test/language_app_web/controllers/mobile/sync_controller_test.exs:883-950` empty ru snapshot preserves zh misses; add es snapshot scoping (LanguageCode validation in sync).
- `test/language_app_web/controllers/mobile/media_controller_test.exs:50-55` serves `ru/seed` media; add `es/seed` media unauthenticated/signed serving.
- `test/language_app_web/controllers/mobile/media_manifest_test.exs` add es root/cache/reset coverage if MediaManifest gains es cache.
- `test/language_app_web/controllers/mobile/catalog_controller_test.exs` add es catalog/dictionary payload and cache reset/build counts; `CatalogCache @languages ["zh","ru"]` at `lib/language_app/mobile_api/catalog_cache.ex:24` must add `"es"` or reset leaks stale es cache.
- `test/language_app_web/controllers/mobile/contract_parity_test.exs` verify es catalog/dictionary/media parity if contract covers per-language.
- `test/language_app_web/controllers/mobile/plumbing_test.exs`/`practice_controller_test.exs` add `language=es` validation/acceptance where language param is exercised.

## 2. Test support, fixtures, helpers
- `test/fixtures/legacy_mobile_story_order.json`: currently keys `zh` (123 slugs) and `ru` (9 slugs). Add `"es"` key pinning Spanish manifest order (at minimum current Spanish stories; exact count is implementation-dependent). Do not alter existing `zh`/`ru` arrays.
- `test/support/conn_case.ex:68-106`: default session `zh`; `log_in_user/2` uses persisted `default_language`. Add es-aware helpers/tests; no hard-coded 2-language branch, but ensure reset calls (`ContentIds.reset`, `CatalogCache.reset`, `MediaManifest.reset`) cover es caches.
- `test/support/fixtures.ex` / `content_fixtures.ex`: story/dictionary fixtures default `language_code` to zh; add es fixture examples where needed. `test/support/fake_russian_deepseek.ex` is Russian-specific; add `fake_spanish_deepseek.ex` (or generalize) for prompts/validator pipeline tests.
- `test/support/data_case.ex`: verify per-test cleanup resets es persistent_term additions; add es to any explicit cache reset.

## 3. Mobile IDs / content ID contract
`lib/language_app/mobile_api/content_ids.ex` is currently a two-language binary switch:
- L42-50 path constants and `@cache_languages ["zh", "ru"]`; add es constants + include `"es"` in `@cache_languages` so `reset/0` clears `{__MODULE__, :cache, "es"}`.
- L71-87 `hsk_path/1` and `manifest_path/1` hard-code `if language == "ru" else zh`; add `"es"` branches (`priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, priv/fallback paths). Alternatively derive from `Languages.data/1` (preferred single source of truth).
- L225-227 `word_audio_key/2` prefix only `ru/seed` vs `seed`; add generic prefix from language data (`es/seed`).
- L103-107 `reset/0` only erases `@cache_languages`; adding es constant mandatory.
- `manifest_index_path/1` hashes path per language; no change needed once paths corrected.
- Legacy order tests: `test/language_app/mobile_api/content_ids_test.exs:294-330`:
  - L299-302 pins `fixture["zh"] == 123` and existing anchors (3_701_001, 4_101_001, 10_202_004, 12_102_004). Keep unchanged — Spanish manifest is separate and must not alter Chinese order/IDs.
  - L320-329 pins `fixture["ru"] == 9` + `length(slugs) > 9`. Keep unchanged; add Spanish test asserting fixture `"es"` prefix and length.
- Dict ID/count assertions at L45-54 (`11_008` zh entries) remain valid only for default zh; add es dictionary count/id determinism test using `ContentIds.put_language("es")` and **restore prior language** (`:erlang` tests run with `async: false`; still clean process dictionary).
- `lib/language_app/content/seed_manifest.ex:44-49` `default_path/1` only special-cases `ru`; add es (or derive from Languages). `lib/language_app/content/seed_assets.ex:93-98` `default_root/1` only `ru` (`ru/seed`); add `es/seed`. `lib/language_app/content/word_audio.ex` prefix callers/tests need es.
- `lib/language_app/content/speech.ex:153` valid-voice check loops `["zh","ru"]`; add `es` and voice list.
- Custom offset namespaces (`1_000_000`, `10_000_000`, `100_000_000`) are global across languages; adding es requires no new numeric range, but tests should confirm es seed IDs do not collide with custom offsets and that `ContentIds` scoping isolates language maps.

## 4. Seeds, release, dev seed, mix tasks
- `priv/repo/seeds.exs`: L1-17 header only describes HSK + Chinese manifest; L97-135 optional Russian block. Add optional Spanish block (import `priv/data/es/words.json`, restore `priv/repo/seed_data/es/stories.json`, link word audio with `es/seed` root/prefix) and update header/comments.
- `lib/language_app/release.ex`:
  - L70-82 `write_manifest_index_safely/0` iterates `["zh","ru"]`; add `"es"`.
  - L310-333 `sync_all/0` filters `["zh","ru"]` and calls `russian_sync_available?/3` (hard-coded ru paths/packaged file names). Generalize availability per language (`LanguageSync`/`ContentIds`/`Languages.data`) and include es.
  - `sync/1` (L258+): default manifest/dictionary path switches only `language == "ru"`, `cedict_imported` gated `language == "zh"`, dictionary import switches `language == "ru"`; add es import path, keep cedict skipped for es.
  - `sync_seed_assets/1` (L97-133 area): only aggregates zh + ru; add es sync/root/prefix (`es/seed`).
  - `link_opts/2` (around L418) prefix only `ru/seed` vs `seed`; make language-aware for `es/seed`.
- `test/language_app/release_test.exs`: L82-110 tests Russian `ru/seed` linking; add es equivalent (`language_code: "es"`, clip key `es/seed/...`, manifest empty). Add `sync_all/0` es test proving es included when packaged/present and skipped cleanly when absent; add `write_manifest_index_safely` es coverage if exposed indirectly. Existing `Release.sync` zh tests unchanged.
- `lib/language_app/dev_seed.ex` + `lib/mix/tasks/dev.seed.ex` + `test/language_app/dev_seed_test.exs`:
  - DevSeed currently seeds only Chinese vocabulary/story progress (`@words`, `@community_*` Chinese literals lines ~75-88, `Release.sync/0` default zh at ~119-120).
  - Existing test assertions L57-183, L184-285, L311-436, L470-500 assume Chinese words/titles, 6 saved words, 2 stories, demo manifest story IDs 271/138. Do not break these when adding Spanish. Decide whether `mix dev.seed` also seeds Spanish demo data; if yes, extend report assertions carefully (counts/words/story progress) and avoid changing existing Chinese expected counts/IDs. At minimum add es seed/content smoke test (e.g. `--no-content` path unchanged; es data only when packaged) or explicitly document dev seed remains Chinese-only.
  - `mix/tasks/dev.seed.ex` output only lists accounts; update only if new output language stats added.

## 5. Docs, SEO, marketing, legal, static assets
### Docs
- `docs/CONTENT.md`:
  - L31: legacy order sentence `"first 123 Chinese stories (and first 9 Russian stories)"` -> mention Spanish pinned set/count in `legacy_mobile_story_order.json`.
  - L59-68 offline seeding: add Spanish restore/seed note.
  - L70-93 commands: add `mix content.import_spanish [--file path]`; language options `ru|zh|es` for generate/publish/word_audio; note coverage still zh-only.
  - L127-134 add new `## 7. Spanish language content` section: dictionary file `priv/data/es/words.json`, import task, production data/licensing, seed manifest `priv/repo/seed_data/es/stories.json` (story/chapter/sentence counts), prompts/validator/tokenizer, TTS/default female word voice (`es-ES-...` chosen voice) + CEFR A1-C2, assessment disabled/reading aid, `es/seed` storage keys, mix tasks. Keep Russian section intact.
  - L5-26 vocabulary table/maintenance remain Chinese-specific — label as Chinese section or leave as HSK data section.
- `docs/MOBILE_API.md`:
  - L108-110 study-language parameter: `zh` default, `ru` and `es` supported; describe es `es/seed/...` prefix and CEFR 1..6; unknown 422; practice disabled for es; media manifest returns chosen language keys.
  - L719-745 ID algorithms lists: clarify dictionary/story ID namespace per language (`zh` HSK 11,008; `es` Spanish dataset count, `es` manifest order), story/chapter/sentence formulas per language manifest.
  - L747-756 legacy order: add first N Spanish stories pinned by fixture `"es"` and tests. Update range example only if adding language-specific ranges; custom offsets unchanged.
  - Other zh-specific prose (L292 audioKey seed, L376 levels 1..9, L536 levels 1..9, L694+ offsets) should note es CEFR 1..6/per-language where applicable.
- `docs/MANUAL_VERIFICATION.md`: update test count L288 after adding tests; L48 production boot sync/seed descriptions (es assets); add Spanish manual checks: `/welcome` Spanish option, `/es` library CEFR A1-C2, `/es/settings`, `/es/vocab/review` labels, `/es/car-mode`, mobile `?language=es`, `/attribution` es section. L328 `skipped: 18` and L101 story count are Chinese defaults; verify they remain unchanged.
- `README.md`: L8/10 intro & demo counts (mention Spanish dataset/story counts once added); L17-18 languages `/zh`, `/ru`, `/es`, onboarding, language notes; L193-197 commands add Spanish import/generate example; L348 not implemented list check; attribution section add Spanish.
- `docs/DEPLOYMENT.md:68` reserved admin prefixes `zh`/`ru` -> add `es`; `L162` capacity wording (Russian only) mention Spanish dataset/stories/media; R2 `es/seed/...` sync.
- `AGENTS.md:7` Iron Law lists `zh`/`ru` default female voices -> add Spanish pinned default female voice and enforce word/tone audio rule for es.
- `priv/data/README.md`: add Spanish dataset section (file, schema, license/source, counts, ordering) or link to `priv/data/es/ATTRIBUTION.md`.
- `priv/data/ATTRIBUTION.md:175-177`: add Spanish starter dictionary/production attribution section and link; create `priv/data/es/ATTRIBUTION.md` (Spanish fixture/source/license notices).
- `docs/OWNER_TASKS.md` / `docs/STORE_PUBLISH_BACKEND.md`: scan language mentions; update only where supported-language list/config or reserved prefixes documented.

### Controllers + templates (SEO/marketing/legal)
- `lib/language_app_web/controllers/welcome_controller.ex:55` meta description `"Mandarin Chinese or Russian"` -> include Spanish; L77-91 `language_options` add es card `%{code: "es", native: "Español", name: "Spanish", detail: "CEFR A1–C2 · ..."}`. Template `welcome_html/new.html.heex` loops options (`#welcome-language-#{code}`), no structural edit beyond options; tests add `#welcome-language-es`.
- `lib/language_app_web/controllers/marketing_controller.ex`:
  - L12 title, L13 page description; features body L26; FAQ L143 `"currently supports..."`; JSON-LD `inLanguage` L196 `["en","zh","ru"]` -> add `"es"`; screenshots/features counts unchanged unless adding marketing assets.
- `lib/language_app_web/controllers/marketing_html/index.html.heex`:
  - L115 hero badge `Mandarin + Russian · HSK 1–9 · CEFR A1–C2` -> include Spanish/CEFR; L143 prose; L273 stats `中文 · RU`; L403 level choice; L699 CTA; L731 footer tagline; L824 footer language list. Update tests in `marketing_controller_test.exs` (L84-88 asserts Mandarin Chinese/Russian/HSK/CEFR; add Spanish assertion, don't break exact feature/screenshot/FAQ counts unless intentionally changed).
- `lib/language_app_web/controllers/sitemap_controller.ex`:
  - L34-62 sitemap only includes public root/privacy/terms + `/stories/:id`; decide whether `/es` or language-specific routes are listed (currently no `/ru` either). If adding language routes, update `test/language_app_web/seo_test.exs:68-80` and robots disallows if needed.
  - L67-120 `llms.txt`: L73 description, `## Languages` lines ~103-106 list only Chinese/Russian -> add Spanish; update `marketing_controller_test.exs:181-207` assertions.
  - `robots/2` L13-31: add `/es`-scoped private paths if relevant (`/es/vocab`, `/es/settings`, `/es/account`) — currently general paths disallow only unprefixed; consider `/es/`/`/ru/`; tests in seo_test L31-41 may need updates if changed.
- `lib/language_app_web/controllers/legal_controller.ex`: privacy/terms descriptions say Mandarin Chinese (L? terms page_description line ~34; privacy template L14). Update descriptions/templates:
  - `legal_html/attribution.html.heex:21-28` add Spanish vocabulary/story section + link `priv/data/es/ATTRIBUTION.md`; L30-37 audio/generation tooling mention es voices/segmentation if applicable; L39-44 license links if new licenses.
  - `legal_html/privacy.html.heex:13-15` `"Mandarin Chinese graded-reading app"` -> Mandarin Chinese, Russian, and Spanish; check terms `legal_html/terms.html.heex:72-79` attribution mentions only CC-CEDICT/HSK -> add Spanish license/attribution summary (test `seo_test.exs:104-110` asserts CC-CEDICT remains).
  - `test/language_app_web/live/language_switching_test.exs:108-114` attribution test add `"Spanish"` and Spanish source string (e.g. chosen attribution/license).
- `lib/language_app_web/live/settings_live.ex:253-271` `language_options` add es card; update tests.
- `lib/language_app_web/language_helpers.ex`: despite moduledoc, most helpers are already generic (`language_path` uses `"/#{code}"`); exceptions:
  - L6-13 docs only mention ru/zh -> add es docs.
  - L74-86 `route_language_path/3` guard only `prefix in ["/zh", "/ru"]` -> include `"/es"` (critical: otherwise connected patches on `/es` fall back to `language_path` and may lose literal `/es` prefix).
  - L100-112 `language_switch_path/2` is effectively generic, but L110 `other_language/1` only maps zh->ru else zh -> decide behavior for 3 languages (`other_language` must not return zh for ru/es incorrectly; tests need definition).
  - L124-147 `strip_language_prefix/1` and `route_prefix/1` hard-code `/ru` and `/zh` -> add `/es` (critical for switch paths, route prefix parsing, tests).
  - L148-154 `language_switch_label` add `"es" -> "Español"` (or chosen native label).
- `lib/language_app_web/admin_routes.ex:12` `@reserved_prefixes ~w(zh ru)` -> add `es`; `docs/DEPLOYMENT.md:68`; `admin_live_test.exs:85-92`.
- `lib/language_app_web/router.ex:30-35` pipelines `:language_zh`, `:language_ru`; add `:language_es`; L197 language-prefixed route generation list `[{"zh", :language_zh}, {"ru", :language_ru}]` -> add `{"es", :language_es}` (covers all `/es/...` routes).
- `lib/language_app_web/plugs/put_language_session.ex:3` doc says `ru`/`zh` -> update comment; behavior likely generic.
- `lib/language_app_web/live/car_mode_live.ex:2993,3022` JS `carModePaths` array includes only `/car-mode`, `/zh/car-mode`, `/ru/car-mode` -> add `/es/car-mode`; `car_mode_live_test.exs:51` exact source assertion must update.
- `lib/language_app_web/components/layouts.ex` footer is generic (`@language_name`); nav generic; verify any language list/branding. No hard-coded counts found in layout/nav.
- `lib/language_app_web/controllers/marketing_controller_test.exs`:
  - L39-42 asserts exact feature/screenshot/FAQ counts (8/8/6) and screenshot path list; adding marketing Spanish screenshots would require new static assets under `priv/static/images/marketing/` (currently 8 webp files: `reader`, `number-listening`, `library`, `flashcards`, `spot-your-number`, `listening-game`, `vocabulary`, `tone-guess`) and test updates. If no new assets, keep counts and just add Spanish text; decide explicitly.
  - L84-88 / L181-207 asserts marketing/llms text contains Mandarin Chinese, Russian, HSK, CEFR; add Spanish.
  - L200+ `llms.txt` languages list update.
- `test/language_app_web/seo_test.exs`: sitemap/robots/legal tests. If `/es` routes added to sitemap/robots, update L31-41 and L68-80. `terms`/`privacy` tests L104-110 keep CC-CEDICT; add Spanish attribution assertions if terms template updated.
- Static assets: `priv/static/images/marketing/*` only referenced by marketing template/test; no language-specific asset files exist. No Spanish flag/screenshot assets required unless design adds them; if added, update `@screenshots` and marketing test.

## 6. Risky assertions / hidden assumptions to watch
- **Two-language binary branches** (not grep-able as count): `ContentIds.hsk_path/manifest_path/word_audio_key` (`content_ids.ex:72-87,225-227`), `SeedManifest.default_path` (`seed_manifest.ex:44-49`), `SeedAssets.default_root` (`seed_assets.ex:93-98`), `MediaManifest.root/manifest` (`media_manifest.ex:38-67`), `CatalogCache @languages` (`catalog_cache.ex:24`), `Speech.valid_voice?` (`speech.ex:153`), `Release.sync/sync_all/sync_seed_assets/link_opts` (`release.ex:71,97-133,258+,310-333,418`), `LanguageHelpers.route_language_path/strip_language_prefix/route_prefix/other_language`.
- **Validation inclusions**: `lib/language_app/settings/user_settings.ex:127`, `lib/language_app/library/story.ex:147`, `lib/language_app/custom_stories/request.ex:122`, `lib/language_app/vocabulary/dictionary_entry.ex:70` validate `~w(zh ru)`; add `es` + tests rejecting invalid language still.
- **Hard-coded counts**: `mobile_api/content_ids_test.exs:48` (11,008 zh dictionary), `russian_content_test.exs:99` (19 Russian stories), `content_ids_test.exs:299,326` (123 zh, 9 ru), `marketing_controller_test.exs:39-42` (8/8/6), `dev_seed_test.exs` (6 words/2 stories, mobile IDs 271/138), Chinese manifest L302 anchor IDs. Do not change zh/ru expected values when adding es; add separate es assertions.
- **Exact string/source assertions**: `car_mode_live_test.exs:51` source contains exact `carModePaths` array; `language_switching_test.exs:108-114` attribution text; `marketing_controller_test.exs` text + JSON-LD `inLanguage`; `seo_test.exs` metadata/canonical/route lists; `language_onboarding_test.exs:38-44` exact welcome IDs.
- **Route order/404**: `/es` must parse as language, not admin prefix (`admin_routes.ex` reserved list) or unknown 404 (`language_switching_test.exs:80`). Router literal route generation list must include es; otherwise `/es/...` routes 404 or hit admin `/:admin_prefix`.
- **Persistent-term caches**: adding es data requires `@cache_languages`/`@languages` and reset tests; otherwise stale es cache across tests or `ContentIds.reset/0` fails to clear es. Process-dictionary `ContentIds.current_language` also persists per test process — restore in tests.
- **Legacy manifest append-only**: Spanish manifest order must be pinned (fixture `"es"`), never reorder; do not touch zh/ru fixture arrays or existing anchors.
- **Seed assets/media prefixes**: `es/seed` vs `seed`/`ru/seed`; ensure `SeedAssets.default_root("es")`, `WordAudio.link_seed_audio!` prefix, `MediaManifest` root env key, `Storage` paths, `.dockerignore` includes `priv/static/uploads/es/seed/**` if adding tracked assets. Check `fly.toml`/Dockerfile only generic.
- **Release boot**: `Release.setup` only writes compact manifest indexes for `zh/ru`; missing es index falls back but should add es to avoid slow boot. `sync_all` must not force es sync when no es data/DB rows exist (mirror Russian optional availability), otherwise boot fails if es fixture absent.
- **`other_language/1` semantics**: with 3 languages, any code relying on "the other language" toggle (though library hides switch; settings cards used) must not silently map es->zh in tests/helpers. Inspect callers before changing; add explicit test for es->zh/es->ru settings.
- **Docs/tests asserting old wording/counts**: README/docs test count `424 tests` (`docs/MANUAL_VERIFICATION.md:288`) and story counts (31/18/156) will change as tests/content added; update exact numbers after final test run.

## 7. Recommended test plan for Spanish parity
1. **Unit (fast)**
   - `languages_test.exs`: registry/normalize/supported/levels/labels/features/data/speech for `es`; keep zh/ru assertions.
   - `settings_test.exs`: persist `default_language: "es"`, reject `fr`.
   - New `spanish_import_test.exs` + `spanish_content_test.exs`: import words/forms `language_code: "es"`, tokenizer/validator/prompt pipeline, speech default female voice + SSML locale + `es/seed` word audio key, seed manifest restore scoped `es` vs `zh`/`ru`, CEFR levels 1..6/custom request/pipeline tokens.
   - `word_lookup_test.exs`, `speech_test.exs`, `tokenizer_language_test.exs`: add es voice/SSML/locale maybe fallback; ensure zh/ru unchanged.
2. **Mobile ID + mobile API**
   - `content_ids_test.exs`: es paths/prefix, es dictionary deterministic IDs/count, es manifest legacy-order test (`fixture["es"]`), reset clears es cache, scoping `put_language("es")` isolates from zh/ru; keep zh/ru pin tests green.
   - `controllers/mobile/language_test.exs`: `?language=es` dictionary/audioKey, practice disabled, media manifest `es/seed`, community levels [1..6].
   - `catalog_controller_test`, `media_manifest_test`, `media_controller_test`, `sync_controller_test`, `custom_story_controller_test`: add es payload/filter/cache/media/root cases.
3. **LiveView/controller UX (URL/reload per Iron Law)**
   - `language_onboarding_test.exs`: welcome renders es option; choose es -> `/es` session persisted; reload/reconnect `/es`; `/welcome` redirects `/es`; unprefixed `/` live_redirects `/es`; signed-in settings persistence, login restore, logout keeps es.
   - `language_switching_test.exs`: `/es` library isolation/isolation from zh/ru; `/es/stories/:id` reader + cross-language ID rejection; default_language es redirects/query preservation; settings card es switch/persist; `/es` nav links and hidden zh-only features; CEFR labels in library/car/custom/flashcards; literal `/es` patch prefix; unprefixed `/stories/:id` redirect to `/es/...?...`; attribution es license.
   - `car_mode_live_test.exs` carModePaths source + `/es` prefix loop; `library_live_test` es progress shelf; `custom_story_live_test` es custom route; `flashcards_live_test` es isolation; `vocab_live_test` es import feedback; `settings_live_test` es card.
4. **SEO/marketing/legal**
   - `marketing_controller_test.exs`: `/`, `/marketing`, `/llms.txt` mention Spanish; JSON-LD `inLanguage` includes es; if no new screenshots keep 8/8/6 and assert existing assets 200. `seo_test.exs`: sitemap/robots behavior (if routes added), privacy/terms/attribution metadata, keep CC-CEDICT; `language_switching_test` attribution checks Spanish notice. Test `/attribution` contains `priv/data/es/ATTRIBUTION.md` reference content.
5. **Mix tasks**
   - `content_tasks_test.exs`: Spanish parse_levels (`1-6`, A1/B2/a2, 7 raises), `next_slot_slugs(...,"es")`; `content.generate_stories --language es` accepted (fake providers); coverage rejected for es like ru; `content.import_spanish` fixture summary output; word audio task `--language es` prefix `es/seed`.
   - `content_publish_test.exs`: parse_args `--language es`, `--coverage --language es` rejection, manifest/default levels for es.
6. **Release/seeds/dev seed**
   - `release_test.exs`: es `sync/1` imports es dictionary only when empty, restores es manifest with `language: "es"`, links `es/seed` word audio, syncs `es/seed` assets; `sync_all` includes es when data/DB exists and skips when absent; `write_manifest_index_safely` handles es; zh/ru tests unaffected.
   - Seed smoke test/`dev_seed_test.exs`: `mix dev.seed --no-content` existing Chinese assertions unchanged; if adding Spanish seed block to `priv/repo/seeds.exs` / DevSeed, assert es dictionary/stories restore without changing Chinese counts/IDs; test `mix content.import_spanish` idempotent.
7. **Verification commands**
   - `mix test test/language_app/languages_test.exs test/language_app/settings_test.exs test/language_app/content/spanish_*_test.exs`
   - `mix test test/language_app/mobile_api/content_ids_test.exs test/language_app_web/controllers/mobile/language_test.exs test/language_app_web/controllers/mobile/catalog_controller_test.exs test/language_app_web/controllers/mobile/media_manifest_test.exs`
   - `mix test test/language_app_web/live/language_onboarding_test.exs test/language_app_web/live/language_switching_test.exs test/language_app_web/live/car_mode_live_test.exs test/language_app_web/live/settings_live_test.exs`
   - `mix test test/language_app_web/controllers/marketing_controller_test.exs test/language_app_web/seo_test.exs`
   - `mix test test/mix/tasks/content_tasks_test.exs test/mix/tasks/content_publish_test.exs test/language_app/release_test.exs test/language_app/dev_seed_test.exs`
   - `mix precommit` (per AGENTS.md, after implementation; note format/deps.unlock may modify tree).
