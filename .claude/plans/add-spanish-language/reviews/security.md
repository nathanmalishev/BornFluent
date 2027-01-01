# Security Review: Spanish (es) language support

Scope: uncommitted working-tree diff + new untracked files (`languages/spanish.ex`, `content/prompts/spanish.ex`, `content/spanish_import.ex`, `content/tokenizer/spanish.ex`, `content/validator/spanish.ex`, `scripts/es_*.py`, `priv/{data,repo/seed_data,static/uploads}/es`).
Checked SQL injection, XSS/`raw`, `String.to_atom`, path traversal, CSRF/headers, secrets: **clean** (no interpolated `fragment`, no `raw/1`, no `binary_to_term`, no secrets/keys in the diff; test-only `api_key: "test-key"`).

## Findings (severity ranked)

### 1. MEDIUM — Draft generated-story media is publicly readable under the `es/seed/` allowlist
- **Where**: `lib/language_app_web/controllers/mobile/media_controller.ex:102` (`ensure_public_key("es/seed/" <> _key), do: :ok`), `lib/language_app/content/workers/generate_audio_worker.ex:225-228`, `lib/language_app/content/pipeline.ex:1915-1917`
- **Issue**: `default_key_prefix(_story, language)` returns the language's `storage_prefix` (`es/seed`) for every non-custom story, including `source: "generated"` drafts. `ensure_public_key/1` short-circuits for any `es/seed/…` key and never runs `published_media_key?/1`, so unpublished/failed AI drafts (cover + audio) are served unauthenticated at `es/seed/audio/<slug>/chapter-N/sentence-M.mp3`, and slugs are guessable (`es<level>-<unique_integer>`). Same shape pre-existed for `seed/` and `ru/seed/`; es widens it.
- **Fix**: use a non-public prefix for generated stories (e.g. `es/generated`) so `ensure_public_key/1` falls through to the published-story DB check, or gate `es/seed/` allowlisting to keys present in `SeedManifest`/seed asset scan.

### 2. MEDIUM-LOW — `custom_stories` word list has no size bound (boundary validation gap)
- **Where**: `lib/language_app/custom_stories/request.ex:211-219` (`validate_word_list/1`), `lib/language_app/custom_stories/word_pool.ex:72-80`, upstream `lib/language_app/content/prompts/spanish.ex:195-203`
- **Issue**: The changeset only checks `word_list` is a non-empty list; there is no max word count or max word length, and `parse_word_list/2` splits any-length Latin input with no cap. The list is passed verbatim as `target_words` and interpolated into the Spanish generation prompt (`format_words`). Credits cap total spend but not per-request prompt size (token cost/latency, prompt bloat for authenticated abusers).
- **Fix**: `validate_length(:word_list, max: 200)` and reject items longer than ~40 graphemes; also cap raw `word_list_text` length in `WordListValidation.validate/2` / `custom_story_controller.ex:219-232`.

### 3. LOW — `Languages.parse_level/2` raises instead of returning `nil` on unknown language
- **Where**: `lib/language_app/languages.ex:122-130` (`get!(language)`), callers `lib/language_app_web/controllers/mobile/params.ex:40-44`, `lib/language_app/custom_stories.ex:830`, `lib/language_app/library/listening_rounds.ex:369`
- **Issue**: `@spec parse_level(...) :: integer() | nil` never documents a raise, but an unsupported/atypical language term (e.g. `nil`, `"fr"`, a list from a future caller) raises `ArgumentError` → 500. Today all callers pre-normalize (`ContentIds.current_language/0`, socket assigns), so not reachable — fragile for the new `language` argument.
- **Fix**: `def parse_level(language, level) do lang = get(language); ...` with `nil -> nil` fallback (or `code_or_default/1`).
- Same pattern: `lib/language_app/content/listening_grader.ex:86` passes `:language` straight to `Languages.prompt_pack/1` (`get!`) without `Languages.normalize/1`; any non-supported value crashes instead of returning `{:error, _}`.

### 4. LOW — Media manifest/catalog routes bypass the `MobileLanguage` 422 guarantee
- **Where**: `lib/language_app_web/controllers/mobile/catalog_controller.ex:43-45` (`ContentIds.put_language(params["language"] || "zh")`) vs `lib/language_app_web/plugs/mobile_language.ex:30-40`
- **Issue**: The plug validates `language` and returns 422 for unknown values; the controller then re-derives the language from merged params via `code_or_default/1`, so a request carrying a bad `language` can silently be served as `zh` on any route whose pipeline skips the plug, and the double-write hides validation regressions.
- **Fix**: use `ContentIds.current_language()` in these actions (drop `put_language/1`).

### 5. LOW — `listening_misses` language filter accepts arbitrary raw strings
- **Where**: `lib/language_app/library/listening_misses.ex:196-204` (`normalize_language: Languages.normalize(language) || language`)
- **Issue**: Unknown language falls through as the raw client string rather than `:all`/`"zh"`; queries stay parameterized (`^`), so no injection, but the filter is unvalidated input written into a query predicate.
- **Fix**: `case Languages.normalize(language) do nil -> @default ... end`.

### 6. LOW — New code still uses `String.to_atom/1`
- **Where**: `lib/language_app/content/spanish_import.ex:527-531` (`Map.get(map, String.to_atom(key))`)
- **Issue**: Iron Law #3. All current callers pass literal keys from this module, so no atom-exhaustion path today, but the helper is in a public-ish module and the pattern will be copied.
- **Fix**: `Map.get(map, key)` on string keys only, or `String.to_existing_atom/1`.

### 7. LOW — Dev scripts: unvalidated slug path join and world-writable `/tmp` input
- **Where**: `scripts/es_generate_audio.py:60-62,215-235` (`local_path` → `UPLOAD_ROOT / rel` with `slug` from the manifest), `scripts/es_build_content.py:32,3091-3092` (`Path("/tmp/es_50k.txt")`)
- **Issue**: `local_path` does no `Path.resolve()` containment check, so a manifest slug containing `../` would write outside `priv/static/uploads/es/seed`. `es_50k.txt` in shared `/tmp` can be planted by any local user and influences generated `frequency_rank` values committed to `priv/data/es/words.json`. Both are dev-only (no runtime exposure).
- **Fix**: enforce `^[a-z0-9-]+$` slugs in `es_build_content.py` validation and `assert str(path.resolve()).startswith(str(UPLOAD_ROOT.resolve()))` in `local_path`; take the frequency list via CLI arg/env or under the repo.

### 8. LOW — Mandarin tone coloring still reachable for `es` (`tones: false`)
- **Where**: `lib/language_app_web/live/reader_live.ex:45,703-707` (`coerce_setting("tone_colors", …)`), `lib/language_app_web/components/reader_components.ex:1377/1610` (`tone: ReaderHelpers.tone_of(pinyin)`), `languages/spanish.ex:69-71`
- **Issue**: `SettingsLive` hides the tone-colors switch for es (`:if={@language_features[:tones]}`), but the reader still accepts the `tone_colors` event and renders `data-tone-colors` for any language, so es users can persist a Mandarin-only setting and get tone classes on Spanish reading text.
- **Fix**: reject/ignore `tone_colors` in `coerce_setting/2` when `Languages.feature?(language_code, :tones)` is false.

## Verified-clean (es-specific)
- **Media key authz**: `es/seed` prefix matches `Languages.Spanish.data()[:storage_prefix]`; `..`/encoded traversal/NUL rejected in `validate_key/2` + `Storage.validate_key!/1`, `Local.path_for/1` joins only validated keys. Non-seed `es/custom/...` keys still go through `published_media_key?/1`.
- **Prompt injection**: `Prompts.Spanish.grade_answer_messages/2` mirrors the Russian hardening (`learner_answer` declared untrusted DATA, JSON-encoded payload, `score` validated server-side 0..100, `apply_spanish_translation_score_cap/4` enforces the non-Spanish ≤90 cap); story prompts mark `story_prompt`/`custom_title` as data and instruct to ignore embedded instructions.
- **Feature gating**: `practice_live.ex:35`, `practice_setup_live.ex:22`, `tone_guess_live.ex:42`, `numbers_listen_live.ex:25`, `number_spot_live.ex:26`, `listening_game_live.ex:57` all halt on `language_features` (`assessment`/`tone_guesser`/`number_games`/`listening_game` false); `practice_controller.ex:68` and `mobile/practice_controller.ex:68,235` check `feature?(:assessment)`; links hidden in `layouts.ex:171`, `library_live.ex:1007`, `vocab_live.ex:958`.
- **Cross-language isolation**: `generate_story_worker.ex:68,162-166`, `word_audio.ex:232-278` (`language_code` filter enabled), `content_ids.ex:63-79` (`Languages.data/1` paths), `tokenizer/spanish.ex` (`language_code == "es"`), `mobile/listening_controller.ex:146` (`story_language == current_language`).
- **Level parsing**: CEFR 1..6 enforced in `Request.validate_level_range/1` and `Params.parse_hsk_level/2` (`es` levels reject 7..9).

## Recommended manual checks
- `mix sobelow --exit medium`
- `mix deps.audit`
- `mix hex.audit`
- `mix test test/language_app/content/spanish_*_test.exs test/language_app_web/controllers/mobile/language_test.exs`
