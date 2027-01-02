# Ship report — custom-story-word-list

- PR: [#69](https://github.com/nathanmalishev/BornFluent/pull/69)
- Branch: `custom_story_fix` (base `main`)
- Head SHA: `05583816895e53591df980a40d2c4597934b04a667bfb83e988e99306fe8c32f`
- Status: Round 1 review findings fixed in `478fd4d3`; all checks green on that head; unresolved threads: 0.

## What changed
- Added `custom_story_requests.tag_ids` migration/schema and strict/owned tag selection across context, web wizard (known words and custom word list, URL-resumable) and mobile API (`tagIds`/`tag_ids`).
- Custom word-list stories now treat selected/tagged words as the primary mandate across zh/es/ru prompts; generate 3 candidates and rank by selected-word coverage with a zero-coverage rescue retry; reports target-word validation stats.
- Custom stories no longer fail on above-level, unlevelled or unknown/hard vocabulary: relaxed level limits, relaxed unknown fallback, custom characters allowed, soft-level verifier policy with score floor, relaxed verification revalidation.
- Transient LLM generation errors retry through Oban and are only marked failed/refunded on the final attempt.
- Hardened learner word prompt data, tag ID bounds/validation, ownership guards, and `status != "new"` consistency.
- Updated README/MOBILE_API docs and comprehensive regression tests.

## Local review cycles
- Elixir reviewer: 12 findings; fixed rescue attempt budget/reporting, dead `:relax_level` in `generate_text`, verifier score floor, strict tag_ids validation, status-new alignment, empty-pool validation, docs, tests.
- Testing reviewer: 2 critical + warnings; fixed vacuous above-level test (HSK5 邻居 with strict-fail proof), added word_list+tag merge coverage, stronger best-of-N 1-of-2 vs 2-of-2, rescue retry test, ru/es prompt/stat tests, LiveView clearing/invalid-id/hidden-picker tests, deleted-tag fallback, malformed tag tests, retry attempt 2/no-failed-draft/refund assertions, tagged-word ordering test.
- Security reviewer: 6 findings; fixed prompt injection via JSON-delimited bounded learner word data + untrusted-data rules, verifier category allow-list, tag count/ID bounds, mobile malformed binary tagIds validation, tag_options ownership guard, LiveView safe URL encoding.

## Verification
- `mix precommit` passed: compile --warnings-as-errors, format, full suite **1800 tests, 0 failures (1 excluded)**.
- PR round 1 (CodeRabbit): 9 findings (all triage=real), fixed in `478fd4d3`, replied to and resolved; Tests and Format/compile/assets checks pass on `478fd4d3`; `CodeRabbit` check passing/skipping after review settled. Round 2 follow-ups only requested confirmation of tests/precommit, posted top-level confirmation comment; no unresolved threads or new code findings.
- Local `mix precommit` on `478fd4d3`: **1806 tests, 0 failures (1 excluded)**.
