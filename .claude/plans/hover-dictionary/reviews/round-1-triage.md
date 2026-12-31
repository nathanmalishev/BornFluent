# Review triage — internal round 1

Inputs: elixir-reviewer, testing-reviewer, security-analyzer (files in this dir).

## Fixed (BLOCKER / REQUIRED)

| Finding | Fix |
|---|---|
| BLOCKER: LiveView cannot patch inside `<template>` → hover cards frozen | Replaced `<template>` store with hidden `<div data-dictionary-card>` nodes (`ReaderComponents.dictionary_card_store/1`); JS clones live DOM nodes. Verified by tests + `updated()` refresh preserves scroll. |
| REQUIRED: `card_key/2` ignored surface when entry_id present (shared Russian inflections collapse) | Key is now `e<id>:<surface>` / `s:<surface>`. Added unit test for shared-entry distinct surfaces. |
| REQUIRED: `?word=` reload lost for multi-chapter stories when continuous reading off | `handle_params` falls back to searching all chapter sections and switches to the token's chapter (`activate_section_for_token/4`). Added multi-chapter deep-link test. |
| BLOCKER (testing): `WordBreakdown.breakdown/2` unused/untested | Removed the unused public function. |
| REQUIRED (testing): chapter/sentence navigation clearing `?word=` untested | Added test clicking `#chapter-next-button` while sheet open → asserts patch to canonical URL and closed sheet. |
| REQUIRED (testing): token outside rendered chapter untested | Covered by multi-chapter deep-link test. |
| REQUIRED (testing): visible card filtering untested | Added test: only current chapter cards rendered; chapter switch + continuous-reading toggle update store. |
| REQUIRED (testing): broadcast definition update untested | Added test: `word_definitions_updated` broadcast refreshes hidden hover card definitions. |
| REQUIRED (testing): single-character dictionary entry preference/duplicate sort untested | Added unit test preferring dictionary entry over cedict and lowest-HSK duplicate. |
| REQUIRED (testing): `Cedict.lookup_many/2` `:readings` and 300-term chunk edge untested | Added both unit tests. |
| SECURITY W1: unchunked `dictionary_entry` char query | Chunked 300 terms per query, matching `Cedict.lookup_many/2`. |
| SECURITY W2: cards built before terms gate | Only computed at mount when terms accepted; lazily built on inline `accept_terms` success. Added gate/accept tests. |
| SECURITY W3: `visible_dictionary_cards` recomputed every render | Cached in `:visible_dictionary_cards` assign, updated on chapter data, settings, broadcasts, and card build. |
| SECURITY W4: deep-link chapter resolution | Fixed with `find_token_in_sections/2` fallback (see above). |
| WARNING: lazy `HanziComponents` file read on first request / concurrent race | Preloaded once in `LanguageApp.Application.start/2` into `:persistent_term`; simplified `get/1`. |
| WARNING: popover `updated()` re-clone loses scroll | Preserves `popover.scrollTop` across refresh. |
| WARNING: accessibility (keyboard scroll / hybrid laptops) | Popover is focusable (`tabindex=0`) with focusout handling; pointer query uses `(any-hover: hover) and (any-pointer: fine)`. |
| WARNING (testing): brittle raw-HTML / exact hint / `&amp;` assertions, misleading test name, tautological `all() == all()`, status refute | Switched to element selectors (`[data-character-breakdown]`, `[data-word-status]`), looser hint fragments, removed tautology, renamed test. |

## Deferred / declined
- `.HoverDictionary` JS hook has no automated browser/JS harness in this repo (no package.json/jsdom). DOM-free server behavior is covered by ExUnit; JS bundle compiled via `mix assets.build`. Deferred adding a JS test harness as out of scope.
- Anonymous `?word=` enqueues bounded/deduped definition lookup — same pre-existing behavior as clicking a token; kept.
- Template-clone sink XSS hardening note: JS uses `cloneNode` only (no `innerHTML`); data is HEEx-escaped. Comment added in JS to prevent future `innerHTML` use.
- Hydration/JS hook smoke cannot be verified in ExUnit; confirmed hook registered and compiled into `priv/static/assets/js/app.js`.
