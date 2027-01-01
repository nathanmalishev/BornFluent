# Test Review: French (`fr`) language support (branch `french`, uncommitted)

## Summary
Verdict: **PASS WITH WARNINGS**

French parity test coverage is broad and mostly high quality: dedicated module tests for
`Tokenizer.French`, `Validator.French`, `Prompts.French`, `FrenchImport`, `Numbers.French`;
seed/fixture/audio completeness; `/fr` route isolation and URL restoration; onboarding/settings;
reader/reading-aid gating (no pinyin for `fr`); listening/number games; mobile `?language=fr`;
release/legacy-order/mix-task coverage. Legacy fixtures that used `"fr"` as an unsupported code were
updated correctly (`languages_test`, `settings_test`, `content_tasks_test`), and there are no
remaining `refute supported?("fr")`-style leftovers.

No BLOCKERs. One order-dependent test (MAJOR), one untested cross-language audio-update guard
(MAJOR), one untested reading-aid gate (MAJOR), duplicated test suites (MINOR), and several
uncovered French branches in shared code plus nits.

Async safety: all DB/global-state tests are `async: false` (appropriate for the SQLite sandbox);
only pure modules (`languages_test`, `french_prompts_numbers_test`, `french_content_test`/etc. are
`async: false` DataCase) are async. No `Process.sleep`. Fakes implement behaviours
(`FakeFrenchDeepSeek` has `@behaviour LanguageApp.Content.DeepSeek`).

## Iron Law Violations
None (no async/global-state races, no sleeps, no mocked DB/internal modules).

## Issues Found

### Critical
- None.

### Major

- [ ] **Order-dependent `function_exported?/3` check** — `test/language_app/content/french_prompts_numbers_test.exs:37`
  - Evidence: the test `"exports the same prompt pack surface as Prompts.Spanish"` asserts
    `function_exported?(FrenchPrompts, fun, arity)` for a list of functions. `function_exported?/3`
    returns `false` without loading the module; verified in a fresh VM:
    `:code.is_loaded(LanguageApp.Content.Prompts.French) == false` and
    `function_exported?(LanguageApp.Content.Prompts.French, :story_prompt_version, 0) == false`.
    The test only passes because the preceding test in the module calls
    `FrenchPrompts.story_prompt_version/0` first. Under a shuffled/random seed (`mix test --seed N`)
    this test can run first and fail; it is also the only `async: true` French test file.
  - Fix: add `Code.ensure_loaded!(FrenchPrompts)` (or `Code.ensure_compiled!(FrenchPrompts)`) before
    the `for` loop, or assert against `FrenchPrompts.__info__(:functions)` (which forces loading).

- [ ] **No test for the cross-language `WordAudio` scoping fix** — `lib/language_app/content/word_audio.ex:199-231, 309-331, 339, 356-360`
  - Evidence: `put_audio_url/4`, `find_entry/3`, `ensure_word/2`, and `ensure_existing_key/4` were
    changed to accept/apply a `:language` scope, with the explicit invariant "identical surface
    forms in two languages cannot update each other". `test/language_app/content/word_audio_test.exs`
    (describe `"language scoping for seed word audio"`, line 146) only covers
    `link_seed_audio!/1`. `grep` shows `put_audio_url` / `find_entry` are never called directly by
    any test, and no test asserts the isolation invariant. French shares surface forms with
    Spanish/English (`train`, `important`, `chat`, `nation`, …), so this is the exact regression
    the change guards against.
  - Fix: add a test in `word_audio_test.exs` that inserts two entries with the same
    `(simplified, pinyin)` for `"zh"` and `"fr"`, then asserts:
    `WordAudio.find_entry("chat", "chat", "fr")` returns the fr entry;
    `WordAudio.put_audio_url("chat", "chat", "fr/seed/audio/words/x.mp3", "fr") == :ok` updates only
    the fr row and leaves zh `audio_url` untouched;
    `WordAudio.put_audio_url("chat", "chat", "…")` (legacy 3-arity, nil language) keeps existing
    unscoped behavior; and `ensure_entries_for_record(record, language: "fr", …)` scopes updates.

- [ ] **Reading-aid gates in Car Mode and reader word cards are untested** — `lib/language_app_web/live/car_mode_live.ex:2349-2353`, `lib/language_app_web/components/reader_components.ex:437` (`word_card` pinyin `:if={@reading_aid}`)
  - Evidence: `grep -rn "car-current-pinyin" test` returns nothing, and the new French car-mode
    test (`test/language_app_web/live/car_mode_live_test.exs:89-119`) only mounts the setup/library
    step, never asserting `#car-current-pinyin` is suppressed for `fr` (while shown for `zh`).
    Similarly, `reader_live_test.exs` asserts no pinyin for token spans/settings sheet, but never
    opens the word sheet (`#word-sheet-pinyin`) or checks `dictionary_card_store` pinyin for French
    vs Chinese. `ReaderLive`'s `update_setting` handler (`lib/language_app_web/live/reader_live.ex:385-389`)
    rejecting `pinyin_mode` changes for non-reading-aid languages is also unasserted.
  - Fix: extend the French car-mode test to drive to the play step (`#car-continue-button` … or the
    existing scoped-patch test at `car_mode_live_test.exs:56`) and assert
    `refute has_element?(fr_view, "#car-current-pinyin")`, with a `zh` assertion that it is present.
    In `reader_live_test.exs` French test, open the word sheet for `Bonjour` and assert
    `refute has_element?(view, "#word-sheet-pinyin")`, and push `render_hook`/`render_click` for
    `update_setting` `pinyin_mode` to confirm the setting stays unchanged.

### Minor

- [ ] **Heavy duplication across the new French test files**
  - `test/language_app/content/french_tokenizer_validator_test.exs` (550 lines) and the
    `Tokenizer.French` / `Validator.French` describes in `test/language_app/content/french_content_test.exs:28-448`
    are near-identical copies (same fixtures, same `@valid_sentences`/`build_story`/`entries_for`
    helpers, same validator structure/cast/tolerance assertions).
  - `french_content_test.exs:450-538` (`Prompts.French`) overlaps
    `french_prompts_numbers_test.exs`; `french_content_test.exs:541-591`
    (`Speech/Languages.French, Cast, and Cover`) duplicates `french_pipeline_test.exs:177-211`.
  - Fix: one home per behaviour. Keep the dedicated files (`french_tokenizer_validator_test.exs`,
    `french_prompts_numbers_test.exs`, `french_pipeline_test.exs`) and trim
    `french_content_test.exs` to its non-overlapping assertions (e.g., `Languages.French` config +
    DB-backed index/form behavior), or delete it. This also removes repeated 520-word/4685-form
    imports across multiple `DataCase` modules (each `french_pipeline_test.exs` test calls
    `FrenchImport.import_file!()` in `setup`, line 14).

- [ ] **Uncovered French branches in shared modules**
  - `lib/language_app_web/live/community_live.ex:56, 177-183` — `parse_level/2` now delegates to
    `Languages.parse_level(language, level)` (CEFR labels, 1..6 clamp), but
    `test/language_app_web/live/community_live_test.exs` has no `/fr/community` listing/filter test
    (`language_switching_test.exs:392-406` only checks bottom-nav on `/fr/community`). Add a test
    that `/fr/community` lists French stories, labels A1, omits `#community-filter-hsk-7`, and that
    `filter_hsk` with `"A1"`/`"1"` filters correctly.
  - `lib/language_app/content/workers/verify_story_worker.ex:282-298` — fallback slug prefix now
    derives from `Languages.data(code)[:slug_prefix]`; nothing asserts a `fr…-story-<id>` fallback
    (or any non-zh prefix) when `cover_image_url` is nil/unparseable.
  - `lib/language_app/content/pipeline.ex:1677-1679` — `apply_custom_title/3` `"fr"` clause is
    untested (`test/language_app/content/custom_story_workers_test.exs:686-701` only exercises the
    2-arity `zh` path). Add fr/accents cases.
  - `lib/language_app/content/workers/generate_story_worker.ex:412` — `"Histoire inachevée (#{label})"`
    unfinished title untested.
  - `lib/mix/tasks/content.import_french.ex:44-58` — only `--file` is tested
    (`french_import_test.exs:264-283`); `--no-verify`, `--batch-size`, invalid options, and
    unexpected-arg branches are untested.

- [ ] **Apostrophe/hyphen allowance in mobile word-list validation is untested** — `lib/language_app/mobile_api/word_list_validation.ex:16`
  - Evidence: `@latin_only` was widened to `[ '’-]` separators (needed for French elision and
    hyphenated words), but the new French controller test
    (`test/language_app_web/controllers/mobile/custom_story_controller_test.exs:180-190`) sends only
    `«bonjour», école, 你好 привет`. No test sends `"aujourd'hui"`, `"l'école"`, or `"peut-être"`.
  - Fix: include those forms in the French word-list validate test and assert they are recognized
    (and that non-Latin words are still rejected).

- [ ] **Car-mode JS source assertion only proves one of two arrays was updated** — `test/language_app_web/live/car_mode_live_test.exs:49-55`
  - Evidence: `car_mode_live.ex` contains two identical `carModePaths` arrays (lines 2993 and 3022).
    `assert source =~ ~s(["/car-mode", …, "/fr/car-mode"])` passes if only one was updated.
  - Fix: assert both occurrences, e.g. verify the substring count with
    `Regex.scan(~r/\["\/car-mode", "\/zh\/car-mode", "\/ru\/car-mode", "\/es\/car-mode", "\/fr\/car-mode"\]/, source)`
    has length 2, or exercise the hook behavior directly.

- [ ] **Brittle, monolithic seed-content test** — `test/language_app/content/french_seed_content_test.exs:27-137`
  - Evidence: one ~110-line test asserts exact snapshot counts (`520`, `4_685`, `369`, `19`, `57`,
    `285`, `2_975`) and loops over all words/numbers/stories/audio; any fixture change fails with
    mostly bare equality assertions, and one missing clip aborts the whole run before later checks.
  - Fix: split into focused tests (word clips, number clips, manifest story validation, restore
    idempotence/cross-language isolation); derive counts from the parsed data where the exact
    number isn't the behavior under test; keep exact snapshot counts in one clearly named test with
    failure messages.

- [ ] **Fake returns `nil` silently when process dictionary is unset** — `test/support/fake_french_deepseek.ex:5-7`
  - Evidence: `generate_story/2`/`verify_story/3` return `{:ok, Process.get(:french_story)}`
    (→ `{:ok, nil}`) if setup forgot `Process.put/2`; the failure surfaces as a confusing validator
    crash rather than at the boundary.
  - Fix: `case Process.get(:french_story) do nil -> raise "FakeFrenchDeepSeek not configured"; story -> {:ok, story} end`
    (same for verification), or pass fixtures via `opts`.

### Nit

- [ ] `test/language_app/content/french_prompts_numbers_test.exs:94-98` — `assert messages != chinese`
  plus `refute chinese_system == system` and the identical reverse `refute system == chinese_system`;
  keep one comparison.
- [ ] `test/language_app/content/french_tokenizer_validator_test.exs:2` — whole module is
  `use LanguageApp.DataCase, async: false` for a single DB-backed `load_index` test; after
  de-duplication move pure tokenizer/validator tests to `ExUnit.Case, async: true` and keep DB tests
  in a small DataCase module.
- [ ] `test/language_app_web/live/listening_game_live_test.exs:1290` — return value of
  `ListeningMisses.record_result/3` is ignored; pattern-match `{:ok, _} =` (or `:ok =`) so
  persistence failures fail at the call site.
- [ ] `test/language_app/mobile_api/content_ids_test.exs:32-35` — path assertions only check `"es"`;
  add `ContentIds.hsk_path("fr")` / `manifest_path("fr")` and file-existence assertions.
- [ ] Property-based testing suggestion (StreamData): `Numbers.French` `to_words/1`,
  `parse_answer/1`, `matches?/2`, and `variants/1` are ideal roundtrip invariants
  (`n in 0..99_999 → parse_answer(to_words(n)) == n`, `matches?(n, to_words(n))`), and
  `Tokenizer.French.normalize_form/1` (idempotence/NFD→NFC). Current table tests cover 60 cases;
  a `property` would catch numbering gaps cheaper than expanding the table.
- [ ] Hardcoded UI-copy/placeholder assertions in several tests (`custom_story_live_test.exs:80-109`,
  `vocab_live_test.exs:704-709`, `numbers_listen_live_test.exs:421`,
  `language_switching_test.exs:242-244` asserting `"fr-FR-DeniseNeural"` in the attribution page)
  tie tests to exact wording; acceptable as copy regression guards but prefer ids/`data-*` for
  behavior and keep at most one copy assertion per feature.
