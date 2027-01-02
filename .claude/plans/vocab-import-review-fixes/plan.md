# Vocab Import Review Fixes — Implementation Plan

Source: `/skill:phx-review` of commit `d0aa99d5` ("better import") on branch
`crash_import`.
Depth: standard (context + LiveView + Oban worker + tests; no schema migration)
Split decision: single plan — all findings are on the vocabulary page/import
follow-up path and share the same verification phase.
Deferred findings: **none** — every review finding is mapped below.

## Traceability

| Finding | Severity | Covered by |
|---|---|---|
| Non-ASCII saved-word search no longer case-insensitive (`vocabulary.ex:1682`) | WARNING | Phase 1 |
| Clamped `page` not re-canonicalized after event-driven reloads (`vocab_live.ex:440`, handlers) | SUGGESTION | Phase 2 |
| Word audio background work invisible to UI / no audio broadcast (`vocab_live.ex:608`, `word_audio.ex:352`) | SUGGESTION | Phase 3 |

## Requirements coverage

- **Prior crash/import requirement (preserve):** pagination (50/page), SQL
  aggregates, and bounded render payload must remain intact; Phase 1 search path
  must not reintroduce loading/rendering all rows with preloads.
- **Review requirement 1:** Unicode-aware search for Russian/Spanish/pinyin.
- **Review requirement 2:** URL/query-param state canonical on every reload path
  (Iron Law: canonicalize invalid params back to canonical URL).
- **Review requirement 3:** Backloaded audio jobs surfaced in UI and cleared live
  when generation completes.

---

## Phase 1 — Unicode-aware saved-word search `[ecto][test]`

- [x] **1.1 Add Unicode-aware search path to `list_saved_words_page/2`** `[ecto]` — implemented lightweight no-preload Elixir `String.downcase` scan for non-empty query, page rows loaded with preloads only
  - File: `lib/language_app/vocabulary.ex`
  - Keep the existing SQL count + limit/offset path unchanged when `query` is
    blank (`search == nil`).
  - When `search` is present, replace `filter_saved_search/3`'s SQL
    `lower(?) LIKE lower(?)` matching with an Elixir `String.downcase/1` pass:
    1. Build the same query as base (user id, status, tag scope) joined to
       `dictionary_entry` for the language filter; select only lightweight maps:
       `%{id: p.id, updated_at: p.updated_at, simplified: d.simplified, traditional: d.traditional, pinyin: d.pinyin, definitions: d.definitions}` ordered by `desc: p.updated_at, desc: p.id`.
       Do **not** preload `dictionary_entry`/`tags` on this scan.
    2. Filter in Elixir using the previous semantics: build haystack from
       `simplified`, `traditional`, `pinyin`, and formatted definitions (first 10
       senses, mirror `VocabComponents.format_definitions/2` behavior for string
       and `%{"en"/"pos"}` map senses), reject nil/`""`, join `" "`, downcase both
       haystack and query with `String.downcase/1`, then `String.contains?/2`.
    3. Compute `total = length(filtered)`, `total_pages`, and clamped `page`
       exactly as today.
    4. Slice the page's row ids, load only those `UserWordProgress` rows with
       `preload([:dictionary_entry, :tags])`, and reorder results to match the
       page's id order (e.g. index map by id).
  - Keep `filter_saved_search/3` reduced to the language join/filter (search no
    longer uses SQL `lower`/`LIKE`); remove now-unused pattern/`escape_like` call
    only if `escape_like` has no other callers (it is also used by
    `search_dictionary_entries/2` — keep it).
  - Update `list_saved_words_page/2` @doc to state search is Unicode
    case-insensitive.

- [x] **1.2 Add regression tests for non-ASCII case-insensitive search** `[test]` — vocabulary_test Cyrillic/Spanish/map-definition/pagination + vocab_live_test `/ru/vocab` search and reload
  - File: `test/language_app/vocabulary_test.exs`
    - In `describe` around `list_saved_words_page/2`, add a test that creates
      entries with lowercase Cyrillic (`"москва"`) and mixed-case Spanish
      (`"españa"`), marks them saved, and asserts:
      - `Vocabulary.list_saved_words_page(user.id, query: "Москва")` returns the
        Russian entry;
      - `query: "москва"` also returns it;
      - `query: "España"` / `"españa"` returns the Spanish entry;
      - total/pagination remains correct when search results span > 1 page
        (use `page_size: 1`);
      - ASCII `"APPLE"` test remains passing.
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - Add a LiveView search test for a Russian or Spanish entry using capitalized
      non-ASCII input (e.g. `/ru/vocab` or dictionary entry with `language_code`
      matching route) asserting the card renders and URL patches `?q=...`.

---

## Phase 2 — Canonicalize clamped page after event-driven reloads `[liveview][test]`

- [x] **2.1 Add `reload_vocab/1` wrapper and use it for event/info reloads** `[liveview]` — added `reload_vocab/1` + `vocab_canonical_params/1`/`vocab_canonical_path/1`; all 4 event/info reloads use it
  - File: `lib/language_app_web/live/vocab_live.ex`
  - Add helper that captures the currently assigned page, reloads, and canonicalizes
    when the page was clamped:
    ```elixir
    defp reload_vocab(socket) do
      requested_page = socket.assigns[:page] || 1
      socket = load_vocab(socket, page: requested_page)

      if socket.assigns.page == requested_page do
        socket
      else
        push_patch(socket, to: vocab_canonical_path(socket), replace: true)
      end
    end
    ```
    Extract `vocab_canonical_path(socket)` from the existing `handle_params/3`
    canonical map + `vocab_path/3` call so both paths build the same URL.
  - Replace direct `load_vocab(socket)` calls in:
    - `handle_info({:word_definitions_updated, _entry_ids}, socket)` (line ~108)
    - `handle_event("toggle_word_tag", ...)` (line ~216)
    - `handle_event("create_tag_for_word", ...)` (line ~258)
    - `handle_event("mark_word", ...)` (line ~373)
    with `reload_vocab(socket)` (including pipelines like
    `socket |> reload_vocab() |> put_flash(...)`).
  - Keep `handle_params/3` using `load_vocab(page: page)` plus its existing
    canonical comparison/push to avoid double patches.

- [x] **2.2 Add LiveView regression test for stale page URL after action** `[test]` — mark-known shrink and tag-toggle shrink canonicalization tests with reload verification
  - File: `test/language_app_web/live/vocab_live_test.exs`
  - In `describe "pagination"`:
    - Create exactly `page_size + 1` learning words (51 with default 50), live at
      `~p"/vocab?filter=learning&page=2"`; assert page 2 has one card.
    - Click `#mark-known-<that entry id>`; assert `assert_patch(view, ~p"/vocab?filter=learning")`
      (page param dropped, canonical URL), page info hidden/page 1 content shown,
      and reloading the canonical URL restores the same screen.
    - Also cover a tag-filter shrink: on `?tags=<id>&page=2` where page 2 has one
      tagged word, toggle that word's tag off and assert URL canonicalizes to
      `?tags=<id>` with page 1 state.

---

## Phase 3 — Surface audio generation jobs in vocabulary UI `[oban][liveview][test]`

- [x] **3.1 Broadcast audio completion from `GenerateWordAudioWorker`** `[oban]` — broadcasts `[updated.id]` on success only
  - File: `lib/language_app/content/workers/generate_word_audio_worker.ex`
  - Alias `LanguageApp.Content.WordLookup`.
  - In `perform/1`, on the `{:ok, updated}` branch from
    `WordAudio.ensure_entry_audio/2`, call `_ = WordLookup.broadcast_updated([updated.id])`
    before returning `{:ok, %{... skipped: false ...}}`.
  - Do not broadcast for the `skipped: true` branch.

- [x] **3.2 Add `WordAudio.pending_entry_ids/1` job-state helper** `[oban]` — queries pending states for worker, filters args in Elixir, returns MapSet
  - File: `lib/language_app/content/word_audio.ex`
  - Query `Oban.Job` for worker `GenerateWordAudioWorker` and states
    `["available", "scheduled", "retryable", "executing"]`, restricted to given
    entry ids; return `MapSet` of integer `dictionary_entry_id` args.
  - Implementation note: filter args in SQL with SQLite JSON extraction if
    verified available (`fragment("json_extract(?, '$.dictionary_entry_id')", j.args)`),
    or select args and filter in Elixir (bounded pending jobs) as fallback.
    Handle `entry_ids == []` → `MapSet.new()`.
  - Add `@doc`/`@spec`.

- [x] **3.3 Show pending audio indicator on eligible vocab cards** `[liveview]` — `pending_audio_entry_ids` assign + `audio_pending?` chip `#vocab-audio-loading-<id>`
  - Files: `lib/language_app_web/live/vocab_live.ex`,
    `lib/language_app_web/components/vocab_components.ex`
  - In `VocabLive.load_vocab/2`, collect page entry ids:
    ```elixir
    pending_audio_entry_ids =
      words
      |> Enum.map(& &1.dictionary_entry_id)
      |> WordAudio.pending_entry_ids()
    ```
    assign `:pending_audio_entry_ids` (default `MapSet.new()` in mount).
  - In template pass `audio_pending?={MapSet.member?(@pending_audio_entry_ids, progress.dictionary_entry_id)}`
    to `<.vocab_word_card>`.
  - In `vocab_word_card`, add `attr :audio_pending?, :boolean, default: false`;
    render a small status chip only when `@audio_pending?` (e.g. in card meta row
    or below word header) with `id={"vocab-audio-loading-#{@entry.id}"}`,
    `role="status"`, spinner `<.icon name="hero-arrow-path" class="... animate-spin" />`,
    text `gettext("Preparing audio…")`. Chip disappears when broadcast reloads
    page after worker writes `audio_url`.

- [x] **3.4 Tests for audio broadcast, pending helper, and UI chip** `[test]` — worker broadcast/no-skip broadcast, pending_entry_ids state transitions, LiveView chip render + live clear
  - File: `test/language_app/content/word_audio_test.exs`
    - In `GenerateWordAudioWorker` tests: subscribe `WordLookup.subscribe()`
      before a successful perform; assert `assert_receive {:word_definitions_updated, [entry.id]}`;
      for skipped branch assert no broadcast (`refute_receive ...`).
    - Add test for `WordAudio.pending_entry_ids/1`: enqueue
      `GenerateWordAudioWorker.enqueue(entry.id)`; assert MapSet contains id;
      update/complete job state (or perform) and assert pending set excludes it;
      unknown/empty ids return empty set.
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - Import a word whose audio is missing (existing import test setup already
      enqueues `GenerateWordAudioWorker`); assert
      `#vocab-audio-loading-<entry.id>` renders.
    - Simulate completion: update entry `audio_url` (or run worker with SpeechFake),
      mark job completed, call `WordLookup.broadcast_updated([entry.id])`, assert
      chip disappears.

---

## Phase 4 — Verification `[verify]`

- [x] **4.1 Focused tests** — `mix test test/language_app/vocabulary_test.exs test/language_app/content/word_audio_test.exs test/language_app_web/live/vocab_live_test.exs` passed: 102 tests, 0 failures.

- [x] **4.2 Full precommit** — `mix format && mix precommit` passed: 1752 tests, 0 failures (1 excluded); no cache_lock flake.

- [x] **4.3 Manual verification grep** — confirmed no `lower(?) LIKE lower(?)` remains in `vocabulary.ex`; worker broadcasts on success; all non-`handle_params` `load_vocab` calls go through `reload_vocab/1`; all three findings covered, none deferred.

---

## Risks / assumptions

1. **Search scan cost:** The Elixir search path scans matching user rows without
   preloads. For a 2k-5k word vocabulary this is small; if it becomes a bottleneck
   at much larger scale, follow-up can add a normalized `search_text` column
   migration. Keep the scan strictly lightweight (no preloads) and only preload
   the final page.
2. **Parity of definition formatting:** The search haystack must match prior
   `format_definitions(entry.definitions, 10)` behavior for both string lists and
   structured map definitions (`%{"en" => ..., "pos" => ...}`); add/extend tests
   with map definitions if existing fixtures allow.
3. **Oban JSON args matching:** Verify SQLite JSON1 functions are available in
   Exqlite; if not, fall back to selecting pending audio job args and filtering in
   Elixir. Either path is bounded by pending audio jobs (import cap 500 + unique
   24h).
4. **Extra broadcasts:** Audio completion broadcasts on the existing
   `"word_definitions"` topic; `ReaderLive` also subscribes and handles arbitrary
   updated entry ids already, so behavior remains compatible. No broadcast for
   skipped jobs avoids noise.
5. **No schema migration:** This plan deliberately avoids new columns/migrations;
   all changes stay in context, worker, LiveView, component, and tests.

## Deferred findings

None. All 3 review findings (1 WARNING, 2 SUGGESTION) are covered by Phases 1–3.
