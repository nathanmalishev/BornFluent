# Progress — PR #66 Review Fixes

## Phase 1 — Show definition lookup pending state only for active lookups [DONE]

- Started: 1.1 active definition-lookup query in WordLookup
- Completed 1.1: `WordLookup.pending_entry_ids/1` + `broadcast_lookup_finished/1`; `lookup_eligible?/1` unchanged.
- Completed 1.2: `WordLookupJobNotifier` on Oban stop/exception telemetry, attached in `Application.start/2`.
- Completed 1.3: VocabLive computes pending definition ids (missing definition + active job) and count; card takes explicit `definition_pending?` and renders "Definition unavailable" when not pending and still missing.
- Completed 1.4: word_lookup_test pending states; new word_lookup_job_notifier_test; VocabLive unresolved/retryable/discard lifecycle tests. Verified `mix test` focused: 53 tests, 0 failures.

## Phase 2 — Refresh pending audio chip when a word-audio job completes as skipped [DONE]

- Completed 2.1: `WordAudio.subscribe/0` + `broadcast_pending_changed/1` on `"word_audio"`; skipped notifier broadcasts pending change only.
- Completed 2.2: VocabLive subscribes in connected mount and reloads on `{:word_audio_pending_changed, _}`.
- Completed 2.3: notifier skipped test + LiveView skipped-completion test. Verified focused: 39 tests, 0 failures.

## Phase 3 — Restrict pending word-audio job query by entry ids in the database [DONE]

- Completed 3.1: added SQLite `CAST(json_extract(j.args, '$.dictionary_entry_id') AS INTEGER) in ^ids` filter; kept Elixir parser guard. JSON1 confirmed available in test DB.
- Completed 3.2: word_audio_test DB-filter tests with 60 unrelated jobs, integer/numeric-string args, completed/malformed exclusions. Verified: 13 tests, 0 failures.

## Phase 4 — Keep edited word and open tag editor visible after tag mutations [DONE]

- Completed 4.1: `Vocabulary.saved_word_page_for_entry/3` sharing filters/search with `list_saved_words_page/2`.
- Completed 4.2: `VocabLive.reload_vocab_for_entry/2` patches page + `edit_tags` when editor open for entry; falls back to `reload_vocab/1` otherwise; used by both tag handlers.
- Completed 4.3: vocabulary_test page calculation; VocabLive tests for toggle/create tag moving page 2 -> page 1 with editor open and URL reload restoration. Verified: 99 tests, 0 failures.

## Phase 5 — Verification [DONE]

- `mix format --check-formatted <changed files>` passed.
- `mix compile --warnings-as-errors` passed.
- Focused tests: 135 tests, 0 failures.
- `mix credo --strict` not available (credo not in project deps); skipped.
- `mix precommit` passed: 1771 tests, 0 failures (1 excluded).
