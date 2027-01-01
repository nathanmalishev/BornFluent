# Spanish Content Pipeline Research (Russian Reference)

Repo: `/Users/nathan/coding/language_app/language_app__worktrees/spanish` (branch `spanish`). Read-only analysis.

## Executive summary

- Russian uses a language module (`LanguageApp.Languages.Russian`) plus dedicated importer, tokenizer, prompt pack, validator, speech config, paths. Shared pipeline dispatches via `Languages.*`, but many residual `"ru"`/`"zh"` branches remain (§1).
- `priv/data/ru/words.json`: **317 headwords** across **levels 1–3 only** (`1:143, 2:122, 3:52`), **2,135 form rows** (plain strings; importer accepts `%{surface,reading}`), sequential `frequency_rank` 1..317.
- `priv/repo/seed_data/ru/stories.json`: **19 stories**, distribution `{"1"=>4,"2"=>3,"3"=>3,"4"=>3,"5"=>3,"6"=>3}`, each 3 chapters / 4–6 sentences, tokens with dictionary keys+timings, cast genders/`ru-RU-*` voices, `word_audio`, `cover_image_url`, verification/generation metadata.
- **No Russian audio/cover files are committed**: `priv/static/uploads/ru` absent; manifest only has `ru/seed/...` keys. Restore/tests pass because restore never checks file existence and tests assert keys only; reader/flashcards treat keys as playable (§3).
- No keys needed offline: `mix setup`/`seeds.exs`, dictionary import, manifest restore, deterministic validation, fake-injected pipeline tests. Real generation (`content.generate_stories`, `content.publish`, `content.import_authored`) and word audio need DeepSeek/Azure; tests inject `DeepSeek.Fake`/`Speech.Fake`.

---

## 1. Hardcoded `ru`/Russian branches and Spanish equivalents

### 1.1 Registry / schema validation
- `lib/language_app/languages.ex:11,31,76-78`: only `zh`/`ru` modules + normalize aliases. Add `Languages.Spanish`, `"es" => Spanish`, normalize `es`/`es-es`/`spanish`.
- `lib/language_app/languages/russian.ex:21-111`: template for `Languages.Spanish` — code `"es"`, locale `"es-ES"`, levels 1..6 A1..C2, features (tones/tone_guesser/number_games/assessment false; reading_aid label, custom_stories/car_mode true), speech pools, prompt/validator/tokenizer modules, data paths `priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, `storage_prefix "es/seed"`, `slug_prefix "es"`, `level_system "cefr"`.
- Schema language allow-lists must add `"es"`: `vocabulary/dictionary_entry.ex:70` (`~w(zh ru)`), `library/story.ex:147`, `custom_stories/request.ex:122`. `DictionaryEntry` max `simplified` length 16 (line 66) may need 32 for phrases. `dictionary_forms` default `"ru"` (line 19) is harmless; set explicit `language_code: "es"`. No DB check constraints; unique indexes already include `language_code` (import/restore SQLite migration `20261228233133_add_language_support.exs`). No new migration strictly needed for data-only `es`.

### 1.2 Importer / tokenizer / prompts / validator
- `content/russian_import.ex`: `@default_path` `priv/data/ru/words.json`, `@language_code "ru"`, attribution (40-49); `import_file/2` (87), `verify` (153), `normalize_record` (305; requires non-empty `simplified`, `pinyin`, `hsk_level in 1..6`), `dedupe_forms` (420, via `RussianTokenizer.normalize_form`), `upsert_entries`/`upsert_forms` (429/497, idempotent on `(language_code,simplified,pinyin)` and `(language_code,normalized,dictionary_entry_id)`). Spanish: `SpanishImport` (or parameterized) with `priv/data/es/words.json`, attribution, Spanish validation/normalizer; new `mix content.import_spanish` modeled on `mix/tasks/content.import_russian.ex`.
- `content/tokenizer/russian.ex`: Cyrillic regex/functions (19,137,153); `load_index` hardcodes `language_code == "ru"` (96); `load_forms` hardcodes both language codes `"ru"` (258); `normalize_form` lowercase + `ё`->`е` (140-148); scanner takes Cyrillic runs + internal hyphen (168-215). Spanish `Tokenizer.Spanish`: scan Latin runs incl. accented letters/`ñ`/`ü` (treat `¿¡` as punctuation gaps), normalize lowercase + NFC **preserving accents** (`si/sí`, `el/él`, `tu/tú`, `se/sé` distinct; include both headwords where both exist), handle interior hyphen/apostrophe; `load_index` `language_code == "es"` (respect `:hsk_level`), `load_forms` for `"es"`; same token contract (`surface`, `lemma`, `pinyin`, `dictionary_pinyin`, `hsk_level`, `dictionary_entry_id`, grapheme `char_start/end`).
- `content/prompts/russian.ex`: version strings `ru-*` (17-21), `level_guidance/0` A1..C2 (27-76), `story_generation_messages/2` (83), `authored_story_messages/3` (213), `verification_messages/3` (284), `word_lookup_messages/1` (352), `grade_answer_messages/2` (391), format/role helpers (444-501). Keeps legacy JSON keys `zh_text`=target, `pinyin`=reading/stress, `en_text`=English. Spanish `Prompts.Spanish`: same 5 functions/versions `es-*`; rules for Spanish Latin+accents/punctuation `¿¡«»—`, no Han/Cyrillic; reading = Spanish orthographic reading (accents); CEFR guidance; Spanish role nouns (`madre/padre/profesor/amiga`); lookup returns Spanish reading/gloss/level; grading rubric accepts Spanish/English with appropriate cap rule. `prompts.ex`/`validator.ex` are Chinese; dispatch is via `Languages.prompt_pack/1`/`Languages.validator/1` in `pipeline.ex` and `deepseek/client.ex:39,80,106,138,292-294`.
- `content/validator/russian.ex`: `validate/4` (35), structural rules same as Chinese (3 chapters, 4-6 sentences/chapter, >=2 tokens/sentence, >=24 tokens/story, max 3 characters, title<=200). Hardcodes: Cyrillic-only `@allowed_text_regex` (27), `@latin_regex` used to reject Latin in target text (28,252-259) — unusable for Spanish; reading checks (285-306) and `missing_stress_marks?` Cyrillic vowels+U+0301 (644-655); "Russian" messages; `level_label("ru", level)` (415); character names only non-empty/gender (no role dictionary check). Loose defaults: max out-of-level 100, delta 6, unknown 100, missing-level 50 (22-25; tolerance drop 423-482). Spanish `Validator.Spanish`: Spanish text regex (Latin+accents+digits+Spanish punctuation), reject Han/Cyrillic/emoji; reading accepts Spanish Latin (no combining stress-mark requirement); English rejects Han/Cyrillic and requires Latin; tokenize via `Tokenizer.Spanish`; same result contract/stats/token shape; `level_label("es", level)`; keep tolerances configurable (pass stricter opts for fixture validation if desired).

### 1.3 Speech / cast / cover / audio / listening / lookup
- `content/speech.ex`: constants zh/ru/English and Russian pools (36-65); `pinned_voice` env only zh (94-99); `default_voice/1` ru clause + zh fallback (112-114); `valid_voice?/2` checks `["zh","ru"]`/ru (150-166); `voice_label` map (187+); `voices/1` ru clause + zh/fallback (243-267); `voice_gender` ru lists (292-305); `normalize_language` only ru (372-373). Add es branches for all (see §6), including es in `valid_voice?/1` list and `normalize_language` (`es`,`es-ES`,`es-es`,`spanish`).
- `content/speech/azure.ex` uses `Speech.voice(opts)`; `scripts/azure_tts_timing.py:56-60` derives locale from voice prefix, so `es-ES-*` works unchanged. `content/speech/fake.ex` default word boundaries are Han-only (~103-130); Spanish pipeline timing tests need scripted `Speech.Fake.set(speech: ...)` or extend fake for Latin.
- `content/cast.ex`: role gender lists Chinese only (`@male_roles`/`@female_roles` 45-60; `gender_for_role/1` 181-191); `assign_voices/2` uses `Speech.voices(language)` (203-261); compatibility via `Speech.voice_gender` (384-392). Add Spanish role nouns (or rely on explicit `{name,gender}`), Spanish voice map.
- `content/cover.ex`: `language == "ru"` defaults `"История"`/`"A Graded Story"` (91-95), max title chars 18 (105), title font 44 (339). Add `"es"` defaults (`"Historia"`, `"A Graded Story"`), max ~18, font ~44, Latin font stack.
- `content/word_audio.ex`: key uses prefix (52); `ensure_entry_audio` -> `build_speech_opts` forces `Speech.default_voice(language)` and deletes `:main_voice` (375-383) — must pin es default female. **`link_seed_audio!/1` (234-275) and `find_entry/2` (291-301) do NOT filter `language_code`** (update all entries matching simplified+pinyin); add language filter/scoping for es coexistence. `Pipeline.attach_audio` passes `language`, prefix from `Languages.data(language).storage_prefix`.
- `content/listening_grader.ex:101`: `if language == "ru"` -> Russian script cap (Cyrillic answer can score 100; non-Cyrillic capped 90, lines 119-124); else Chinese homophone/pinyin leniency (103-110,130+). For es add branch skipping Chinese leniency and using `Prompts.Spanish`; don't reuse Latin-vs-non-Latin cap because English is Latin too (decide rubric/target comparison).
- `content/word_lookup.ex`: only CC-CEDICT skipped for non-zh (`chinese_entry?` 255); grouping by language and prompt dispatch work once `Prompts.Spanish` exists. `word_breakdown.ex`: non-zh returns no char breakdown (143,348,383,453) — works for es. `english_audio.ex`: language-agnostic. `number_audio.ex`: Chinese-only voice; keep number games disabled for es.
- `practice/word_audio.ex:56-57`: `build_ssml` locale `if starts_with?(voice,"ru-") "ru-RU" else "zh-CN"` — **must generalize for es-ES** (derive from voice prefix/locale map). Word voice already uses `Speech.default_voice(language)` (52).

### 1.4 Seed/generator/pipeline/release/tasks
- `content/seed_manifest.ex`: `default_path/1` only ru (44-49) -> add `"es"` path; `restore!` (204), `restore_missing!` (277), `restore_story` (348), `restore_word_audio!` (510) are language-scoped via `story_attrs` (568), `find_existing_story` (628: filters language_code+source+cover/level/title), `entry_maps_for` (per-record language), `dictionary_entry_map/1` (553). `resolve_entry_id` error says import HSK (693) -> generalize. Word audio restored by `{simplified,pinyin}` from manifest into dictionary entries (510-548).
- `content/seed_assets.ex:94-95`: `default_root/1` ru-only -> add es root `priv/static/uploads/es/seed`. `.gitignore` ignores all under `priv/static/uploads/*` except `seed/`; `.dockerignore` allows only `seed/` and `ru/seed/`; add es allow-list if committing es assets.
- `content/pipeline.ex`: `generate_story` (133), `generate_text` (191), `generate_draft` (285), `persist_draft` (359), `attach_audio` (789), `build_record` (1494) already language-aware via `Languages.*`/`Languages.data`. Hardcodes: chapter title fallback ru (409,1533) -> add `"Capítulo n"`; `apply_custom_title/3` only ru Cyrillic vs Han (1654-1684, line 1665) — for es (Latin like English) define explicit target-title behavior; `default_slug/3` prefix `if language=="ru","ru","hsk"` (1917) -> add es/use `Languages.data`.
- `content/seed_generator.ex`: `ensure_dictionary!` ru vs HskImport (394-410) -> add es dispatch; `slug_prefix("ru")` (418) -> add es/data. `next_index`/`next_slot_slugs` already take language; coverage mode zh-only (497-501).
- Workers: `generate_story_worker.ex` ru custom prefix (163), Russian failure title (406), slug prefix (458); `generate_audio_worker.ex` `default_key_prefix` ru clauses (218-221); `verify_story_worker.ex` `default_key_prefix` case ru (245-251) -> generalize es (`es/custom`, `es/seed`/Languages.data). Other workers language-agnostic via entry/story.
- Mix tasks: `content.generate_stories.ex` `--language` validation says "expected zh or ru" (86), default levels ru `1-6` else `1-9` (90), manifest via `SeedManifest.default_path(language)`, coverage zh-only; `parse_levels/2` uses `Languages` so es A1-C2 works once registered. `content.publish.ex` same validation/default levels/manifest. `content.generate_word_audio.ex` `--language` supported, uses `Languages.data(language).storage_prefix` and language-filtered candidates, passes language to `WordAudio`; `update_manifest!` queries all dictionary audio by `{simplified,pinyin}` without language filter (around 195-215) — filter by manifest language. `content.import_authored.ex` has **no `--language`** and hardcodes HSK/manifest/levels; `AuthoredImporter` hardcodes HSK/T `Tokenizer.load_index()`. `content.coverage.ex` has **no `--language`** and hardcodes `HskImport.default_path()` + Chinese-specific `Coverage`. Extend or defer both for Spanish.
- `release.ex`: `write_manifest_index_safely` `["zh","ru"]` (71); `sync_seed_assets/1` zh + hardcoded ru block only if `SeedAssets.default_root("ru")` exists (96-125); `sync/1` default paths `if language=="ru"` (263-271), cedict only zh (279), `restore_missing!` per language, `maybe_link_seed_audio!` (401-414); `sync_all/1` filter `["zh","ru"]`+`russian_sync_available?` (316-323,360-383); `link_opts/1` prefix ru->`ru/seed` else `seed` (416-421); `maybe_import_dictionary!/3` ru->RussianImport else HskImport (434-453). Add es to lists, path map, prefix `es/seed`, importer dispatch, availability.
- `priv/repo/seeds.exs`: Chinese unconditional (1-95); Russian optional if files exist (97-136), imports words, `SeedManifest.restore!`, `WordAudio.link_seed_audio!(root: SeedAssets.default_root("ru"), prefix: "ru/seed")`. Add analogous es block gated on es files.
- `mix.exs:98-109`: `setup`=`deps.get`+`ecto.setup`+assets; `ecto.setup`=`ecto.create`+`ecto.migrate`+`run priv/repo/seeds.exs`; `precommit`=compile warnings-as-errors, deps.unlock unused, format, test.

### 1.5 Web/mobile residual branches
- `mobile_api/content_ids.ex`: cache languages (50), `hsk_path`/`manifest_path` ru special-case (73-82), prefix `ru/seed` (226). `catalog_cache.ex:24`: `@languages ["zh","ru"]`. `media_manifest.ex:17,47-50,66,90`: languages list, ru root, normalize es->zh fallback, prefix ru. `mobile/media_controller.ex:101,330`: public/cache allow only `seed/`+`ru/seed/` -> add/generalize `es/seed/`.
- `language_helpers.ex`: prefix `"ru"->"/ru"` (18), route guard `["/zh","/ru"]` (69), `other_language` zh<->ru toggle (108-113), strip/route_prefix/label (145) -> es. `router.ex:35,197`: ru pipeline + route loop `[{"zh",...},{"ru",...}]` -> add es literal `/es` pipeline/session. `welcome_controller.ex:80-92`, `settings_live.ex:252-271`: language cards -> add es. `library_live.ex:154,697`: default `/` redirect only ru, greeting only ru else Chinese -> es. `vocab_live.ex:1266-1274`: import copy ru. `custom_stories/word_pool.ex:131,136-144`: tokenizer ru dispatch + regex only ru/Han; `mobile_api/word_list_validation.ex:131`; `vocabulary.ex:1393` import regex -> add es Latin/tokenizer.
- Feature-gated LiveViews (`tone_guess_live`, `listening_game_live`, `practice_live`, `practice_setup_live`, `numbers_listen_live`, `number_spot_live`) only reject `language_code == "ru"`; switch to capability flags so es also hides unsupported features. `custom_story_live.ex` multiple ru-only copy/separators/default level (444,551,797,825,832,995,1070) -> es. `reader_components.ex:2616-2628`: reading aid label hardcodes ru "Stress marks" else "Pinyin" -> feature/metadata label (e.g. Spanish "Accents" or hide).

---

## 2. Russian data schema examples

Word (`priv/data/ru/words.json`, 317 objects; 2nd ex. `этот`: forms `["этот","эта","это","этого","этой","эти","этих","этим","эту","этими"]`):
```json
{"simplified":"я","traditional":null,"pinyin":"я́","definitions":["I"],
 "hsk_level":1,"pos":"pronoun","frequency_rank":1,
 "forms":["я","меня","мне","мной","мною"]}
```
Importer also accepts form objects `{"surface":"СДЕЛАЛ","reading":"сде́лал"}` (`russian_import_test.exs:34-40`). All bundled forms are strings; 0 duplicates; levels only 1..3; ranks 1..317.

Manifest top-level (`priv/repo/seed_data/ru/stories.json`):
```json
{"schema_version":1,"language":"ru","generator":"curated starter fixture",
 "generated_at":"2026-12-29T08:26:52Z",
 "attribution":"Curated Russian starter fixture; ...",
 "story_count":19,
 "stories_by_level":{"1":4,"2":3,"3":3,"4":3,"5":3,"6":3},"stories":[...]}
```
Story (`ru1-4`) condensed:
```json
{"slug":"ru1-4","language":"ru","hsk_level":1,"source":"seed","status":"published",
 "title_zh":"Мой день","title_en":"My Day","description":"...",
 "cover_image_url":"ru/seed/covers/ru1-4.svg",
 "verification_status":"passed","verified_at":"...","published_at":"...",
 "cast":{"characters":["мама","папа"],
   "genders":{"narrator":"female","мама":"female","папа":"male"},
   "voices":{"narrator":"ru-RU-SvetlanaNeural","мама":"ru-RU-DariyaNeural","папа":"ru-RU-DmitryNeural"}},
 "chapters":[{"position":0,"title_zh":"Утро","title_en":"Morning",
   "audio_url":"ru/seed/audio/ru1-4/chapter-1.mp3","audio_duration_ms":12072,
   "sentences":[{"position":0,"speaker":"narrator",
     "zh_text":"Это мой дом.","pinyin":"Э́то мой дом.","en_text":"This is my house.",
     "audio_url":"ru/seed/audio/ru1-4/chapter-1/sentence-1.mp3",
     "english_audio_url":"ru/seed/audio/ru1-4/chapter-1/sentence-1-en.mp3",
     "audio_start_ms":0,"audio_end_ms":1920,
     "tokens":[{"position":0,"surface":"Это","lemma":"этот","pinyin":"э́тот",
       "hsk_level":1,"char_start":0,"char_end":3,"start_ms":50,"end_ms":400,
       "dictionary_simplified":"этот","dictionary_pinyin":"э́тот"}]}]}],
 "word_audio":[{"simplified":"в","pinyin":"в","audio_url":"ru/seed/audio/words/cc798981aa6c49de11d53921.mp3"}],
 "verification":{"passed":true,"score":100,"prompt_version":"ru-story-verify-v1","model":"deepseek-v4-pro","summary":"..."},
 "generation":{"attempts":1,"prompt_version":"ru-story-gen-v1","model":"deepseek-flash","stats":{"chapters":3,"sentences":15,"total_tokens":58,"distinct_tokens":41,"max_hsk_level":2}}}
```
Notes: target text in legacy `zh_text`, reading/stress in `pinyin`, English in `en_text`; token lookup keys `dictionary_simplified`/`dictionary_pinyin` resolved on restore against `(simplified,pinyin)`; grapheme offsets + timings. Levels 4–6 include unknown tokens (`dictionary_simplified:null`) tolerated by validator; A1 stories ~100% known.

---

## 3. Audio requirement and fallback behavior

**Real audio is NOT required to restore seed stories or pass current tests.**
- Zero files under `priv/static/uploads/ru` (only `priv/static/uploads/seed/**` exists: 16,155 audio + 156 cover Chinese files). Manifest still has `audio_url`/`english_audio_url`/`audio_duration_ms`/token timings/`word_audio` keys.
- `SeedManifest.restore_story/2` (348-495) writes audio fields without file checks; `restore_word_audio!` updates dictionary `audio_url` without existence check. Only failures: missing dictionary key or changeset. Tests only assert keys non-empty (`russian_content_test.exs:96-124`) and restore counts/scoping/token links (`126-159`); no `audio_complete?` for manifest.
- `Pipeline.audio_complete?/1` (`pipeline.ex:702-730`) requires all chapter/sentence audio + token timings, used by `maybe_publish/1` (`742+`) for custom/generated drafts; seed restore bypasses it.
- Reader: `has_audio? = not is_nil(resolve_audio_url(chapter.audio_url))` (`reader_live.ex:1246-1306`); `resolve_audio_url` calls `Storage.signed_get_url` (1413-1428); `Storage.Local` signs any valid key without existence check. `Storage.exists?/2` (`storage.ex:136`) returns `true` if adapter lacks `exists?/2`; `Storage.Local` has only `file_exists?/1`, so `Library.get_word_audio` (`library.ex:516-534`, `word_audio_available?` 562) treats missing Local files as available. Result: key-only manifests enable play controls, browser playback fails, `audio-missing` UI (reader_components:1570) never shows. Flashcards play key / fall back to sentence clip (`get_word_audio`/`get_sentence_audio` 536-627) and silently fail if missing; no SpeechSynthesis fallback in reader/flashcards (only car mode/tone/listening).
- Release sync: `sync_seed_assets` skips ru because root dir missing (`release.ex:103`); `MediaManifest.manifest("ru")` returns empty keys for missing root. Mobile media endpoint allows seed keys only.
- Spanish choice: (a) mirror Russian key-only manifest (restore/tests pass, UI falsely claims audio), (b) truthful offline fixture: `audio_url:nil`, `word_audio:[]` when no media (reader shows unavailable; adjust tests), optionally commit deterministic SVG covers (`Cover.svg/1`), (c) generate real Azure audio later (needs keys) and commit under `priv/static/uploads/es/seed/` (update `.gitignore`/`.dockerignore`); word clips must use pinned default female voice. Consider fixing Local `exists?`/reader check if using option b/a mix.

---

## 4. Recommended Spanish dictionary/fixture + seed stories (offline, own content)

### Dictionary `priv/data/es/words.json`
- **Entries**: mirror/expand Russian: minimum ~317 headwords A1–B1 (A1 143, A2 122, B1 52); recommended **~350–400** (e.g. A1 145, A2 125, B1 65 + 15–25 B2 core) so A1–B1 stories are mostly fully known. Keep levels 1..3 to reuse Russian test bounds (`150..400`, levels 1..3) or include level 4 and adjust tests.
- **Fields** (no schema churn): `simplified` Spanish lemma lowercase with accents (`hablar`,`niño`,`más`); `traditional:null`; `pinyin` Spanish reading/stress aid (simplest accented orthographic form; decide whether to show reading aid for Spanish or set feature label/hide); `definitions` 1–3 English glosses; `hsk_level` 1..6 A1..C2; `pos` noun/verb/adjective/adverb/pronoun/preposition/conjunction/determiner/interjection/phrase; `frequency_rank` unique sequential 1..N; `forms`.
- **Forms strategy** (offline, no runtime Python; add pure-stdlib deterministic `scripts/es_morphology.py` patterned on `scripts/ru_morphology.py`, commit generated JSON):
  - Use form objects `{"surface","reading"}` with `reading=surface` (or accented surface) so token/reader `pinyin` reflects inflected surface instead of headword fallback (Russian bare-string forms inherit headword reading; avoid for Spanish).
  - Nouns/determiners/pronouns: sg/pl + gendered variants (`niño/niña/niños/niñas`, `el/la/los/las`, `un/una/unos/unas`, `este/esta/estos/estas`, `mi/mis`, `tu/tus`, `su/sus`, `él/ella/ellos/ellas`, `nosotros/nosotras`, `vosotros/vosotras`, `lo/la/los/las`, `le/les`); include distinct accent pairs (`si/sí`, `el/él`, `tu/tú`, `mas/más`, `se/sé`, `de/dé`) because normalize preserves accents.
  - Adjectives: masc/fem × sg/pl (`bueno/buena/buenos/buenas`), invariant (`feliz/felices`, `grande/grandes`), apocopes if used (`buen/gran/un`).
  - Verbs: infinitive+gerund+participle+present indicative 6 + preterite 6 + imperfect 6 (optionally subjunctive/imperative if needed); rule-based `-ar/-er/-ir` + explicit irregular tables (`ser,estar,ir,tener,hacer,poder,querer,venir,decir,ver,dar,saber,poner,salir,traer,jugar,dormir,pedir,preferir,empezar,pensar,volver,conocer...`), orthographic/accent shifts (`hablo/hablé`, `empecé`, `juego/jugamos`). ~25–40 forms/verb (80 verbs ≈ 2–3k rows).
  - Include contractions `al`/`del` as entries/forms; avoid attached clitics in authored stories unless forms included. `Tokenizer.Spanish.normalize_form`: trim/lowercase/NFC, preserve accents, handle hyphen/apostrophe.
- **Attribution** `priv/data/es/ATTRIBUTION.md`: original curated own-content fixture (no third-party requirement), note future production source/licensing placeholders; `SpanishImport.attribution_*` mirrors Russian.

### Seed stories `priv/repo/seed_data/es/stories.json`
- **Match Russian**: 19 stories, distribution **4/3/3/3/3/3** across levels 1..6 (A1 x4, A2 x3, B1 x3, B2 x3, C1 x3, C2 x3), slugs `es1-1..es1-4`, `es2-1..es2-3`, etc.; all `source:"seed"`, `status:"published"`, `verification_status:"passed"`, top-level `language:"es"`, `schema_version:1`, `generator:"curated starter fixture"`.
- Each: 3 chapters, 4–6 sentences/chapter, Spanish target text in `zh_text`, Spanish reading/accents in `pinyin`, English in `en_text`; speaker narrator or 0–3 Spanish role nouns with `{name,gender}` + `cast.genders` + es-ES voices; each listed character speaks; >=24 tokens, >=2 tokens/sentence; A1–B1 authored using only imported headwords/forms (100% resolved), higher levels controlled supplementary vocabulary or add dictionary entries.
- Author offline manually (original content, no keys). Generate tokens/offsets/lemmas with `Tokenizer.Spanish` + import, matching `Pipeline.build_record` token shape and `(simplified,pinyin)` keys. Covers via deterministic `Cover.svg/1` committed as SVG or nil. Include `word_audio`/timings only when actual audio files exist; otherwise nil/empty per §3. Pipeline/audio support for es comes from language module + es speech voices + Cast/Cover/WordAudio/task wiring.

---

## 5. Offline validation / restore verification

- Existing offline tests to mirror: `test/language_app/content/russian_import_test.exs` (import/merge/verify/task), `russian_content_test.exs` (import, tokenizer, validator, `generate_draft` with `FakeRussianDeepSeek`, full `generate_story` with `Speech.Fake`+temp Local storage, restore, speech config, grader, custom title, tolerances), `seed_manifest_test.exs` (restore/restore_missing idempotency, language scoping, token linking, word_audio, cover fallback), `release_test.exs:82-112` (Russian sync temp root/prefix), `languages_test.exs`, `speech_test.exs`, `word_audio_test.exs`, `tokenizer_language_test.exs`, `word_lookup_test.exs`.
- Run offline: `mix test test/language_app/content/russian_import_test.exs test/language_app/content/russian_content_test.exs test/language_app/content/seed_manifest_test.exs test/language_app/release_test.exs`, then analogous `test/.../spanish_*_test.exs`; `mix precommit` required (AGENTS.md).
- Spanish offline flow: (1) import via `mix content.import_spanish`/`SpanishImport.import_file!`, assert `verify/1` keys/level counts; (2) build validator JSON from manifest stories and run `Validator.Spanish.validate(story, level, SpanishTokenizer.load_index(), language: "es")` (pass `max_unknown_words: 0` for strict fixture coverage if desired); (3) `SeedManifest.restore!` + `restore_missing!` (skipped == 19), assert `Library.list_published_stories(nil, language:"es")`, `list_hsk_levels(language:"es")`, token dictionary entries `language_code=="es"`, word_audio applied, zh/ru unaffected; (4) `Pipeline.generate_draft` with fake DeepSeek, full `generate_story` with `Speech.Fake` + temp `Storage.Local` root override (restore in `on_exit`) — note fake word boundaries are Han-only, so script `Speech.Fake.set(speech: ...)` or extend fake to test timings/`audio_complete?`; (5) `Release.sync(language:"es", manifest_path/dictionary_path/seed_audio_root: ...)` and `sync_all` inclusion tests; (6) `mix setup`/`ecto.reset` runs seeds.exs (zh + es blocks when files present) on clean/temp DB.

---

## 6. TTS / voice config for es-ES

- Iron Law: one pinned default female voice per language for every standalone word/tone clip, independent of story/character voices, `speech_opts[:voice]`, env. Recommended `Speech` constants:
  - `@default_spanish_voice "es-ES-ElviraNeural"` (primary; verify account availability; fallback `es-ES-AbrilNeural`).
  - `@spanish_female_voices ["es-ES-ElviraNeural","es-ES-AbrilNeural"]` (optional other verified adult female; adult-only).
  - `@spanish_male_voices ["es-ES-AlvaroNeural","es-ES-ArnauNeural"]`.
  - `@spanish_default_voices @spanish_female_voices ++ @spanish_male_voices`.
- `Languages.Spanish.speech/0`: `%{locale: "es-ES", default_word_voice: "es-ES-ElviraNeural", female_voices: [...], male_voices: [...], voices: [...], english_voice: Speech.default_english_voice()}` (English remains `en-US-AriaNeural`).
- `Speech` changes: `default_voice("es")`; `voices("es")`; `voices("es", gender)`/`voices_for_gender(:female,"es")` via `voice_gender/1` (add Spanish lists to `voice_gender`); `normalize_language` map `es/es-ES/es-es/spanish -> es`; `valid_voice?/1,2` + `resolve_voice` include es default/pools so fallback is Spanish not zh; `voice_label/1` + `voice_options("es")` labels (`Elvira · warm female`, `Abril · clear female`, `Alvaro · male`, `Arnau · male`); keep `pinned_voice` env behavior for zh; verify `WordAudio.build_speech_opts` forces `Speech.default_voice("es")` and drops `:main_voice`.
- Story narration uses `cast.voices` assigned from `Speech.voices("es")`/`main_voice`/`voice` (`Cast.assign_voices`), add Spanish role-gender mapping or explicit genders. `Practice.WordAudio.build_ssml/2` must derive `xml:lang` from voice (`es-ES-*` -> `es-ES`), not only ru/zh. `scripts/azure_tts_timing.py` already derives locale from voice prefix; `Speech.Azure` picks `Speech.voice(opts)`. Word clips stored under `es/seed/audio/words/...` via `WordAudio.key(simplified,pinyin,"es/seed")`, manifest `word_audio`, and Release link `root: SeedAssets.default_root("es"), prefix: "es/seed"` using pinned female voice; never `Cast`/story voice.
