# Code Review: Hover Dictionary Feature — Round 2 (branch `hover_dict`)

## Summary
- **Status**: ⚠️ Changes Requested (minor)
- **Verdict**: PASS WITH WARNINGS
- **Issues Found**: 4 WARNING, 4 NIT (0 BLOCKER, 0 REQUIRED)

## Previous Findings — Resolution Status

- **BLOCKER (template patching) — RESOLVED.** `dictionary_card_store/1` now renders
  plain hidden `<div data-dictionary-card>` nodes (`lib/language_app_web/components/reader_components.ex:557-558`),
  so morphdom patches them normally; the hook clones the live node (`assets/js/hover_dictionary.js:112, 119-123`).
  Tests now assert status changes propagate (`test/language_app_web/live/reader_live_test.exs:2231-2245`)
  and async definitions propagate (`...:2247-2258`).
- **REQUIRED 1 (`card_key/2` ignores surface) — RESOLVED.**
  `lib/language_app/content/word_breakdown.ex:63-69` keys by `e<id>:<surface>` / `s:<surface>`;
  `token_view/3` uses the same function (`lib/language_app_web/live/reader_live.ex:1370`);
  covered by `test/language_app/content/word_breakdown_test.exs:221-245, 288-294`.
- **REQUIRED 2 (multi-chapter `?word=` reload) — RESOLVED.**
  `handle_params/3` falls back to `find_token_in_sections/2` and calls `activate_section_for_token/4`
  (`lib/language_app_web/live/reader_live.ex:259-273, 1178-1197`); the lookup does not depend on
  `current_user`, so guests work too. Tested for a two-chapter story at
  `test/language_app_web/live/reader_live_test.exs:2275-2296`.
- **Previous WARNING 1 (cards built for whole story) — RESOLVED for rendering.**
  `visible_dictionary_cards/4` is cached in `:visible_dictionary_cards`
  (`reader_live.ex:1131-1160, 1894-1899`) and missing cards are built lazily on inline
  terms acceptance (`ensure_dictionary_cards/1`, `1162-1176`). Tests at `...:2314-2335`.
- **Previous WARNING 3 (HanziComponents in request path) — SUBSTANTIALLY RESOLVED**
  (preloaded at boot, `lib/language_app/application.ex:24`); see WARNING 4 below for the
  remaining startup-crash concern.
- **Previous WARNING 2 (popover refresh on every patch) — PARTIALLY RESOLVED**: scrollTop is
  preserved (`hover_dictionary.js:78, 81`), but re-index/re-clone still runs on every patch (WARNING 2 below).
- **Previous WARNING 4 (a11y) — PARTIALLY RESOLVED**: popover is focusable and has a focusout
  handler, but nothing focuses it and `handleFocusIn` is still gated on `desktopHover` (WARNING 3 below).
- **NIT 1 (dead `breakdown/2`) — RESOLVED** (function removed).
- **NITs 2–4 — still open** (see NIT 3, NIT 4 below).

## Critical Issues (BLOCKER)
None.

## REQUIRED
None.

## Warnings

1. **`assets/js/hover_dictionary.js:66-70` + `:325-326` — `updated()` cancels a pending hover show.**
   `updated()` runs on every LiveView patch and calls `this.hide()` whenever `this.activeToken`
   is `nil`. `hide()` calls `clearTimers()`, which clears `showTimer` and `pendingToken`
   (`hover_dictionary.js:229-233`). A LiveView patch arriving inside the 55 ms `SHOW_DELAY_MS`
   window after `mouseover` silently drops the popover (the user has to leave and re-hover).
   ```js
   // Current (updated)
   if (!this.activeToken || !this.activeToken.isConnected) {
     this.hide();
     return;
   }

   // Suggested
   if (!this.activeToken) return;          // leave pending show timer intact
   if (!this.activeToken.isConnected) {
     this.hide();
     return;
   }
   ```

2. **`assets/js/hover_dictionary.js:63-82, 110-117` — full re-index + re-clone of the popover on every patch.**
   `indexCards()` re-runs `this.el.querySelectorAll("[data-dictionary-card]")` and rebuilds the
   Map on every LiveView patch (settings, status, navigation, async definition updates), and while
   the popover is open `replaceChildren(this.cloneCard(card))` destroys and rebuilds its DOM
   (wiping any text selection) and re-runs `getBoundingClientRect()` layout. For a continuous
   reading story with hundreds of cards this is O(N) DOM work per patch even when nothing changed.
   Consider tracking a server-bumped version/counter and skipping the rebuild when unchanged.

3. **`assets/js/hover_dictionary.js:177-183, 238-250` — keyboard users still cannot reach the popover.**
   The popover is now `tabindex="0"` with a `focusout` handler, but no code ever focuses it and it
   is appended to `document.body`, i.e. after all page content in tab order. Tabbing from a token
   moves to the next reader control, `focusout` schedules hide in 140 ms, and the popover is gone
   long before Tab can wrap around to it. `handleFocusIn` (line 178) also still bails out when
   `!this.desktopHover`, so a keyboard-only user on a touch-primary device gets no popover at all.
   Separately, `role="tooltip"` + `aria-describedby` pointing at a full `word_card` (heading +
   multi-row breakdown) is a semantically heavy description. Either make the popover reachable
   from the token in the focus order (focus it on a keyboard trigger, keep it open while focus is
   inside so its content is scrollable), or drop `aria-describedby` and rely on the Enter/click
   sheet as the accessible affordance.

4. **`lib/language_app/content/hanzi_components.ex:70-83` + `lib/language_app/application.ex:24` — boot preload has no failure handling.**
   `HanziComponents.all/0` now runs in `Application.start/2`, which removes the request-path
   parse and the concurrent-first-hit race, but `load/0` is still bare
   `File.read!() |> Jason.decode!()`. A missing or corrupt `priv/data/hanzi_components.json` now
   crashes `Application.start/2` (crash loop, nothing serves) instead of degrading to a missing
   component breakdown. Since the data is an optional enhancement, wrap the read/decode in
   `try/rescue` and return `%{}` (with a `Logger.warning/1`) so the app still boots.
   The lazy branch in `all/0` (`:58-66`) still has the `:persistent_term.put/2` race if the cache
   is ever cleared at runtime, but that path is unreachable in normal operation after the boot load.

## NITs

1. **`lib/language_app_web/live/reader_live.ex:1189-1197` — `activate_section_for_token/4` skips `persist_progress/1`.**
   Compare `switch_chapter/3` (`:797-812`), which persists progress after changing chapter. A
   signed-in user opening `?word=<token in chapter 2>` is visually switched to chapter 2 but their
   stored `chapter_id` remains the old chapter; a later reload without `?word=` lands back on the
   old chapter. Harmless for the deep link itself (the re-scan fixes it), but inconsistent.

2. **`lib/language_app/content/word_breakdown.ex:63-69` vs `:101-103` — `card_key/2` does not trim `surface`.**
   `normalize_word/1` trims before calling `card_key/2`, while `token_view/3`
   (`reader_live.ex:1370`) passes the raw `token.surface`. Today's tokenizers never emit padded
   surfaces, so keys match, but any seeded/imported token with whitespace around its surface
   would silently miss its card. Trimming inside `card_key/2` makes the contract self-contained.

3. **`lib/language_app/content/word_breakdown.ex:146` — `cedict_word && cedict_word.hsk_level` is still dead.**
   `Cedict.to_result/1` (`lib/language_app/content/cedict.ex:110`) always sets `hsk_level: nil`.
   Also `normalize_definitions/1` is still evaluated twice per branch (`:177` + `:180`, `:207` + `:208`);
   compute once and reuse.

4. **`lib/language_app/content/cedict.ex:31-53` vs `:63-100` — `lookup/2` still duplicates the fetch/group/`choose/3` pipeline of `lookup_many/2`.**
   `lookup/2` can delegate to `lookup_many([word], pinyin: opts[:pinyin])` and unwrap the result to
   keep a single code path. (Carried over from round 1.)

## Notes on Verified-Correct Behavior (round 2 spot checks)
- `dictionary_card_store/1` wrapper is `hidden aria-hidden="true"` and the per-card divs are not
  hidden (`reader_components.ex:557-558`), so `cloneCard/1` produces a visible popover node; no
  duplicated DOM ids because `word_card` is called with the default `id_prefix: nil`.
- Card ordering in the store is deterministic (`Enum.sort_by(& &1.key)`, `reader_components.ex:553`),
  so unkeyed `:for` morphing stays aligned across chapter switches.
- `lookup_dictionary_chars/2` is chunked at 300 (`word_breakdown.ex:266`); `Cedict.lookup_many/2`
  is chunked at 300 as well (`cedict.ex:74`), keeping SQL bind counts under SQLite's limit;
  chars are deduped before chunking (`all_char_terms/1`, `word_breakdown.ex:280`).
- `visible_dictionary_cards` is recomputed in every path that can change the rendered scope:
  `assign_chapter_data/3` (`reader_live.ex:996`), `apply_setting/2` (`:768`), and
  `assign_updated_entries/2` (`:1520`).
- `pendingToken`/`showTimer` bookkeeping in `handleMouseOver` (`hover_dictionary.js:142-146`) no
  longer re-schedules a show timer for the same token; `handleFocusIn` clears a pending show timer
  before showing (`:181`).
