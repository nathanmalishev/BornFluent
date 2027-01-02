# Progress — Vocab Import Review Fixes

## Phase 1 — Unicode-aware saved-word search

- [P1-T1] Started: 1.1 Add Unicode-aware search path to `list_saved_words_page/2`
- [P1-T1] Completed: lightweight Elixir `String.downcase` scan when `query` present; SQL path unchanged for blank query. Verified `mix compile --warnings-as-errors`, `mix format`, `mix test test/language_app/vocabulary_test.exs test/language_app_web/live/vocab_live_test.exs` (88 tests, 0 failures).
- [P1-T2] Started: 1.2 Add regression tests for non-ASCII case-insensitive search
- [P1-T2] Completed: Cyrillic/Spanish + structured-map definition + pagination search tests in vocabulary_test; LiveView `/ru/vocab` search + reload test in vocab_live_test. Same verification run passed 88 tests, 0 failures.

## Phase 2 — Canonicalize clamped page after event-driven reloads

- [P2-T1] Started: 2.1 Add `reload_vocab/1` wrapper and use it for event/info reloads
- [P2-T1] Completed: extracted `vocab_canonical_params/1` + `vocab_canonical_path/1`, added `reload_vocab/1`, replaced all 4 direct `load_vocab` calls outside `handle_params`. Verified `mix compile --warnings-as-errors`, `mix format`, `mix test test/language_app_web/live/vocab_live_test.exs` (29 tests, 0 failures).
- [P2-T2] Started: 2.2 Add LiveView regression test for stale page URL after action
- [P2-T2] Completed: 51-word fresh-user mark-known shrink test (asserts exact canonical URL `/vocab?filter=learning` + reload) and tag-toggle shrink test (asserts `tags` retained, `page` dropped, reload state). Same verification passed 29 tests.

## Phase 3 — Surface audio generation jobs in vocabulary UI

- [P3-T1] Started: 3.1 Broadcast audio completion from `GenerateWordAudioWorker`
- [P3-T1] Completed: aliased `WordLookup`, broadcast `[updated.id]` on success branch only.
- [P3-T2] Started: 3.2 Add `WordAudio.pending_entry_ids/1` job-state helper
- [P3-T2] Completed: Oban.Job query for worker + pending states, args filtered in Elixir into MapSet (empty/non-matching -> empty set).
- [P3-T3] Started: 3.3 Show pending audio indicator on eligible vocab cards
- [P3-T3] Completed: `load_vocab` assigns `pending_audio_entry_ids`, card receives `audio_pending?` and renders `#vocab-audio-loading-<entry_id>` status chip with spinner.
- [P3-T4] Started: 3.4 Tests for audio broadcast, pending helper, and UI chip
- [P3-T4] Completed: word_audio_test broadcast/no-broadcast and pending state tests; vocab_live_test chip appears and clears after completion broadcast. Verified `mix compile --warnings-as-errors`, `mix format`, `mix test test/language_app/content/word_audio_test.exs test/language_app_web/live/vocab_live_test.exs` (40 tests, 0 failures), then vocab_live_test alone 30 tests after new test.

## Phase 4 — Verification

- [P4-T1] Focused suites passed: `mix test test/language_app/vocabulary_test.exs test/language_app/content/word_audio_test.exs test/language_app_web/live/vocab_live_test.exs` -> 102 tests, 0 failures.
- [P4-T2] `mix format && mix precommit` passed -> 1752 tests, 0 failures (1 excluded); no flake rerun needed.
- [P4-T3] Grep checks passed: no SQL `lower(?) LIKE lower(?)` in vocabulary.ex; worker broadcasts `WordLookup.broadcast_updated([updated.id])` on success; only `handle_params` calls `load_vocab` directly, all event/info paths use `reload_vocab/1`; all 3 findings covered, 0 deferred.
