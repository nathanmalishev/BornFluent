# Listening Game Review Fixes Plan

## Goal

Address both findings from the `/skill:phx-review` review of the listening game: (1) prevent stale async grading results from being applied to a different question/HSK level and make task exits safe, and (2) make `available_counts/0` aggregate in SQL instead of hydrating every sentence row.

## Depth / routing

Depth: quick/standard (2 small tasks, no schema/UI changes). Single plan.

## Requirements coverage from review

- WARNING: stale async grading identity omits HSK level/question identity; exit handling has no key → **P1-T1**
- SUGGESTION: `available_counts/0` loads every sentence's text to count → **P1-T2**

No findings deferred.

## Decisions

1. **Async grading identity**: define one helper returning the full identity for the pending question:
   `{:grading, level, seed, q, current.question_key, answer}` (or equivalent tuple). Use it in `maybe_start_grading/1`, `current_grading_key?/2`, and result/error handling so a result is applied only when the URL still represents the same level + session + question + submitted answer.
2. **Exit handling**: LiveView's async ref pruning already drops messages from replaced tasks (`deps/phoenix_live_view/lib/phoenix_live_view/async.ex:328-339,416-422`), but `handle_async(:grade_answer, {:exit, _reason}, socket)` currently mutates whichever `grading_key` is assigned. Keep exit handling tied to the active `grading_key`/pending state and only show a retryable failure when the socket is still pending for that key. Do not invent a new persistence mechanism.
3. **Counts query**: `ListeningRounds.available_counts/0` should filter blank content and `group_by: story.hsk_level` with `select: {story.hsk_level, count(s.id)}` in SQL, then build a map with 1..9 defaults. Preserve the current definition of "usable" (published, non-custom, non-empty trimmed `zh_text` and `en_text`). No change to `list_rounds/1`.
4. No changes to URL params (`level`, `seed`, `q`, `a`, `s`, `r`), canonicalization, grading prompt, DeepSeek client contract, or UI markup.

## Phase 1 — Review fixes `[liveview]`

- [x] **P1-T1 Strengthen async grading key and exit handling, with stale-result regression tests** — key `{:grading, level, seed, q, question_key, answer}`, guarded exit, stale cross-level + active-exit tests
  - Files: `lib/language_app_web/live/listening_game_live.ex`, `test/language_app_web/live/listening_game_live_test.exs`, optionally `test/support/blocking_grade_adapter.ex`
  - Add a single `grading_key(socket)` helper that returns `{:grading, level, seed, q, question_key, answer}` for a pending question (nil otherwise). Use it in `maybe_start_grading/1`, `current_grading_key?/2`, result/error `handle_async` clauses, and keep `grading_key` assign in sync.
  - Update `handle_async(:grade_answer, {:exit, _reason}, socket)` so it only records `:grade_failed` and clears `grading_key` when `socket.assigns.pending?` and `socket.assigns.grading_key != nil`; otherwise leave socket unchanged. Ensure a stale task exit cannot overwrite a newer grading key/error.
  - Add regression tests in `listening_game_live_test.exs`:
    - Pending grading on HSK level 1 with seed/q/answer, then `render_patch` to a pending URL on HSK level 2 with the same seed/q/answer while the old task is blocked; release the old task and assert its score is not applied to the level-2 question (pending remains / only the level-2 task result can add `s`). Use the existing blocking adapter pattern and `render_async`/assertions without `Process.sleep`.
    - Stale result after navigating away still ignored (existing test continues to pass with the expanded key).
    - Current task exit/error is still shown as retryable `#listen-grade-error` (e.g., blocker adapter exits/raises or returns `{:error, reason}`), proving exit handling still works for the active task.
  - Verify: `mix format --check-formatted lib/language_app_web/live/listening_game_live.ex test/language_app_web/live/listening_game_live_test.exs`, `mix compile --warnings-as-errors`, `mix test test/language_app_web/live/listening_game_live_test.exs`.

- [x] **P1-T2 Aggregate `available_counts/0` in SQL** — grouped SQL count with TRIM filtering, 1..9 defaults, whitespace tests
  - Files: `lib/language_app/library/listening_rounds.ex`, `test/language_app/library/listening_rounds_test.exs`
  - Replace the all-rows `select: {hsk_level, zh_text, en_text}` + Elixir filter/frequencies with a grouped query: filter published non-custom stories, non-empty trimmed `zh_text`/`en_text` (SQL `fragment("trim(coalesce(?, '')) != ''", ...)` or equivalent preserving whitespace semantics), `group_by: story.hsk_level`, `select: {story.hsk_level, count(s.id)}`. Build the 1..9 map with 0 defaults.
  - Keep existing behavior for blank/draft/custom exclusions; add/adjust unit test coverage for trimmed blank values (including whitespace-only text) and all nine level keys.
  - Verify: `mix format --check-formatted lib/language_app/library/listening_rounds.ex test/language_app/library/listening_rounds_test.exs`, `mix compile --warnings-as-errors`, `mix test test/language_app/library/listening_rounds_test.exs`.

## Phase 2 — Final verification `[liveview]`

- [x] **P2-T1 Run focused suites and full verification** — done: format, compile, focused tests, `mix precommit`
  - Run:
    - `mix format --check-formatted`
    - `mix test test/language_app/library/listening_rounds_test.exs test/language_app/content/listening_grader_test.exs test/language_app_web/live/listening_game_live_test.exs test/language_app_web/hook_lifecycle_test.exs test/language_app_web/live/vocab_live_test.exs`
    - `mix precommit`

## Iron Law / risk checks

- **URL-driven state**: unchanged; grading still derives from `handle_params/3` params and `push_patch/2`.
- **Tests with behavior change**: stale-level/question regression test must fail before the key fix and pass after; counts tests cover SQL aggregation behavior.
- **Prompt-injection/content safety**: unchanged; no prompt/client/grader changes.
- **Audio**: unchanged.
- **No migration/Oban/auth changes**.

## Presentation / next step

Plan ready for `/skill:phx-work .claude/plans/listening-game-review-fixes/plan.md` (prefer a fresh session). No implementation has started.
