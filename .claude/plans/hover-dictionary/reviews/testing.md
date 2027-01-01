# Test Review: hover dictionary feature (branch `hover_dict`)

Files reviewed:
- `test/language_app/content/hanzi_components_test.exs` (new)
- `test/language_app/content/word_breakdown_test.exs` (new)
- `test/language_app/content/cedict_test.exs` (`lookup_many` additions)
- `test/language_app_web/live/reader_live_test.exs` (hover dictionary + terms gate additions)
- `test/support/fixtures.ex` (`cedict_entry_fixture`)
- Implementation context: `hanzi_components.ex`, `word_breakdown.ex`, `cedict.ex`, `reader_live.ex`, `reader_components.ex`, `assets/js/hover_dictionary.js`

## Summary

The new unit tests for `HanziComponents`, `WordBreakdown`, and `Cedict.lookup_many` are clean: async where safe, fixtures unique, pattern-matching used well, no sleeps, no Mox. The LiveView tests cover the happy path of `?word=` click → patch → reload → close → back/forward and invalid-param canonicalization well. However, a new public function (`WordBreakdown.breakdown/2`) has zero coverage *and* zero callers, several URL-clearing and card-filtering behaviors added by this feature are untested, `Cedict.lookup_many/2`'s `:readings` option is only indirectly covered, and the client-side `.HoverDictionary` hook has no automated tests (and no JS harness exists in the repo).

## Iron Law Violations

No Iron Law violations found.

- `async: false` in `WordBreakdownTest` (line 2) and `CedictTest` (line 2) is justified: `test/support/data_case.ex:11-13` documents that the SQLite3 adapter cannot run the sandbox async; `reader_live_test.exs:2` is a ConnCase+DB test.
- No Mox, no `Process.sleep`, no database mocking, no hardcoded unique fixture values (`test/support/fixtures.ex:70-88` uses `unique_suffix/0`).
- Project Iron Law "every behavior change ships with tests" is **partially violated** for the JS hook and URL-clearing behavior — see R1/R2/W8.

## Issues Found

### BLOCKER

- [ ] **B1 — New public function with zero test coverage (and zero callers): `WordBreakdown.breakdown/2`.** `lib/language_app/content/word_breakdown.ex:90-97` defines `breakdown/2` with `@doc`/`@spec`, but no test and no production call site references it (`grep WordBreakdown.` only finds `build_cards/2` and `card_key/2`). Under the review escalation rule ("New public context functions with zero test coverage"), this is Critical. Fix: either delete the dead wrapper or add tests in `test/language_app/content/word_breakdown_test.exs` covering a known card (returns card map), an unknown surface (still returns a card with empty definitions), and a non-`"zh"` language code.

### REQUIRED

- [ ] **R1 — URL `?word=` is never tested to clear on sentence/chapter navigation.** `maybe_clear_word_url/1` (`lib/language_app_web/live/reader_live.ex:1389-1395`) is called from `move_sentence/2` (`:771`), `switch_chapter/3` (`:789`), cross-chapter word stepping (`:883`) and `sentence_changed` (`:957`). The only URL-clearing test is the close button (`test/language_app_web/live/reader_live_test.exs:2090-2092`). Add tests: open `?word=token1.id`, then `render_click` `#next-sentence` / `#chapter-next-button` / `#chapter-tab-<id>` / `render_hook("sentence_changed", ...)` and assert `assert_patch(view, "/stories/#{story.id}")` and `refute has_element?(view, "#word-sheet")`. `two_chapter_story/0` (`reader_live_test.exs:96`) already exists for the chapter cases.

- [ ] **R2 — Valid token id outside rendered sentences is untested.** `handle_params/3` (`reader_live.ex:248-261`) resolves via `find_token(rendered_sentences(socket), id)`; `rendered_sentences/1` (`:1335-1341`) returns only the current chapter unless `continuous_reading` is on. A `?word=<token in chapter 2>` link with continuous reading off hits the canonicalize branch (`:260`) and the sheet is silently dropped; with continuous reading on it should open. Neither path is tested. Add both using `two_chapter_story/0` (`reader_live_test.exs:96`) — chapter two tokens already seeded there.

- [ ] **R3 — `visible_dictionary_cards/4` filtering is untested.** `reader_live.ex:1110-1126` (called at `:1817`) restricts templates to rendered tokens and branches on `settings.continuous_reading`. No test asserts that a chapter-2 token has no `template[data-dictionary-card=...]` while reading chapter 1, nor that toggling continuous reading adds chapter-2 templates. Add a test with `two_chapter_story/0` and `refute has_element?(view, "#dictionary-card-templates template[data-dictionary-card='s第二']")`, then enable `#continuous-reading-toggle` and assert presence.

- [ ] **R4 — Broadcast definition/pinyin refresh into hover templates is untested (`update_cards/2`).** `reader_live.ex:1443-1456` updates card definitions/pinyin/HSK in `dictionary_cards`, but the existing refresh test (`reader_live_test.exs:750-783`) only asserts `#word-sheet-*` and `#token-...-pinyin`, and `hover templates update word status in the reader` (`:2213-2235`) only asserts status text. Add an assertion on `#dictionary-card-templates template[data-dictionary-card='e#{entry1.id}']` HTML after `WordLookup.broadcast_updated([entry1.id])` + `:sys.get_state(view.pid)` to prove the hover card shows the newly looked-up definition/pinyin.

- [ ] **R5 — DictionaryEntry-backed character branches and deterministic ordering are untested.** In `lib/language_app/content/word_breakdown.ex`: `lookup_dictionary_chars/2` (`:258-263`) and `entry_sort_key/1` (`:301-310`), plus the `dict_char` branches in `build_chars/4` (`:172`, `:179-181`, `:231`) and component `component_dict` branches (`:198`, `:207-208`). `word_breakdown_test.exs` only seeds `cedict_entry_fixture/1` (`:6-62`), never `dictionary_entry_fixture/1`, so `Map.new(dict_chars)` is always empty and the query at `:259-262` is only ever exercised with zero matches. Add a test seeding single-character `dictionary_entry_fixture`s (including two duplicate `好` entries with different `hsk_level`/`frequency_rank`) and assert char pinyin/definitions/`hsk_level` and that the lower-priority duplicate wins/loses deterministically per `entry_sort_key/1`.

- [ ] **R6 — `Cedict.lookup_many/2` `:readings` option is not directly tested in `cedict_test.exs`.** `lib/language_app/content/cedict.ex:57` (`readings = Keyword.get(opts, :readings, %{})`) and its use at `:105` are only covered indirectly through `word_breakdown_test.exs:152-178`. The existing `describe "lookup_many/1"` block (`cedict_test.exs:81-112`) never passes `readings:`, and never passes a mismatched reading to prove the fallback. Add a batch polyphone test mirroring `lookup/2`'s readings test (`cedict_test.exs:32-54`): two `行` entries + `lookup_many(["行"], readings: %{"行" => "háng"})` and `readings: %{"行" => "xíng"}`.

### WARNING

- [ ] **W1 — Misleading test name / missing assertion: `word_breakdown_test.exs:129-150`.** "prefers provided token pinyin and definition but fills blank fields from CC-CEDICT" seeds all fields non-blank (`pinyin: "token-reading"`, `definitions: ["token definition"]`), and only asserts those provided values win; nothing from CC-CEDICT is asserted to be filled (`card.traditional` is never checked despite `traditional` fallback at `word_breakdown.ex:127-131`). Either split into two tests or add a second word map with blank pinyin/definitions and assert the CC-CEDICT fill plus `card.traditional == "好像"`.

- [ ] **W2 — Raw HTML string assertions on hover card templates instead of element selectors; couples to generated data.** `reader_live_test.exs:2140-2156` uses `render()` and `=~` for `"Characters &amp; components"` (`:2146`), `data-breakdown-char=\"你\"` (`:2147-2148`), `"Radical"`, `"女"` (`:2152-2153`) and the literal etymology hint `"A woman 女 with a son 子"` (`:2156`). The `&amp;` assertion encodes HTML escaping, and the literal hint couples the reader test to `priv/data/hanzi_components.json` output (regenerating the data breaks the test for a non-behavioral reason). Prefer `has_element?(view, "#dictionary-card-templates template[data-dictionary-card='e#{entry1.id}'] [data-breakdown-char='你']")` etc. (Floki parses `<template>` children), and assert hints via the `HanziComponents` module or derive the expected hint from the module instead of hardcoding prose. Same issue in `reader_live_test.exs:2168-2171` (`render()` + `=~` on `#word-sheet-breakdown` where `#word-sheet-char-0`, `#word-sheet-char-1` selectors already exist at `:2165-2166`; at least assert text content with `has_element?(view, "#word-sheet-char-0", "nǐ")` style).

- [ ] **W3 — Weak negative assertion for template status; no stable selector on the status badge.** `reader_live_test.exs:2225` uses `refute initial_html =~ "Known"`. "Known" is a short common word and the card text is unconstrained (e.g. "Not known" would pass). The status badge rendered by `word_card` (`reader_components.ex:421-427`) has no `id` or `data-*` attribute when `id_prefix` is nil (templates), so a selector is impossible. Add `data-word-status={@status}` to the badge and assert `refute has_element?(view, "#dictionary-card-templates template[...] [data-word-status='known']")` then `assert has_element?...` after marking.

- [ ] **W4 — Weak/tautological caching assertions and magic threshold in `HanziComponentsTest`.** `test/language_app/content/hanzi_components_test.exs:47` `assert HanziComponents.all() == HanziComponents.all()` is a tautology (same `:persistent_term` value) and does not verify caching; `:46` `map_size(...) > 5_000` is a magic number tied to the generated JSON that will fail on legitimate data regeneration. Assert structural invariants instead (e.g., contains `"好"` and `:decomposition`/`:radical` keys), and drop or explain the cross-call equality. Also `get/1` trims whitespace (`hanzi_components.ex:37`) but `get(" 好 ")` is untested; `get/1` returning `nil` for a known-but-empty entry vs unknown char is only tested with `"𠀀"` (`:38`).

- [ ] **W5 — Near-tautological batch assertion and duplicated insert helper in `cedict_test.exs`.** `test/language_app/content/cedict_test.exs:106` `assert result["同學"].traditional == "同學"` is true for any result under that key; the meaningful assertion is `result["同學"].simplified == "同学"` (proves the traditional-form lookup branch in `cedict.ex:87-95`). Also the private `insert_cedict!/1` (`cedict_test.exs:8-12`) duplicates the new `cedict_entry_fixture/1` (`test/support/fixtures.ex:70-88`) — use the fixture so all CEDICT seeding goes through one path (and it already handles unique defaults).

- [ ] **W6 — Terms-gate `?word=` behavior only tested on initial request, not on a connected live patch.** `reader_live_test.exs:347-363` covers the disconnected initial request redirect; the connected branch `reader_live.ex:263-265` (`Map.has_key?(params, "word") -> push_patch`) is not driven via `render_patch(view, "/stories/#{story.id}?word=#{token1.id}")` on an already-mounted gated view. Add that, asserting `assert_patch(view, canonical)` and `refute has_element?(view, "#word-sheet")` / no templates. Also the "signed-in but not-accepted" gate case never asserts `refute has_element?(view, "#dictionary-card-templates")` (`reader_live_test.exs:328-334` only checks `#reader-content`/`#audio-player`).

- [ ] **W7 — Definition-lookup enqueue on `?word=` reload is untested.** `handle_params/3` calls `maybe_enqueue_definition_lookup(token)` (`reader_live.ex:250`, `:1373-1378`), but the only enqueue assertion is the click path (`reader_live_test.exs:725-735`). Add: `live(conn, ~p"/stories/#{story.id}?word=#{token.id}")` for a token whose entry definitions are `[]`, then `assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)` and `job.args["entry_ids"] == [entry.id]`.

- [ ] **W8 — Client-side `.HoverDictionary` hook has zero automated coverage.** `assets/js/hover_dictionary.js` (show/hide timers, `aria-describedby`, Escape, scroll-hide, `updated()` template refresh, popover positioning) is untested; no JS/Playwright test files exist in the repo (`find` for `*.test.js`/`*.spec.ts` returned none). Server tests only cover the markup contract (`#reader-page[phx-hook='HoverDictionary']` at `reader_live_test.exs:2077`, `data-card-key` `:2078`, templates). At minimum add a manual QA checklist for the hook; ideally add Playwright/browser coverage for hover-show, click-hide, Escape, and `updated()` re-clone since this is the feature's namesake behavior.

- [ ] **W9 — Negative/edge inputs for `select_token` and `close_word_sheet` untested.** `reader_live.ex:420-427` ignores unknown token ids; `:429-437` only patches when `word_param` is an integer. Add `render_hook(view, "select_token", %{"token-id" => "999999"})` asserting no patch/sheet change, and a test that closing a sheet opened without `?word=` doesn't emit a patch (e.g., open via `render_hook` or after `render_patch` to URL without word).

- [ ] **W10 — `normalize_definitions/1` variants untested.** `word_breakdown.ex:329-347` handles `nil`, string, list, map, and other types. `word_breakdown_test.exs` only passes lists (`:73`, `:136`) and `[]`. Add a test passing `definitions: "single string"`, `%{part_of_speech: "n"}`-style map, and `nil` to assert normalization output.

- [ ] **W11 — Truncation limits and pinyin-alignment fallback untested.** `@max_char_definitions 3`, `@max_component_definitions 2`, `@max_components 6` (`word_breakdown.ex:21-23`, applied at `:188`, `:218`, `:196`) are never exercised (all fixtures have ≤2 definitions, ≤2 components). Also the `aligned?` false branch (`:159`, `:171-173`) is never tested — e.g. a 2-char surface `"好像"` with a single-syllable `pinyin: "hǎo"` should fall back to per-char readings rather than mis-assign `Enum.at(syllables, index)`. Add tests for both. Non-blocking but these are new branches with no coverage.

- [ ] **W12 — `lookup_many` chunk boundary (300 terms) untested.** `cedict.ex:74-109` chunks at 300; `cedict_test.exs` only passes 6 terms (`:99`). A regression in chunking (e.g., dropping terms beyond the first chunk) would not be caught. Add a test with 301 terms (e.g., 300 known inserts is expensive; alternatively insert 2 entries and pass 301 strings) asserting both the first and last term resolve.

### NIT

- [ ] **N1 — Duplicated CEDICT seed data and inconsistent helper placement.** `seed_haoxiang_data/0` (`word_breakdown_test.exs:6-62`) and `seed_breakdown_cedict_entries/0` (`reader_live_test.exs:2238-2266`) both hand-roll long fixture lists that overlap (女, 子, 好). `seed_breakdown_cedict_entries` is also defined at the bottom of the `describe "hover dictionary"` block (`:2238`) while `basic_story/1` (`:22`) and `two_chapter_story/0` (`:96`) live at module top. Move helpers to module level and consider `setup` for the common fields.

- [ ] **N2 — `word_breakdown_test.exs:65-110`** asserts `card.definitions == ["to seem", "to be like"]`, `card.hsk_level == 2`, etc. with `==`; pattern matching `%{definitions: ["to seem", "to be like"], hsk_level: 2}` would be more idiomatic and fail with clearer diffs, consistent with the map patterns used elsewhere in the same test.

- [ ] **N3 — `HanziComponentsTest` (`:3`) writes to `:persistent_term` globally.** `async: true` is safe because the value is deterministic, but note it in a comment so a future test doesn't assume clean per-test state; consider `on_exit` cleanup only if the cached map becomes mutable.

- [ ] **N4 — `word_breakdown_test.exs:221-224`** naming: `build_cards([%{surface: ""}], "zh")` belongs in a "blank surfaces are dropped" test separate from "empty input", and `build_cards/1` with the default language (`word_breakdown.ex:70`) is never called without the explicit second arg — add one default-arg call (`normalize_language(nil)` at `:111` untested).

## Verdict

**REQUIRES CHANGES**

Blocking items: **B1** (new public `WordBreakdown.breakdown/2` with zero coverage/callers) — must be removed or tested. **R1–R6** cover real behavior added in this branch (`?word=` clearing on navigation, out-of-chapter word links, template visibility filtering, broadcast card updates, DictionaryEntry character branches, `lookup_many` `:readings` direct contract) and should land before merge to satisfy the project rule that LiveView URL-param behavior and every behavior change are tested. W1–W12 are warnings/hardening; N1–N4 are optional polish.
