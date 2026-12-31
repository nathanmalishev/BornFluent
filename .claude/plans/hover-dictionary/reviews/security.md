# Security & Data Handling Review — Hover Dictionary (branch `hover_dict`)

**Verdict: PASS WITH WARNINGS**

No BLOCKER or REQUIRED findings. Checked and clean: HEEx escaping of all user/dictionary data,
no `raw/1` in feature files (JSON-LD escaping via `Layouts.json_ld/1` — `layouts.ex:223-227`
replaces `<` before `raw`), parameterized Ecto queries (`^chunk` / `^chars`, no `fragment`),
no `String.to_atom` / `binary_to_term` on user input, terms gate on content + word sheet +
dictionary templates, server-side-only `word_sheet`/`user_id` for `mark_word` and
`toggle_upvote`, JS uses `cloneNode`/`dataset`/`textContent` only (no `innerHTML`), secrets in
`runtime.exs`, CSRF + secure headers in browser pipelines. Attribution/LGPL/Unihan notices are
present and complete in repo docs.

---

## Warnings

### W1. Unchunked SQL IN list built from whole-story graphemes — `WARNING`
- **Location**: `lib/language_app/content/word_breakdown.ex:258-272` (query at `:269`),
  called from `lib/language_app_web/live/reader_live.ex:176` → `build_dictionary_cards/2`.
- **Issue**: `where: d.simplified in ^chars` is parameterized (no injection), but `chars`
  comes from `all_char_terms/1` (`word_breakdown.ex:278-294`): every grapheme of every token
  surface in the *entire* story **plus** up to 6 component characters per grapheme (`@max_components`),
  uniq'd but **not chunked**. `Cedict.lookup_many/2` explicitly chunks at 300
  (`cedict.ex:74`); this query does not. Long seeded stories (or any future larger story) can
  produce thousands of bind parameters in one statement, risking Postgres parameter-limit
  errors and slow plans on every reader mount.
- **Fix**: reuse the chunking pattern:
  ```elixir
  chars
  |> Enum.chunk_every(300)
  |> Enum.reduce(%{}, fn chunk, acc ->
    Repo.all(from d in DictionaryEntry,
      where: d.language_code == "zh" and d.simplified in ^chunk)
    |> Enum.group_by(& &1.simplified)
    |> Map.new(fn {c, list} -> {c, Enum.min_by(list, &entry_sort_key/1)} end)
    |> Map.merge(acc)
  end)
  ```

### W2. Dictionary cards built before the terms gate — `WARNING`
- **Location**: `lib/language_app_web/live/reader_live.ex:176` vs gate at `:167`.
- **Issue**: `build_dictionary_cards(chapter_sections, story.language_code)` runs
  unconditionally in `mount_story/3`, i.e. also for a gated `source: "custom"` story that the
  visitor may not read yet (and for stories whose chapters have no sentences). Every
  unauthenticated request to a gated story therefore pays the two dictionary queries (W1) plus
  `HanziComponents` work, even though nothing derived from it is rendered
  (`dictionary_templates` is gated at `:1814-1815`).
- **Fix**: `dictionary_cards = if terms_accepted?, do: build_dictionary_cards(...), else: %{}`
  (and skip when `chapter_sections` has no tokens).

### W3. Per-render recomputation of visible cards (client-triggerable) — `WARNING`
- **Location**: `reader_live.ex:1110-1124` (`visible_dictionary_cards/4`) invoked from the
  template at `reader_live.ex:1816-1819`; `reader_components.ex:539-563`
  (`dictionary_templates/1`) re-renders one `<template>` per visible card.
- **Issue**: with `continuous_reading` on, every render flattens **all** chapters' sentences
  and all tokens to recompute `keys`, then re-renders every template. Any client-pushed event
  (`sentence_changed`, `select_token`, settings toggles, playback transitions) triggers this.
  Work is bounded by story size, but it is O(all tokens) allocations per event with no caching.
- **Fix**: compute and store the visible-template map in `assign` on chapter/settings/card
  changes; render straight from assigns.

### W4. `?word=` deep link only resolves within rendered sentences — `WARNING`
- **Location**: `reader_live.ex:249` (`find_token(rendered_sentences(socket), id)`),
  `:1335-1343` (`rendered_sentences/1`).
- **Issue**: when `continuous_reading` is `false`, `rendered_sentences/1` is only the current
  chapter. A shared/bookmarked `/stories/1?word=<token in chapter 2>` — or a reload after
  progress moved chapters — silently canonicalizes to `/stories/1` (`:260`) and drops the word.
  Also `?word=007` resolves to token 7 but the URL is left non-canonical (`parse_integer/1`,
  `:1503-1508`).
- **Fix**: search all `chapter_sections` first; if found, switch to that chapter/sentence and
  open the sheet. Normalize accepted ids with `reader_path(socket, word: id)` via `push_patch`.

### W5. Unauthenticated `?word=` enqueues definition jobs — `WARNING` (low)
- **Location**: `reader_live.ex:251`, `:1374-1378` → `WordLookup.enqueue_if_missing/1`
  (`word_lookup.ex:97-98`, `:129-140`).
- **Issue**: any anonymous visitor hitting `?word=<valid token id>` for a token with no
  definitions enqueues a DeepSeek-backed lookup job. Exposure is bounded (only tokens in the
  current story, `missing_entries/1` filter, 5-attempt cap, dedupe by `batch_key`), but it is
  an unauthenticated path that spends paid API budget.
- **Fix**: only enqueue for signed-in users, or add a per-IP/rate guard.

### W6. Template-clone sink is safe today but fragile — `WARNING` (hardening)
- **Location**: `assets/js/hover_dictionary.js:74`, `:262`
  (`popover.replaceChildren(template.content.cloneNode(true))`), source markup at
  `reader_components.ex:549-561` (`<.word_card>`).
- **Issue**: no injection exists today — every interpolated field (`surface`, `pinyin`,
  `definitions`, `char.hint`, component text) is HEEx-escaped, so the template contains text
  nodes, not elements. But scripts cloned out of `<template>` content **do** execute once
  inserted into the live document; the moment any card field is rendered with `raw/1` or an
  HTML-ish attribute, this becomes stored XSS reachable on hover. Popover content also sits
  outside `#reader-page` (appended to `body`), so future selectors must stay `dataset`-based
  (they currently are: `:106-110`, `:247`).
- **Fix**: add a regression test asserting `<` in a token surface/definition renders escaped
  inside `template[data-dictionary-card]`, and keep `raw/1` banned in `word_card`.

---

## Nits

- **N1** `reader_live.ex:115-165` + `:190`: a terms-gated custom story still emits title,
  description and JSON-LD `LearningResource` metadata to unaccepted visitors. Metadata only;
  consider omitting `description`/`alternateName` while `!terms_accepted?`.
- **N2** `reader_live.ex:1501-1510`: `parse_integer/1` accepts arbitrary-length digit strings
  (bignum parse), leading zeros, `+`/`-`. Query-string length is bounded by the server, so low
  risk — still worth a `byte_size` cap and rejecting non-canonical forms.
- **N3** `word_breakdown.ex:60`: `card_key(nil, surface)` = `"s" <> surface` puts the raw
  surface into `data-card-key`/`data-dictionary-card` (duplicate of the rendered text, escaped,
  no selector use). Consider a hash for attribute size.
- **N4** Attribution: `priv/data/ATTRIBUTION.md` + `priv/data/licenses/makemeahanzi-LICENSE.txt`
  contain CC-CEDICT (CC BY-SA 4.0), Unihan notice, and full LGPL-3.0 text — complete. However
  `/attribution` (`legal_html/attribution.html.heex:17`) points at the *server path*
  `priv/data/licenses/makemeahanzi-LICENSE.txt` with no public link, and the reader sets
  `hide_nav hide_footer` (`reader_live.ex:1526`), so no attribution link is visible on the page
  that renders CC-CEDICT/makemeahanzi-derived definitions. Add a credit link in the word sheet
  or popover footer and serve/expose the LGPL text.
- **N5** `reader_live.ex:167`: only `source == "custom"` is gated; AI-generated library stories
  (`source: "generated"`) are not. Looks intentional (operator-reviewed), but confirm it matches
  the terms wording, which says "AI-generated community story".
- **N6** Tests (`test/language_app_web/live/reader_live_test.exs:271-363`): good coverage of
  guest/signed-in gates and the initial `?word=` redirect on a gated story. Gaps: no
  patch-path test for `reader_live.ex:264-265` (`render_patch(view, "/stories/1?word=<token>")`
  on a gated view), no assertion that the gated HTML body does not contain sentence text or
  definitions (only absence of `#reader-content`), and no signed-in-but-unaccepted `?word=` case.

---

## Manual checks to run

```
mix sobelow --exit medium
mix deps.audit
mix hex.audit
```
