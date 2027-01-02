# PR #66 Review Fixes — Implementation Plan

Source: read-only `/skill:phx-pr-review` triage of
`https://github.com/nathanmalishev/BornFluent/pull/66` on branch `crash_import`
(HEAD `c80abd02`).
Depth: standard (Ecto query + Oban telemetry + LiveView + tests; no schema migration).
Input type: **review findings** — findings are the research (Iron Law 7), no
research tracks spawned.
Split decision: single plan — all findings affect the vocabulary page + its
word-audio/definition background work and share one verification phase.
Deferred findings: **none** — every triaged finding (3 unresolved inline threads
+ 1 actionable review-summary finding) is mapped below.

## Traceability

| Finding | Source | Severity / category | Covered by |
|---|---|---|---|
| Lookup eligibility shown as active lookup indefinitely | Thread `PRRT_kwDOWW0Hzs7LGa_J`, `vocab_components.ex:242` | Minor · Functional Correctness | Phase 1 |
| Skipped word-audio job does not refresh pending chip | Thread `PRRT_kwDOWW0Hzs7LHLsJ`, `word_audio_job_notifier.ex:33` | Minor · Functional Correctness | Phase 2 |
| Pending word-audio query loads all users' job args | Thread `PRRT_kwDOWW0Hzs7LHLsK`, `word_audio.ex:370` | Minor · Performance & Scalability | Phase 3 |
| Edited word + open tag editor disappear when tag update moves it to another page | Review summary 2027-01-01 12:10Z, `vocab_live.ex:201,241` | Minor · Functional Correctness | Phase 4 |

Already addressed in current HEAD (verified read-only, no task): Unicode-aware
saved-word search (`vocabulary.ex:1024-1110`) and canonical URL rewrite for
clamped event-driven reloads (`vocab_live.ex:397-408`).

## Requirements coverage

- **Iron Law — URL/query-param driven state:** `edit_tags` and `page` remain
  round-tripped through `handle_params/3`/`push_patch`; tag update preserves the
  open editor via canonical URL, never assigns-only state.
- **Iron Law — tests for every behavior change:** each phase has regression tests
  that fail before the fix, including LiveView URL/reload restoration.
- **Iron Law — default female voice for word audio:** no speech synthesis,
  voice selection, or clip regeneration changes.
- **Oban/Ecto:** notifier reads existing Oban telemetry; pending queries respect
  Oban job states (`available`, `scheduled`, `retryable`, `executing`); no
  migration.

---

## Phase 1 — Show definition lookup pending state only for active lookups `[ecto][oban][liveview][test]` `[DONE]`

- [x] **1.1 Add active definition-lookup query to `WordLookup`** `[ecto]` — added `pending_entry_ids/1` + `broadcast_lookup_finished/1`; mirrors audio pending states
  - File: `lib/language_app/content/word_lookup.ex`
  - Add `pending_entry_ids(entry_ids)` (mirroring `WordAudio.pending_entry_ids/1`)
    returning `MapSet` of requested entry ids that have an in-flight
    `LookupWordDefinitionsWorker` job in states `available`, `scheduled`,
    `retryable`, `executing`.
  - Query `Oban.Job` for `worker == ^inspect(LookupWordDefinitionsWorker)` and
    pending states, then match each job's `args["entry_ids"]` list (accept integer
    and numeric-string ids via a parser like `WordAudio.pending_entry_id/1`).
  - Keep `lookup_eligible?/1` unchanged — it remains scheduling/attempt eligibility.
  - Add `subscribe/0`, `broadcast_lookup_status_changed(entry_ids)`, and
    `broadcast_lookup_finished(entry_ids)` (or one status event name) on the
    existing `"word_definitions"` PubSub topic:
    - keep `{:word_definitions_updated, entry_ids}` unchanged;
    - add `{:word_lookup_finished, entry_ids}` for non-update outcomes.
  - Optionally add `lookup_pending?/2` helper if useful; component receives an
    explicit boolean from LiveView instead of querying.

- [x] **1.2 Add LookupWordDefinitionsWorker telemetry notifier** `[oban]` — new `WordLookupJobNotifier`, attached in `Application.start/2`
  - File: `lib/language_app/content/word_lookup_job_notifier.ex` (new module,
    mirror `WordAudioJobNotifier`; attach in `lib/language_app/application.ex`
    alongside the word-audio notifier).
  - Handle `[:oban, :job, :stop]` and `[:oban, :job, :exception]` for
    `LookupWordDefinitionsWorker`.
  - Parse `args["entry_ids"]` (list of integer/numeric-string ids, ignore
    malformed/missing) and broadcast `{:word_lookup_finished, entry_ids}` through
    `WordLookup` — even when the result had `updated_ids: []` / unresolved ids or
    the job failed/discarded. Do **not** re-broadcast `:updated` here; existing
    `fill_entries/2` keeps broadcasting definition updates.

- [x] **1.3 Wire pending/unavailable definition state in VocabLive + card** `[liveview]` — pending = missing definition AND active Oban job; card shows unavailable state
  - Files: `lib/language_app_web/live/vocab_live.ex`,
    `lib/language_app_web/components/vocab_components.ex`
  - In `load_vocab/2`, compute:
    - `pending_definition_entry_ids = words |> Enum.map(& &1.dictionary_entry_id) |> WordLookup.pending_entry_ids()`
    - `pending_definitions_count = Enum.count(words, &MapSet.member?(pending_definition_entry_ids, &1.dictionary_entry_id))`
  - Replace the `lookup_eligible?/1` banner count with the pending count.
  - In `VocabLive` mount/connected subscription, already subscribes via
    `WordLookup.subscribe()`; add `handle_info({:word_lookup_finished, _entry_ids}, socket)`
    → `{:noreply, reload_vocab(socket)}` (reload refreshes actual Oban pending state:
    retryable still pending, discarded/unresolved no longer pending).
  - Change `vocab_word_card` to take `definition_pending?` assign (attr boolean
    default false) instead of calling `WordLookup.lookup_eligible?/1` internally;
    pass
    `definition_pending?={MapSet.member?(@pending_definition_entry_ids, progress.dictionary_entry_id)}`.
  - Card render states:
    - `definition_pending?` true → existing spinner + `"Looking up definition…"` with
      `id={"vocab-definition-loading-#{entry.id}"}`;
    - not pending and `WordLookup.missing_definition?(entry)` → muted unavailable
      state (e.g. `id={"vocab-definition-unavailable-#{entry.id}"}`, text
      `"Definition unavailable"`);
    - otherwise → existing formatted definitions.
  - Keep banner/card DOM ids used by existing tests (`#vocab-definitions-loading-banner`,
    `#vocab-definition-loading-<id>`).

- [x] **1.4 Tests for definition pending lifecycle** `[test]` — WordLookup query states, notifier telemetry, VocabLive unresolved/retryable/discard lifecycle
  - File: `test/language_app/content/word_lookup_test.exs`
    - `pending_entry_ids/1`: empty/none, enqueued job matches int and numeric-string
      `entry_ids`, only requested ids returned, transitions across pending states
      (`available`/`retryable`/`executing`) vs `completed`/`discarded`.
  - File: `test/language_app/content/word_lookup_job_notifier_test.exs` (new)
    - broadcasts `{:word_lookup_finished, ids}` on stop (including unresolved
      `{:ok, %{updated_ids: [], unresolved_ids: [...]}}`), stop success, and
      exception/discard; ignores unrelated workers/malformed args; does not emit
      `:updated`.
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - entry with missing definition + pending Oban job shows spinner and banner;
    - job completes with unresolved result (no definitions) → telemetry stop
      triggers reload → spinner/banner gone, card shows unavailable state (not
      indefinite "Looking up");
    - retryable failure keeps spinner/banner; discarded clears it and shows
      unavailable;
    - existing successful-definition-broadcast test still passes.

---

## Phase 2 — Refresh pending audio chip when a word-audio job completes as skipped `[oban][liveview][test]` `[DONE]`

- [x] **2.1 Add word-audio pending-status PubSub channel** `[oban]` — `"word_audio"` topic, skipped job broadcasts pending change only
  - Files: `lib/language_app/content/word_audio.ex`,
    `lib/language_app/content/word_audio_job_notifier.ex`
  - Add `@pubsub LanguageApp.PubSub` + topic constant in `WordAudio`, with
    `subscribe/0` and `broadcast_pending_changed(entry_ids)` broadcasting
    `{:word_audio_pending_changed, entry_ids}`.
  - In `WordAudioJobNotifier.handle_event/4`, when `skipped?(meta)` is true, still
    parse the entry id and call `WordAudio.broadcast_pending_changed([entry_id])`
    instead of `WordLookup.broadcast_updated/1`. Non-skipped outcomes keep the
    existing definition-update broadcast (which already triggers reload).
  - Do not touch `GenerateWordAudioWorker` synthesis or voice options.

- [x] **2.2 Subscribe and reload in VocabLive** `[liveview]` — subscribes in connected mount; reloads on pending change
  - File: `lib/language_app_web/live/vocab_live.ex`
  - In connected mount, call `WordAudio.subscribe()`.
  - Add `handle_info({:word_audio_pending_changed, _entry_ids}, socket)` →
    `{:noreply, reload_vocab(socket)}` so the pending chip clears when the job
    finishes skipped.

- [x] **2.3 Tests for skipped completion refresh** `[test]` — notifier + LiveView skipped completion tests
  - File: `test/language_app/content/word_audio_job_notifier_test.exs`
    - skipped stop event broadcasts `{:word_audio_pending_changed, [id]}` and does
      **not** broadcast `{:word_definitions_updated, _}`;
    - non-skipped behavior unchanged.
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - pending audio chip shown; job state becomes `completed`; emit skipped
      telemetry stop → chip disappears without a definitions-update event.
    - existing discarded/retryable tests still pass.

---

## Phase 3 — Restrict pending word-audio job query by entry ids in the database `[ecto][test]` `[DONE]`

- [x] **3.1 Push requested-id filter into the Oban query** `[ecto]` — SQLite `json_extract` CAST filter plus Elixir guard; JSON1 confirmed working
  - File: `lib/language_app/content/word_audio.ex`
  - In `pending_entry_ids/1`, add a SQL restriction before selecting/loading
    `j.args` so only jobs whose `args["dictionary_entry_id"]` matches a requested
    id are returned, e.g.:
    ```elixir
    where(
      j,
      fragment(
        "CAST(json_extract(?, '$.dictionary_entry_id') AS INTEGER)",
        j.args
      ) in ^ids
    )
    ```
  - Keep the Elixir `pending_entry_id/1` normalization + `entry_id in ids`
    membership guard after fetching to preserve exact semantics for integer and
    numeric-string args and reject malformed values.
  - Do not alter `@pending_job_states` semantics or `GenerateWordAudioWorker`.

- [x] **3.2 Regression tests for DB filtering and both arg shapes** `[test]` — many unrelated jobs, integer/numeric-string args, non-pending/malformed excluded
  - File: `test/language_app/content/word_audio_test.exs`
    - existing `pending_entry_ids/1` test still passes;
    - insert pending word-audio jobs via `Repo.insert!` (or enqueue) with
      `args["dictionary_entry_id"]` as integer and as numeric string `"<id>"` for
      two different entries; assert requesting one id returns only that id and
      that the query does not return other users'/entries' jobs (use
      `Ecto.Query`/telemetry `Repo` log or `ExUnit.CaptureLog`? Prefer asserting
      result correctness plus an explicit query-count/selected-args test via a
      helper or `Repo.query` inspection is brittle — at minimum include a test
      with many unrelated pending jobs asserting only requested ids are returned,
      and verify SQL filter by asserting a malformed/string job still matches
      its id).
    - Include a non-pending state job excluded, and an id not present returns empty.

---

## Phase 4 — Keep edited word and open tag editor visible after tag mutations `[liveview][test]` `[DONE]`

- [x] **4.1 Compute edited word's page under active filters** `[ecto]` — `saved_word_page_for_entry/3` shares search/filter helpers
  - File: `lib/language_app/vocabulary.ex`
  - Add a query helper (e.g. `saved_word_page_for_entry(user_id, entry_id, opts)`)
    that reuses the same base filters as `list_saved_words_page/2` (status,
    language, tags/tag_match, query search) and ordering
    (`desc: p.updated_at, desc: p.id`), returning the 1-based page number for the
    entry if it still matches, or `nil` if it no longer matches / not found.
  - Respect `page_size` (default `default_saved_words_page_size/0`); for search
    queries reuse the Unicode-aware match logic so page calculation agrees with
    `list_saved_words_page/2`.

- [x] **4.2 Patch to the word's page preserving `edit_tags` in both tag handlers** `[liveview]` — `reload_vocab_for_entry/2`; only when editor open for that entry
  - File: `lib/language_app_web/live/vocab_live.ex`
  - Add helper e.g. `reload_vocab_for_entry(socket, entry_id)`:
    - if `saved_word_page_for_entry` returns a page: `push_vocab(socket, %{page: page, edit_tags_entry_id: entry_id})`
      (URL-driven, canonical via `handle_params/3`, preserves open tag editor);
    - if `nil`: keep existing behavior (`reload_vocab(socket)`, clear/open state as
      appropriate — do not force `edit_tags` for a word that no longer matches).
  - Use it in `toggle_word_tag` success and `create_tag_for_word` success after the
    mutation, so the first toggle/add no longer loses the word/editor when
    `updated_at` moves it to another page.
  - Ensure `toggle_word_tag` still works when no editor is open (page stays/patches
    to word's page only when `edit_tags_entry_id` is set? Check: preserving
    visibility of the edited word when editor open; for plain toggle without
    editor, keep current page behavior unless the word's page matters. Scope:
    only preserve `edit_tags` + page when editor is open for that entry; otherwise
    use existing `reload_vocab/1` to avoid surprising pagination jumps).
  - No JS/localStorage state; everything remains in query params (`page`, `edit_tags`).

- [x] **4.3 Tests for tag mutation page/editor preservation** `[test]` — toggle/create move page 2 -> page 1 with reload restoration; filtered-out keeping existing behavior
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - create >50 saved words in the language, ensure a target entry is on page 2
      (`desc updated_at`) and open `/vocab?page=2&edit_tags=<id>`;
    - `toggle_word_tag` on that entry (which touches `updated_at` and would move it
      to page 1): assert URL patches to `page=1` (or canonical without page) with
      `edit_tags=<id>`, the card is visible (`#vocab-word-<id>`), and the tag editor
      remains open (`#vocab-tag-editor-...` / existing editor DOM id); reloading the
      patched URL restores the same state;
    - `create_tag_for_word` similarly preserves visibility/editor;
    - word that no longer matches active filters after tag change keeps existing
      behavior (not forced into page).
  - File: `test/language_app/vocabulary_test.exs`
    - `saved_word_page_for_entry/3` returns correct page for ordered entries,
      returns `nil` when filtered out or missing.

---

## Phase 5 — Verification `[test]` `[DONE]`

- [x] **5.1 Format and compile** — `mix format --check-formatted`, `mix compile --warnings-as-errors` passed
  - `mix format --check-formatted`
  - `mix compile --warnings-as-errors`
- [x] **5.2 Focused tests** — 135 tests, 0 failures
  - `mix test test/language_app/content/word_lookup_test.exs test/language_app/content/word_lookup_job_notifier_test.exs test/language_app/content/word_audio_job_notifier_test.exs test/language_app/content/word_audio_test.exs test/language_app/vocabulary_test.exs test/language_app_web/live/vocab_live_test.exs`
- [x] **5.3 Credo + full precommit** — `mix credo` unavailable (not a dependency); `mix precommit` passed: 1771 tests, 0 failures
  - `mix credo --strict`
  - `mix precommit`

---

## Risks / notes

- SQLite `json_extract` requires JSON1 support; if unavailable in the test
  environment, replace with an equivalent Ecto `fragment`/normalized query and
  document the fallback in `scratchpad.md`.
- `saved_word_page_for_entry` must mirror `list_saved_words_page/2` filters
  exactly (including search) or the editor could patch to a page where the word
  is absent; add tests for filtered and search cases.
- Word-audio skipped refresh must not regress definition broadcasts; dedicated
  PubSub event keeps them separate.
- PR review replies/resolution and git commit/push are out of scope for this plan;
  handle them separately via `/skill:phx-pr-review` gates.
