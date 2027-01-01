# Adding Spanish (`es`) — Language Surface Audit

Third study language: code `es`, CEFR levels 1..6 (A1..C2, labels identical to Russian's `@labels`).
Default language remains Chinese (`zh`, unprefixed routes). Russian uses `/ru` prefix; Spanish must use `/es`.

Legend: `L` = file:line; all paths under `lib/`.

---

## 1. Files / lines (what exists today)

### 1.1 Registry, normalization, helpers
- `language_app/languages.ex:31` `@modules %{"zh" => Chinese, "ru" => Russian}`; aliases `:8`; `normalize/1` `:69-82` (zh/zh-cn/chinese/mandarin, ru/ru-ru/russian only); callbacks `:12-24`; `default/0` `:39`.
- `language_app/languages/russian.ex` — template for `Languages.Spanish` (`code/0 :21`, `level_range/0 1..6 :35`, `level_label :38`, `features :58-74`, `speech :77-92`, `data :104-113`).
- `language_app_web/language_helpers.ex` — `language_prefix/1 :17-20` (ru only, else `""`); `language_path/2 :62-63` (generic: non-zh prefixed); `route_language_path/3 :81` guard `prefix in ["/zh", "/ru"]`; `language_switch_path/2 :102-104`; `other_language/1 :108-112` (zh↔ru binary); `strip_language_prefix/1 :116-123` (only /ru,/zh); `route_prefix/1 :132-137` (only /zh,/ru); `language_switch_label/1 :143-148` (zh/ru only). Docs `:6,:12,:74,:127`.
- `language_app_web/language_hook.ex:31,38,44,51-53,102` — `"zh"` defaults; `:set_language :64` uses `Languages.get/1` (works once registry updated).
- `language_app_web/plugs/put_language_session.ex` — literal string `language` (no branch; doc `:5` mentions ru/zh).
- `language_app_web/plugs/mobile_language.ex:29` — uses `Languages.normalize/1`; default `"zh"` `:16-19`.

### 1.2 Routes
- `language_app_web/router.ex:31-37` pipelines `:language_zh`, `:language_ru` only; `:197` loop `for {lang, pipeline} <- [{"zh", :language_zh}, {"ru", :language_ru}] do` generating `/zh`+`/ru` live_sessions (`:199-243`). Unprefixed routes `:145-190` (library, car-mode, community, stories/:id, vocab, tags, categories, review, tone-guess, listen, listen/numbers, numbers/spot, practice, practice/setup, settings, account, custom, custom/new/:kind, custom/stories).
- `language_app_web/admin_routes.ex:12` `@reserved_prefixes ~w(zh ru)`.

### 1.3 Welcome / onboarding / settings / auth
- `language_app_web/controllers/welcome_controller.ex:60-63` `page_description` "Mandarin Chinese or Russian"; `:76-90` `language_options/0` hardcoded 2 cards.
- `language_app_web/controllers/welcome_html/new.html.heex` — iterates options dynamically (no hardcode; layout is 1-column).
- `language_app_web/user_auth.ex:177-186`; `user_registration_controller.ex:101` — `Languages.normalize` (generic).
- `language_app_web/live/settings_live.ex:50-87` `set_language` (`push_navigate "/#{code}/settings"`); `:253-269` `language_options/0` 2 hardcoded; `:276-296` `pinyin_options` labels; `:389-391` `grid-cols-2`; `:456` reading-aid label from features; `:492` `:tones` gate; `:259` `level_label("zh",1)` hack.
- `language_app/settings/user_settings.ex:32` default `"zh"`; `:127` `validate_inclusion(:default_language, ~w(zh ru))`.

### 1.4 LiveViews & components
- `live/library_live.ex:91-95` levels from DB (generic); `:154-163` redirect unprefixed `/` only when `default_language == "ru"`; `:386,:470,:807,:1230,:1238` `level_label` (generic); `:616-619` `library_base_path/2` hardcoded `/zh`/`/ru`; `:697` `greeting/1` ru→"Привет" else "你好"; `:995,:1004` feature gates; `:1115` placeholder "Search English, pinyin, or Chinese characters…".
- `live/custom_story_live.ex:444` `default_level = if language_code == "ru", do: 1, else: 3`; `:463` default `"zh"`; `:523-524` levels/labels from `Languages` (generic); `:551-554` `level_preference_label` ru→"CEFR level" else "HSK level preference"; `:797-804` prompt placeholder Moscow/Beijing; `:825` word-list placeholder; `:832-845` word-list help copy; `:995` join separator ru `", "` else `"、"`; `:1070-1082` unrecognized copy Russian dict vs HSK dict.
- `live/vocab_live.ex:1211` placeholder "Hanzi, pinyin, or English"; `:1266-1286` `import_copy/1` ru clause + Chinese fallback; `:958,:978` feature gates; `:53-57,:393-401,:496-497` language-scoped (generic).
- `live/reader_live.ex:88-89` language redirect; `:105,:119-133` `level_label`/`locale`/`name` (generic); `:1671` `pinyin_mode` attr.
- `components/reader_components.ex:420` level_label(@language||"zh"); `:498` hardcoded `level_label("zh", ...)` in Chinese char breakdown; `:934` `tones?` gate; `:2617-2631` `reading_aid_label/1` + `pinyin_mode_label/2` only ru vs "Pinyin".
- `live/car_mode_live.ex:1707,:1787` level_label (generic); `:1833,:1939,:2042,:2084` UI/aria strings hardcoded "Chinese"; `:2993,:3022` JS `carModePaths = ["/car-mode", "/zh/car-mode", "/ru/car-mode"]`.
- `live/community_live.ex:24,:81,:136,:288,:416` language-scoped/level_label (generic).
- `live/flashcards_live.ex:773,:1284,:1383` level_label (generic).
- `live/listening_game_live.ex:52-57`, `number_spot_live.ex:24-29`, `numbers_listen_live.ex:23-28`, `practice_live.ex:35-40`, `practice_setup_live.ex:22-27`, `tone_guess_live.ex:42-47` — `mount(%{assigns: %{language_code: "ru"}})` guard only; `@levels 1..9` (tone_guess:37, listening:41, practice_live:31, practice_setup:18).
- `components/layouts.ex:76` language default; `:135-145` footer `language.name`; `:171` `:assessment` nav gate; `:202-213` `@default_description` + JSON-LD "Mandarin"/`alternateName`; `:282,:303` brand tagline "Mandarin Graded Reader".
- `components/layouts/root.html.heex:4` default title "BornFluent — Mandarin Graded Reader"; `:28` og:image:alt.
- `components/vocab_components.ex:375` `level_label(language||"zh",...)`; `components/library_components.ex:25,:68` language generic; `settings_components.ex` none.

### 1.5 Marketing / legal / SEO
- `language_app_web/controllers/marketing_controller.ex:12-13` page title/description, `:26`, `:61`, `:82-85`, `:103`, `:111-117`, `:143` FAQ answer, `:163`, `:193` alternateName, `:196` `"inLanguage" => ["en","zh","ru"]`.
- `controllers/marketing_html/index.html.heex:115,143,254,265,403,699,731,824`.
- `controllers/sitemap_controller.ex:73` llms summary, `:102-103` language bullets, `:121`; sitemap `:37-49` story URLs unprefixed only.
- `controllers/legal_controller.ex:33` terms description Mandarin-only; `legal_html/attribution.html.heex:12-36` Chinese + Russian attribution sections.

### 1.6 Mobile API
- `mobile_api/catalog_cache.ex:24` `@languages ["zh","ru"]` (reset loops `:28,:40,:49`).
- `mobile_api/media_manifest.ex:17` `@languages ["zh","ru"]`; `:39-60` `root/1` ru branch else Chinese root; `:66` `manifest/1` `if language in ["ru"]... else "zh"`; `:90` `key_prefix` ru/seed else seed.
- `mobile_api/content_ids.ex:44-50` priv paths + `@cache_languages ["zh","ru"]`; `:72-87` `hsk_path/1`, `manifest_path/1` ru vs zh; `:226` `word_audio_key/2` prefix; `:60-68` language scope; `:545-587` cache keyed by language.
- `mobile_api/word_list_validation.ex:6-8` doc, `:15-16` `@han_only`/`@cyrillic_only`, `:92` `Languages.max_level`, `:131` `if language == "ru"`; `:134` split regex (generic punctuation).
- `mobile_api/sync_revision.ex:96` legacy zh watermark only (leave).
- `controllers/mobile/catalog_controller.ex:43-44` default `"zh"`; `community_controller.ex:68-85` `Languages.levels` (auto); `custom_story_controller.ex:19-22` `Speech.voice_options(language)` (auto), `:229` `Params.parse_hsk_level`; `listening_controller.ex:56-97` generic; `practice_controller.ex:68,:235` `feature?(:assessment)`; `media_controller.ex:101` `ensure_public_key("ru/seed/" <> _)`, `:330` `cache_control("ru/seed/" <> _)`.
- `controllers/mobile/params.ex:39-45` `parse_hsk_level/1` fixed 1..9.
- `mobile_json.ex:118` `pinyinMode`, `:142,:149,:161-174,:235,:250` `pinyin` fields (shared wire contract; hold stress marks for ru, will hold stress/reading aid or empty for es); `:414-451` language filter via `ContentIds.current_language` (generic).
- `mobile_api/sync.ex:680-799` language via `ContentIds`.

### 1.7 Contexts / domain
- `language_app/vocabulary.ex:1393` `valid_import_token?` `if language == "ru", do: Cyrillic, else: Han`; `:522,:633,:644,:743,:789,:822,:939,:967,:988,:1018,:1096` language-parameterized (default "zh").
- `language_app/library.ex:74,:87-92,:206-210,:850-851` language-parameterized (default "zh").
- `custom_stories/word_pool.ex:131` `tokenizer("ru")`, `:136,:143` split/word regex ru vs Han.
- `custom_stories/request.ex:122` `validate_inclusion(:language_code, ~w(zh ru))`; `:146-151` level range via language module; `:168` `Speech.valid_voice?/1` (no language).
- `library/story.ex:147` `validate_inclusion(:language_code, ~w(zh ru))`; `:142` `hsk_level` 1..9.
- `vocabulary/dictionary_entry.ex:68` `hsk_level` 1..9; `:70` `validate_inclusion(:language_code, ~w(zh ru))`.
- `vocabulary/dictionary_form.ex:19` default `"ru"`.
- `custom_stories.ex:141-146,:204,:416,:459,:550,:856-906,:1018-1036` language via param / `Languages` (generic).
- `practice/assessment.ex` — provider-neutral, no language branch; capability is `Languages.feature?(:assessment)` (Chinese true, Russian false).
- `practice/word_audio.ex:52` `word_voice/1` → `Speech.default_voice`; `:57` `locale = if String.starts_with?(voice,"ru-"), do: "ru-RU", else: "zh-CN"`.

### 1.8 Speech / content pipeline / generation (secondary; needed to produce es content)
- `content/speech.ex:37-40` Russian voices; `:97` env voice only for zh; `:112-113` `default_voice/1`; `:153-165` `valid_voice?/2`; `:213-217` `voice_options/1`; `:225` `voices_for_gender/2`; `:243-245,:265` `voices/1` (only ru/zh, else Chinese); `:372-373` `normalize_language/1` (only ru else zh).
- `content/seed_assets.ex:94-95` `default_root/1` ru branch; `content/seed_manifest.ex:46-47` `default_path/1` ru branch.
- `content/cover.ex:91,:95,:105,:339` ru-only defaults/text metrics.
- `content/pipeline.ex:409,:573,:1533,:1665,:1917` ru vs zh branches (title fallback, chapter title, custom title script match, slug prefix).
- `content/workers/generate_audio_worker.ex:218-220` key prefixes; `generate_story_worker.ex:163,:406,:458`; `verify_story_worker.ex:249-251`.
- `content/seed_generator.ex:400-418,:501`; `content/listening_grader.ex:101` ru script cap else Chinese leniencies.
- `content/word_breakdown.ex:143,:348,:383,:453,:469` Han-only (guarded `language == "zh"`; generic fallback OK); `content/word_lookup.ex:255` `chinese_entry?` (Cedict only).
- `content/tokenizer/russian.ex:96,:258` hardcodes `language_code == "ru"`; `content/tokenizer.ex:146-148` `load_index(language: ...)` generic; `content/validator/russian.ex:415` hardcoded `"ru"` label.
- `content/deepseek/client.ex:294` `prompt_pack(language)` (dispatch).
- `content/prompts.ex` (Chinese pack), `prompts/russian.ex` (CEFR pack), `validator.ex` (Chinese, `level in 1..9`, Han regex), `validator/russian.ex`, `tokenizer/russian.ex` — Spanish needs parallel modules.
- `content/import_russian.ex` + `russian_import.ex` — model for Spanish import.

### 1.9 Release / boot / seeds / tasks
- `release.ex:71` manifest-index loop `["zh","ru"]`; `:100-118` seed-asset sync zh + ru block; `:268-269` default manifest/dict paths `if language == "ru"`; `:287` cedict only zh; `:320-321` `sync_all` filter `["zh","ru"]` + `russian_sync_available?`; `:360-390` path checks hardcoded ru; `:418` link prefix ru/seed else seed; `:443` import ru vs hsk.
- `application.ex:53-59` warms `MediaManifest.manifest()` = zh only.
- `priv/repo/seeds.exs:98-140` Russian dictionary/manifest/audio seeding block only.
- `priv/repo/migrations/20261228233133_add_language_support.exs:6,:14,:40,:26` defaults `"zh"`, `dictionary_forms` default `"ru"`.
- `mix/tasks/content.generate_stories.ex:66` message, `:90` default levels ru→1-6 else 1-9, `:248` `level_error_message("zh", ...)`; `content.generate_word_audio.ex:66` message; `content.publish.ex:189` default levels ru, `:250` `language == "zh"`.
- `priv/data/ru/words.json`, `priv/repo/seed_data/ru/stories.json` exist; `priv/data/es/` and `priv/repo/seed_data/es/` do not.

---

## 2. What breaks for `es`

1. **`Languages.normalize("es")` returns nil** → `/welcome` submit 422, `/es/*` unavailable, mobile `language=es` 422, `user_settings.default_language="es"` validation error, session `language_code` never set. Everything else cascades from this.
2. **No `Languages.Spanish` module** → `Languages.get("es")` nil; any code path calling `get!` raises (reader, custom story, level labels).
3. **No `/es` routes** → `language_path("es", "/")` yields `/es` but router 404s; `language_helpers.language_prefix/1` returns `""` for `es` (lands on Chinese unprefixed routes), `route_language_path/3`/`route_prefix/1`/`strip_language_prefix/1` do not recognize `/es`.
4. **Hard-coded DB `validate_inclusion`** (`user_settings:127`, `story:147`, `dictionary_entry:70`, `custom_stories/request:122`) rejects `"es"` rows.
5. **UI copy/labels**: greeting (`library_live:697`), search placeholders, custom-story prompts/word-list copy/separators (`custom_story_live:444,551,797-845,995,1070`), vocab import copy (`vocab_live:1266`), reader reading-aid labels (`reader_components:2617-2629`), car-mode "Chinese" strings, brand tagline (`layouts:282,303`), root default title (`root.html.heex:4,28`).
6. **Onboarding/settings choosers** (`welcome_controller:76-90`, `settings_live:253-269`) omit Spanish; settings grid `grid-cols-2` mis-lays 3 cards.
7. **Signed-in default redirect** (`library_live:154-163`) only handles `"ru"`, so a user with `default_language: "es"` hitting `/` stays on Chinese library.
8. **Feature-gated routes**: direct `/es/vocab/tone-guess`, `/es/vocab/listen`, `/es/practice`, `/es/practice/setup`, `/es/vocab/review` are NOT blocked (mount guards check only `"ru"`), and these views default to Chinese `@levels 1..9` / Han pools. With `es` features false, nav links hide but direct URLs must redirect (as they do for ru).
9. **Mobile**: `language=es` rejected by MobileLanguage until normalize updated; then `ContentIds.hsk_path/manifest_path` return Chinese files, `CatalogCache`/`MediaManifest` reset loops skip es (stale cache), `MediaManifest.root/manifest` fall to Chinese root/keys, `word_audio_key` returns `seed/...` not `es/seed/...`, `MediaController` public-key/cache-control allow only `seed/` and `ru/seed/` (es media 404), `Params.parse_hsk_level` accepts 7..9 and rejects "A1".
10. **Vocabulary imports / custom word lists** (`vocabulary:1393`, `word_pool:131-143`, `word_list_validation:131`) classify Spanish as Han/Chinese.
11. **Speech**: `Speech.default_voice("es")` returns Chinese voice; `voices("es")` returns Chinese voices; `valid_voice?` rejects Spanish voices; `normalize_language` maps es→zh. Iron Law requires Spanish default female voice pinned.
12. **Content generation**: workers/pipeline/seed_generator/cover derive storage keys (`seed/`), slugs (`hsk1-...`), titles (Chinese defaults), and prompt/validator/tokenizer dispatch to Chinese modules. `release.ex`/`seeds.exs` never sync or seed Spanish.
13. **SEO/marketing/legal**: `inLanguage` lacks `es`, marketing FAQ says "currently supports Mandarin and Russian", attribution has no Spanish data-license section, `llms.txt` lists only zh/ru.
14. **Admin prefix reservation** (`admin_routes:12`) does not reserve `es`; `ADMIN_PREFIX=es` would collide after adding `/es` routes.

---

## 3. Exact changes needed (implementation checklist)

### Phase A — Registry + language module (unblocks everything)
1. `lib/language_app/languages.ex`: alias `Spanish`; `@modules %{"zh" => Chinese, "ru" => Russian, "es" => Spanish}`; `normalize/1` add `"es"`, `"es-es"`, `"spanish"`, `"espanol"`, `"español"`, `"castellano"`. Keep `@default_code "zh"`/`default/0` Chinese.
2. Create `lib/language_app/languages/spanish.ex` mirroring `russian.ex`: `code "es"`, `name "Spanish"`, `locale "es-ES"`, `level_range 1..6`, `level_label/from_string` identical CEFR `@labels` (consider extracting shared `Languages.Cefr` helper), `features` (decide: `reading_aid` true? label; `tones: false`, `tone_colors: false`, `tone_guesser: false`, `number_games: false`, `listening_game: false`, `custom_stories: true`, `car_mode: true`, `assessment: false`), `speech` with pinned default female voice (e.g. `es-ES-ElviraNeural`) via `Speech.default_voice`, `prompt_pack/validator/tokenizer` new Spanish modules, `data` paths `priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, `storage_prefix "es/seed"`, `slug_prefix "es"`, `level_system "cefr"`.

### Phase B — Persistence validations
3. Replace hardcoded `~w(zh ru)` with `Languages`/supported list: `settings/user_settings.ex:127`, `library/story.ex:147`, `vocabulary/dictionary_entry.ex:70`, `custom_stories/request.ex:122`. Consider `validate_inclusion(:language_code, Enum.map(Languages.all(), & &1.code()))` or add `Languages.codes/0`. (Level bounds 1..9 in story/dictionary_entry already admit 1..6; keep or derive from min/max.)

### Phase C — Routes/helpers
4. `router.ex`: add `pipeline :language_es do plug PutLanguageSession, "es" end` (~:37) and add `{"es", :language_es}` to loop `:197`.
5. `admin_routes.ex:12`: add `"es"` to `@reserved_prefixes`.
6. `language_helpers.ex`: `language_prefix/1 :17-20` return `"/#{Languages.code(language)}"` for non-zh (or use `language_path`); `route_language_path/3 :81` allow `/es` (prefer generic check via `route_prefix/1`); `strip_language_prefix/1 :116-123` and `route_prefix/1 :132-137` derive from `Languages.all()` names rather than hardcoded `/zh`,`/ru`; `language_switch_label/1 :143-148` add `"es" -> "Español"`; `other_language/1 :108-112` replace binary assumption with ordered cycle/list helper (update `lib/language_app_web.ex:123-125` imports if signature changes); update docstrings `:6,:12,:74,:127`.

### Phase D — Onboarding / settings / layout
7. `welcome_controller.ex:76-90`: add `%{code: "es", native: "Español", name: "Spanish", detail: "CEFR A1–C2 · ..."}` (prefer deriving from `Languages.all()`); update `page_description :62`.
8. `settings_live.ex:253-269`: add Spanish card; change grid `:389-391` to accommodate 3 (e.g. `grid-cols-3 sm:grid-cols-3` or responsive); verify `set_language` navigates `/es/settings`.
9. `layouts.ex:202-213`: update default description + JSON-LD (alternateName/inLanguage) to include Spanish; `:282,:303` replace hardcoded "Mandarin Graded Reader" with generic/language-aware tagline; `root.html.heex:4,:28` default title/alt.
10. `layouts.ex:171` already hides Practice when `assessment` false — confirm Spanish features.

### Phase E — LiveView copy & behavior
11. `library_live.ex`: `:154-163` generalize unprefixed `/` redirect to any non-zh `default_language` (use `language_path(default_language, "/")` with params); `:616-619` `library_base_path` add `/es` or reuse `LanguageHelpers.route_prefix/1`; `:697` `greeting/1` add es→"Hola" (prefer map keyed by code with fallback); `:1115` placeholder use language feature/name (e.g. "Search English, Spanish, or accents…"); copy `:11,:1115`.
12. `custom_story_live.ex`: `:444` default level branch on `Languages.data(code)[:level_system] == "cefr"` (or `min_level`) → 1; `:551-554` `level_preference_label` branch on level system (CEFR for ru+es); `:797-804` prompt placeholder add es (e.g. Madrid); `:825` word-list placeholder "hola, mamá, casa"; `:832-845` word-list help copy for Spanish; `:995` separator es `", "`; `:1070-1082` unrecognized copy "Spanish dictionary".
13. `vocab_live.ex`: `:1211` search placeholder language-aware; `:1266-1286` add `import_copy("es")` clause (instruction/label/placeholder "hola, mamá, casa"/invalid Latin+accents/empty).
14. `reader_components.ex:2617-2631`: derive `reading_aid_label` from `Languages.features(language)[:reading_aid_label]` (or add es branch) and `pinyin_mode_label` full label per language; `:498` char-card `level_label("zh", ...)` is Chinese-char-only (guard by chars present) — leave or pass @language.
15. `car_mode_live.ex`: replace hardcoded "Chinese" in strings `:1833,:1939,:2042,:2084` with target-language wording (or language name); add `"/es/car-mode"` to JS arrays `:2993,:3022`.
16. **Feature-gated route guards**: change `listening_game_live.ex:52-57`, `number_spot_live.ex:24-29`, `numbers_listen_live.ex:23-28`, `practice_live.ex:35-40`, `practice_setup_live.ex:22-27`, `tone_guess_live.ex:42-47` from `language_code: "ru"` pattern match to checking `@language_features` (`:listening_game`, `:number_games`, `:assessment`, `:tone_guesser`) and redirecting with a generic "not available for this language yet" flash. This covers es and any future language.

### Phase F — Mobile API
17. `catalog_cache.ex:24`: `@languages` → derive from `Languages.all()` or add `"es"`.
18. `media_manifest.ex:17`: `@languages` add `"es"`; `:39-60` `root/1` add es branch reading `:mobile_media_manifest_root_es` else `SeedAssets.default_root("es")`; `:66` normalize `language = Languages.code_or_default(language)` (drops es→zh currently); `:90` `key_prefix = Languages.data(language)[:storage_prefix]` (es/seed).
19. `content_ids.ex:44-50`: add `@es_hsk_*`/`@es_manifest_*` paths and `"es"` to `@cache_languages`; `:72-87` `hsk_path/1`/`manifest_path/1` branch on `Languages.data(code)` (add es); `:226` `word_audio_key` prefix from `Languages.data(current_language())[:storage_prefix]` (or es branch).
20. `word_list_validation.ex:15-16`: add `@latin_only` regex (Spanish letters incl. `ñÑáéíóúüÁÉÍÓÚÜ` + spaces/hyphens); `:131` branch on language module/`es`.
21. `media_controller.ex:101` add `ensure_public_key("es/seed/" <> _)`; `:330` add `cache_control("es/seed/" <> _)` (or derive prefix from `Languages.all()`).
22. `params.ex:39-45`: replace fixed `parse_hsk_level` with language-aware parse (accept 1..6 for es; optionally `Languages.parse_level/2` accepting A1..C2) and have `custom_story_controller.ex:229` pass `ContentIds.current_language()`; update tests/fixtures expecting 1..9 for zh.
23. `catalog_controller.ex:43-44` uses `"zh"` default — keep (contract default); `mobile_language.ex` doc update (`:5`) — behavior automatic after Phase A.
24. `mobile_json.ex`: no language branch; document that `pinyin` field carries stress marks/reading aid for es or empty string; verify `dictionary_entry`/`sentence`/`token` serializers work with empty `pinyin` and `traditional` nil (they do).

### Phase G — Contexts
25. `vocabulary.ex:1393`: `valid_import_token?` use per-language regex from language module/helper (es Latin+accents), not `ru`/else.
26. `custom_stories/word_pool.ex:131-145`: add `tokenizer("es")` → Spanish tokenizer; split/word regex for es Latin (`~r/[^\p{Latin}]+/` approximations); prefer `Languages.tokenizer(language)`.
27. `custom_stories/request.ex:168`: pass language to `Speech.valid_voice?(voice, language)` so Spanish voices validate.

### Phase H — Speech + content pipeline
28. `content/speech.ex`: add Spanish voice constants (female/male/default female), `default_voice/1` es branch, `voices/1` es branch, `valid_voice?/2` es branch, `normalize_language/1` add `"es","es-ES","es-ES"`, `voice_options/1`/`voices_for_gender/2` inherit.
29. `practice/word_audio.ex:57`: derive locale from language (or `Languages.locale`) instead of `ru-` vs `zh-CN`; `:142,:254` resolve_voice passes language (already).
30. `content/seed_assets.ex:94-95`, `content/seed_manifest.ex:46-47`: add es branches (or use `Languages.data`).
31. `content/cover.ex:91,:95,:105,:339`: es defaults (Spanish title fallback, "A Graded Story", char width/font metrics).
32. `content/pipeline.ex:409,:573,:1533,:1665,:1917`; `workers/generate_audio_worker.ex:218-220`; `workers/generate_story_worker.ex:163,:406,:458`; `workers/verify_story_worker.ex:249-251`; `content/seed_generator.ex:400-418,:501`; `content/listening_grader.ex:101`: add es branches or derive prefix/labels/scripts from `Languages`/`data` (`storage_prefix`, `slug_prefix`, `level_system`).
33. Create `content/prompts/spanish.ex`, `content/validator/spanish.ex`, `content/tokenizer/spanish.ex`, `content/spanish_import.ex` + `mix content.import_spanish` (mirror russian modules; tokenizer must parameterize `language_code == "es"` instead of copying the hardcoded `"ru"` at `tokenizer/russian.ex:96,:258`; validator error message must not hardcode `"ru"`).
34. `content/word_breakdown.ex`/`word_lookup.ex` — Han paths already guard `language == "zh"`; verify Spanish cards use generic `pinyin`/lemma fields (`WordBreakdown.build_cards/2`).
35. `content/validator.ex` level guard `1..9` and `prompts.ex` remain Chinese-only; Spanish uses own modules via `Languages.prompt_pack/validator/tokenizer` (pipeline already dispatches — verify `pipeline.ex:1040,1233,1415` and `verify_story_worker.ex:60-61`).

### Phase I — Release / boot / seeds / tasks
36. `release.ex:71` add `"es"`; `:100-118` refactor per-language seed-asset sync loop over languages with roots; `:268-269` default paths via `Languages.data`; `:320-321` `sync_all` iterate all supported languages with generic `sync_available?` (rename `russian_sync_available?`, `:360-390` build packaged path from `Languages.data`); `:418` prefix from `data.storage_prefix`; `:443` add Spanish import branch.
37. `application.ex:53-59`: optionally warm manifest per language (at least ensure es cache builds lazily; acceptable to leave).
38. `priv/repo/seeds.exs:98-140`: add Spanish seeding block (`priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, `SeedAssets.default_root("es")`, `prefix: "es/seed"`).
39. `mix/tasks/content.generate_stories.ex:90,:248,:66`; `content.publish.ex:189,:250`; `content.generate_word_audio.ex:66`: replace `language == "ru"`/`else` with `Languages.min_level/max_level` & `level_system`, and update error messages to list all supported codes.
40. Add data fixtures/files `priv/data/es/words.json` + `priv/data/es/ATTRIBUTION.md` + `priv/repo/seed_data/es/stories.json` (or make release tolerate absence like ru path checks).

### Phase J — SEO / marketing / legal
41. `marketing_controller.ex:12-13,:26,:103,:143,:193,:196`: add Spanish to title/description/FAQ/JSON-LD `inLanguage` (`"es"`) and alternateName.
42. `marketing_html/index.html.heex:115,143,254,265,403,699,731,824`: add Spanish copy (e.g. "Mandarin + Russian + Spanish · HSK 1–9 · CEFR A1–C2").
43. `sitemap_controller.ex:73,:102-103,:121`: add Spanish language bullet/summary.
44. `legal_controller.ex:33` terms description; `legal_html/attribution.html.heex:12+` add "Spanish vocabulary and stories" section; check privacy/terms for language lists.

### Phase K — Tests (Iron Law: behavior changes need tests, incl. URL param/reload restore)
45. Extend `test/language_app/languages_test.exs` (registry/normalize/levels/features/data/speech for `es`); add `/es` mirror tests analogous to `test/language_app_web/live/language_switching_test.exs` and `language_onboarding_test.exs` (welcome `#welcome-language-es`, session persistence, reload/reconnect, default_language → `/es`, cross-language story redirect, `#library-greeting` "Hola", attribution); `test/language_app_web/controllers/mobile/language_test.exs` (`?language=es` dictionary/catalog/media-manifest/community levels 1..6, unsupported still 422); mobile media controller es/seed key test; `params` level parsing; settings switcher `#settings-language-es`; feature-redirect tests for `/es/vocab/tone-guess`, `/es/practice`, `/es/vocab/listen`; `custom_story_live_test` Spanish copy; `reader_components` label tests.
46. Update test helpers/fixtures if they assert `~w(zh ru)` (`test/support/conn_case.ex:74,97-104` default `"zh"` unchanged but allow `es` session).

---

## 4. Existing patterns to reuse

- **Russian implementation as blueprint**: `.claude/plans/add-russian-language/plan.md` (Phases 1–9) and `lib/language_app/languages/russian.ex` + `content/{prompts,validator,tokenizer}/russian.ex` + `content/russian_import.ex` + `mix content.import_russian`. Spanish is the same shape with CEFR 1..6 and no tones/number games/listening/practice.
- **CEFR level scheme** already proven in `Languages.Russian` (`@labels`, `level_from_string`); extract shared CEFR helper if both need identical 1..6/A1..C2 semantics.
- **Language-parameterized queries** already in `library.ex`, `vocabulary.ex`, `custom_stories.ex`, `mobile_api/content_ids.ex` (language-keyed `:persistent_term` caches), `catalog_cache.ex`, `mobile_json.ex` — mostly just need the registry + per-language data paths, not rewrites.
- **Feature-capability gating**: `Languages.features/feature?` + `@language_features` assigns (`language_hook.ex:112`, `layouts.ex:77`) with existing consumers (`layouts.ex:171`, `library_live.ex:995,1004`, `vocab_live.ex:958,978`, `settings_live.ex:456,492`, `mobile practice_controller.ex:68,235`). Extend the six LiveView `mount` guards to use these flags instead of `language_code: "ru"` so es and future languages behave correctly.
- **Route prefix helpers**: `LanguageHelpers.language_path/2` is already generic; make `language_prefix/route_language_path/route_prefix/strip_language_prefix/other_language/language_switch_label` generic off `Languages.all()` rather than adding a third literal.
- **Onboarding/settings cards**: `welcome_controller.ex:76-90` + `settings_live.ex:253-269` list-of-maps pattern is trivial to extend; existing tests assert per-code DOM ids (`#welcome-language-<code>`, `#settings-language-<code>`).
- **Mobile language resolution**: `Plugs.MobileLanguage` → `Languages.normalize` → `ContentIds.put_language` process scope; all controllers already read `ContentIds.current_language()`. Only `ContentIds`/`MediaManifest`/`CatalogCache`/`MediaController`/`Params` have literal language branches.
- **Storage/seed conventions**: per-language `data.storage_prefix` (`"ru/seed"`), `priv/data/<code>/`, `priv/repo/seed_data/<code>/`, `SeedAssets.default_root/1`, `SeedManifest.default_path/1`, `ContentIds.{hsk_path,manifest_path}`; `release.sync_all` availability gate (`russian_sync_available?`) is the model for making es opt-in if no data is packaged.
- **Speech Iron Law**: `Speech.default_voice/1` (or `Languages.Speech.default_voice")` must pin Spanish default female voice; enforce in `Languages.Spanish.speech().default_word_voice` and `practice/word_audio.ex`/`content/word_audio.ex` callers that already route through `Speech.default_voice(language)`.
- **Migration/test shape**: `priv/repo/migrations/20261228233133_add_language_support.exs` already has `language_code` columns and composite indexes; no new migration needed for es (only constants/validations/data), unless expanding level constraints elsewhere.
