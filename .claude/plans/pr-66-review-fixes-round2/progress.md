# Progress — PR #66 Review Fixes Round 2

## Phase 1 — Isolate lookup-finished events from the definitions topic [DONE]

- Started: 1.1 dedicated lookup status topic in WordLookup
- Completed 1.1: `WordLookup` adds `@lookup_status_topic "word_lookup_status"`, `subscribe_lookup_status/0`; `broadcast_lookup_finished/1` publishes only on status topic.
- Completed 1.2: `VocabLive` connected mount subscribes to `WordLookup.subscribe_lookup_status/0`.
- Completed 1.3: notifier tests use status subscription; topic-isolation tests added; `ReaderLive` mounted-view telemetry survival regression test added. Focused 113 tests, 0 failures.

## Phase 2 — Avoid "Definition unavailable" flash on disconnected render [DONE]

- Completed 2.1: `VocabLive.load_vocab/2` unions `lookup_eligible?` missing entries into pending ids only when `not connected?(socket)`.
- Completed 2.2: plain `GET /vocab` static render test asserts eligible shows loading and capped (attempts 5) shows unavailable. VocabLive 38 tests, 0 failures.

## Phase 3 — Filter pending definition-lookup jobs by entry ids in the database [DONE]

- Completed 3.1: `WordLookup.pending_entry_ids/1` restricts Oban jobs via SQLite `json_each(j.args, '$.entry_ids')` matched against JSON array of requested ids; Elixir parser guard retained.
- Completed 3.2: tests with 60 unrelated pending jobs, integer/numeric-string entry ids, state transition exclusion, malformed/missing args. word_lookup_test 20 tests, 0 failures.

## Phase 4 — Verification [DONE]

- `mix format --check-formatted` on changed files passed.
- `mix compile --warnings-as-errors` passed.
- Focused tests: 116 tests, 0 failures.
- `mix credo --strict` unavailable (credo not in project deps).
- `mix precommit` passed: 1777 tests, 0 failures (1 excluded).
