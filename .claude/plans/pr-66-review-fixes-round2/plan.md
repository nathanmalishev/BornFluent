# PR #66 Review Fixes — Round 2 Implementation Plan

Source: read-only `/skill:phx-review` of the uncommitted round-1 worktree changes
(HEAD `c80abd02` + round-1 changes) against `.claude/plans/pr-66-review-fixes/plan.md`.
Depth: standard (PubSub isolation + LiveView static render + SQLite JSON query + tests).
Input type: **review findings** — findings are the research (Iron Law 7), no
research tracks spawned.
Split decision: single plan — all three findings touch the same
vocabulary/lookup event flow and share one verification phase.
Deferred findings: **none** — every review finding (1 BLOCKER, 2 SUGGESTIONS)
is mapped below.

## Traceability

| Finding | Source | Severity / category | Covered by |
|---|---|---|---|
| New `{:word_lookup_finished, _}` PubSub event on `"word_definitions"` crashes `ReaderLive` | Review finding 1, `word_lookup.ex:60`, `reader_live.ex:677` | BLOCKER · Functional Correctness | Phase 1 |
| Disconnected `/vocab` static render can flash "Definition unavailable" before connected mount enqueues lookup | Review finding 2, `vocab_live.ex:48-53,506-516` | SUGGESTION · LiveView Lifecycle | Phase 2 |
| `WordLookup.pending_entry_ids/1` loads all pending lookup job args globally | Review finding 3, `word_lookup.ex:76-90` | SUGGESTION · Performance & Scalability | Phase 3 |

## Requirements coverage

- **Iron Law — URL/query-param driven LiveView state:** no new resumable state;
  `edit_tags`/filters/page remain in `handle_params/3` and `push_patch/2`.
- **Iron Law — tests for every behavior change:** each phase adds regression
  tests that fail before its fix, including a mounted-reader crash regression and
  a static-render test.
- **Iron Law — default female voice for word audio:** no speech synthesis,
  voice selection, or clip regeneration changes.
- **Oban/Ecto:** pending states unchanged (`available`, `scheduled`, `retryable`,
  `executing`); SQLite JSON1 already verified in round-1 tests; no migration.

---

## Phase 1 — Isolate lookup-finished events from the definitions topic `[liveview][test]` `[DONE]`

- [x] **1.1 Move `{:word_lookup_finished, entry_ids}` to a dedicated PubSub topic** `[liveview]` — added `"word_lookup_status"` + `subscribe_lookup_status/0`; definitions topic unchanged
  - File: `lib/language_app/content/word_lookup.ex`
  - Add `@lookup_status_topic "word_lookup_status"`.
  - Add `subscribe_lookup_status/0` subscribing to `@lookup_status_topic`.
  - Change `broadcast_lookup_finished/1` to broadcast `{:word_lookup_finished, entry_ids}`
    on `@lookup_status_topic` instead of `@topic`.
  - Keep `subscribe/0` and `broadcast_updated/1` on `"word_definitions"` unchanged.
  - Do not modify `ReaderLive`; it must never receive lookup-status events.

- [x] **1.2 Subscribe `VocabLive` to lookup-status events** `[liveview]` — connected mount subscribes to both topics
  - File: `lib/language_app_web/live/vocab_live.ex`
  - In connected `mount/3`, subscribe to both `WordLookup.subscribe/0` and
    `WordLookup.subscribe_lookup_status/0`.
  - Keep the existing `handle_info({:word_lookup_finished, _entry_ids}, socket)`
    reload clause.

- [x] **1.3 Regression tests for topic isolation and reader survival** `[test]` — notifier topic updated, topic-isolation tests, mounted `ReaderLive` telemetry-survival test; 113 focused tests passed
  - File: `test/language_app/content/word_lookup_job_notifier_test.exs`
    - Subscribe with `WordLookup.subscribe_lookup_status/0` (and keep
      `WordLookup.subscribe/0` only to `refute_receive {:word_definitions_updated, _}`).
    - Existing stop/exception/discard/malformed cases pass with the new topic.
  - File: `test/language_app/content/word_lookup_test.exs`
    - Assert `WordLookup.broadcast_lookup_finished([id])` is received by a
      `subscribe_lookup_status/0` subscriber and is **not** received by a
      plain `subscribe/0` (`word_definitions`) subscriber.
  - File: `test/language_app_web/live/reader_live_test.exs`
    - Mount a published story reader (`basic_story/1` or existing reader test
      setup), emit a `[:oban, :job, :stop]` telemetry event with a
      `LookupWordDefinitionsWorker` job (e.g. `args: %{"entry_ids" => [entry.id]}`
      and unresolved result), then assert the LiveView is still alive/renders
      (e.g. `assert render(view)` / element still present). This test fails
      before Phase 1 because the broadcast on `"word_definitions"` crashes the
      reader process.

---

## Phase 2 — Avoid "Definition unavailable" flash on disconnected render `[liveview][test]` `[DONE]`

- [x] **2.1 Include lookup-eligible entries as pending when disconnected** `[liveview]` — disconnected render unions eligible missing entries; connected stays Oban-backed
  - File: `lib/language_app_web/live/vocab_live.ex`
  - In `load_vocab/2`, after computing Oban-pending definition entry ids:
    - when `connected?(socket)` is true, keep the current set;
    - when disconnected, union the ids of current-page words where
      `WordLookup.missing_definition?/1 and WordLookup.lookup_eligible?/1` so
      the static render shows the spinner for entries the connected mount is
      about to enqueue, while capped/unavailable entries (attempts >= 5) stay
      "Definition unavailable".
  - Do not change connected-render semantics: connected pending state remains
    strictly Oban-job-backed so completed-unresolved/discarded entries show
    unavailable.

- [x] **2.2 Tests for static render pending/unavailable states** `[test]` — plain `GET /vocab` proves eligible shows loading and capped shows unavailable; 38 vocab tests passed
  - File: `test/language_app_web/live/vocab_live_test.exs`
    - Add a test using a plain disconnected HTTP render
      (`conn |> log_in_user(user) |> get(~p"/vocab")`) with:
      - an eligible missing-definition saved word and no active job: assert
        response body contains `vocab-definition-loading-<id>` and does **not**
        contain `vocab-definition-unavailable-<id>`;
      - a capped missing-definition entry (`definition_lookup_attempts: 5`, no
        job): assert body contains `vocab-definition-unavailable-<id>` and not
        the loading id.
    - Verify existing connected tests still cover spinner → unavailable on
      unresolved/discarded completion.

---

## Phase 3 — Filter pending definition-lookup jobs by entry ids in the database `[ecto][test]` `[DONE]`

- [x] **3.1 Push requested-id filter into `WordLookup.pending_entry_ids/1` query** `[ecto]` — SQLite `json_each` predicate over `$.entry_ids` against integer JSON array; Elixir parser guard kept
  - File: `lib/language_app/content/word_lookup.ex`
  - In `pending_entry_ids/1`, build a JSON array string of the requested integer
    ids (e.g. `"[" <> Enum.map_join(ids, ",", &Integer.to_string/1) <> "]"`)
    and restrict the `Oban.Job` query with a SQLite JSON1 predicate:
    ```elixir
    where:
      j.worker == ^worker and j.state in @pending_job_states and
        fragment(
          "EXISTS (SELECT 1 FROM json_each(?, '$.entry_ids') je " <>
            "WHERE CAST(je.value AS INTEGER) IN " <>
            "(SELECT CAST(value AS INTEGER) FROM json_each(?)))",
          j.args,
          ^ids_json
        )
    ```
  - Keep the existing Elixir `pending_entry_ids_from_args/1` + `parse_id/1`
    membership guard after fetching so malformed/non-numeric entries are still
    rejected and result semantics remain exact.
  - Do not change `@pending_job_states`, `lookup_eligible?/1`, or worker args.

- [x] **3.2 Regression tests for DB filtering and both arg shapes** `[test]` — 60 unrelated jobs, integer/numeric-string ids, completed/malformed exclusions; 20 lookup tests passed
  - File: `test/language_app/content/word_lookup_test.exs`
    - Existing `pending_entry_ids/1` tests still pass (empty/none, int and
      numeric-string `entry_ids`, only requested ids, pending-state transitions).
    - Add a test with many unrelated pending `LookupWordDefinitionsWorker` jobs
      (e.g. 60 entries batched/individually) plus target jobs whose
      `entry_ids` mix integer and numeric-string ids; assert requesting one/two
      ids returns only those ids.
    - Add malformed/missing `entry_ids` job args and a completed/discarded job;
      assert they are excluded and no errors occur.

---

## Phase 4 — Verification `[test]` `[DONE]`

- [x] **4.1 Format and compile** — `mix format --check-formatted`, `mix compile --warnings-as-errors` passed
  - `mix format --check-formatted <changed files>`
  - `mix compile --warnings-as-errors`
- [x] **4.2 Focused tests** — 116 tests, 0 failures
  - `mix test test/language_app/content/word_lookup_test.exs test/language_app/content/word_lookup_job_notifier_test.exs test/language_app_web/live/reader_live_test.exs test/language_app_web/live/vocab_live_test.exs`
- [x] **4.3 Credo (if available) + full precommit** — `mix credo` unavailable (not a dependency); `mix precommit` passed: 1777 tests, 0 failures
  - Run `mix credo --strict` only if Credo is present in the project deps
    (it is not currently a dependency; record skip if unavailable).
  - `mix precommit`

---

## Risks / notes

- Dedicated topic means `VocabLive` must subscribe to both topics; forgetting
  `subscribe_lookup_status/0` services the spinner never clears on unresolved
  jobs — existing VocabLive unresolved/retryable/discard tests guard this.
- `json_each` requires SQLite JSON1 (confirmed available by round-1 tests);
  malformed/corrupt `j.args` JSON could still raise in SQLite, but Oban persists
  valid JSON.
- Static render will show spinner for a previously unresolved but still eligible
  entry until the connected render resolves actual pending state; this is the
  intended tradeoff to avoid showing "unavailable" during normal static render.
- PR review replies/resolution and git commit/push are out of scope for this plan.
