# Test Review: custom-story-fix uncommitted diff

## Summary
Tests cover the happy paths of the new requirements, but requirement (3)
(never fail on above-level/hard words) has no real regression test, the
word_list + tag merge path has zero coverage, and the best-of-N test only
distinguishes 0-vs-1 coverage with one target word.

## Iron Law Violations
None. All DB tests use DataCase/ConnCase with sandbox; `async: false` in
`custom_story_workers_test.exs` / `custom_stories_test.exs` / live / controller
tests is justified by `Application.put_env` and global fake servers; prompts and
verifier tests are pure and `async: true`. No `Process.sleep`, no internal
mocks, no Mox.

## Issues Found

### Critical

- [ ] **Vacuous above-level regression test (requirement 3).**
  `test/language_app/content/custom_story_workers_test.exs:790-822`
  ("relaxes HSK level checks ... with hard/above-level selected words") uses
  `咖啡`, which `test/support/content_fixtures.ex:220` defines as HSK 3, against
  `hsk_level: 1`. The validator's default tolerance is
  `@default_max_out_of_level_tokens 5` / `@default_max_level_delta 2`
  (`lib/language_app/content/validator.ex:63-64`, applied at
  `validator.ex:244-259`). `3 - 1 = 2 <= delta 2` and one occurrence `<= 5`, so
  strict validation already accepts the story: I ran
  `Validator.validate(story_with_coffee, 1, index, [])` and got
  `valid?: true, errors: []`. The test passes even if `relax_level` /
  `maybe_relaxed_draft` (`lib/language_app/content/pipeline.ex:1053-1076`) is
  removed entirely. Fix: use a word that truly exceeds tolerance (fixture
  `邻居` HSK 5 at level 1, or >5 occurrences of `咖啡`) and assert the story
  succeeds; also assert `Validator.validate(..., [])` on that story is
  `valid?: false` so the test fails if relaxation regresses. Verified with
  `邻居`: strict gives `[:out_of_level]`, relaxed gives `valid?: true`.
- [ ] **`word_list` + `tag_ids` merge path has zero test coverage
  (requirements 1 and 4).**
  `lib/language_app/content/workers/generate_story_worker.ex:282-305` merges
  `request.word_list ++ tagged_words`, and `request.ex` moduledoc +
  `docs/MOBILE_API.md` promise this behaviour. Every test using a populated
  `tag_ids` (`custom_story_workers_test.exs:744-788`,
  `custom_stories_test.exs:919-976`, live test `:419-488`, mobile controller
  test `:369-401`) uses `kind: "known_words"`. The only mobile `word_list` +
  `tagIds` tests (`custom_story_controller_test.exs:403-443`) assert rejection
  only. Add a worker test: `kind: "word_list"` with `word_list: "咖啡"` and a
  tag containing `猫` -> `target_words` contains both, `target_word_mode:
  :primary`, and the prompt target includes merged words.

### Warnings

- [ ] **Best-of-N test does not prove "highest coverage" (requirement 2).**
  `test/language_app/content/custom_story_workers_test.exs:696-742` uses one
  target word (`咖啡`) and candidates with coverage `[0, 1, 0]`, so it only
  proves "pick a candidate that has some coverage" versus blindly using
  position 1 or 3; an implementation choosing any candidate with
  `present > 0` would pass. It also does not cover: two partial candidates
  (e.g. `["咖啡","学校"]`, one candidate uses 1, another uses 2), tie-break,
  invalid candidates being discarded while a valid one survives
  (`pipeline.ex:1483-1497`), or the zero-coverage rescue retry
  (`pipeline.ex:1533-1558`, which issues an extra DeepSeek call with rescue
  feedback and is completely untested). Add candidates with 1-of-2 vs 2-of-2
  coverage, one candidate that fails validation, and one all-zero case
  asserting the rescue call/feedback.
- [ ] **Missing `target_word_mode: :primary` assertions (requirement 1).**
  Only `custom_story_workers_test.exs:740` asserts `target_word_mode ==
  :primary`. The main word_list worker test (`:125-175`) and the
  category/tag worker test (`:744-788`) do not. If `target_word_mode` were
  dropped for tag-scoped or default word_list requests, those tests still pass.
- [ ] **No tests for the new Russian/Spanish branches.**
  `lib/language_app/content/prompts/russian.ex:94-...` and
  `prompts/spanish.ex` gained `target_word_mode: :primary` prompt branches;
  `validator/russian.ex:475-505` and `validator/spanish.ex:509-515` gained
  `target_word_stats`. The ranking in `pipeline.ex:1575-1594` reads
  `draft.validation.stats[:target_words]`, so a broken ru/es stat silently
  disables coverage ranking for those languages. No tests in
  `russian_content_test.exs`, `spanish_content_test.exs` or
  `spanish_pipeline_test.exs` exercise `target_words`/primary mode.
- [ ] **Fragile reliance on `DeepSeekFake` exhaustion for candidate failures.**
  The `generate!` helper (`custom_story_workers_test.exs:84-96`) configures a
  single-element story list, but word-list requests now make 3 candidate calls
  (`candidate_count: 3`). Candidates 2 and 3 get `{:error, :fake_exhausted}`
  and are silently dropped. Tests updated at `:167-172`, `:344-351`, `:361-367`
  and `:735-741` assert `length(story_calls) == 3` only; they pass because
  candidate errors are swallowed, and would break confusingly if error
  handling changes. Prefer an explicit handler or `[valid, valid, valid]` and
  assert all three calls received identical target-word opts.
- [ ] **Ranking test couples candidate position to sequential fake response.**
  `custom_story_workers_test.exs:715-722` relies on `DeepSeekFake` consuming
  `story:` list items in call order. If candidate generation ever runs
  concurrently, this test becomes flaky because the coffee story may land on a
  different candidate.
- [ ] **Retry test is thin (requirement 5).**
  `test/language_app/content/custom_story_workers_test.exs:874-895` checks
  attempt 1 returns `{:error, {:generation_failed, :timeout}}` and attempt 3
  cancels. It never asserts that no failed draft story was persisted and credits
  remain reserved after the transient attempt, never exercises attempt 2 or a
  successful retry, and never checks a transient failure with
  `candidate_count: 1` (prompt request).
- [ ] **LiveView URL restoration edge cases untested (requirement 4).**
  `custom_story_live_test.exs:419-488` covers select -> patch -> reload from the
  full form URL -> submit. Missing: deselecting all categories removes
  `tag_ids` from the URL and does not resurrect stale selection
  (`custom_story_live.ex:486-492`); a minimal/bookmarked URL such as
  `/custom/new/known_words?tag_ids=<id>` (not a patched full form URL); invalid
  or another user's tag id in the URL is ignored/errors cleanly rather than
  rendering a stale selection; and a negative assertion that the category
  picker is hidden for `prompt`/`word_list` kinds
  (`custom_story_live.ex:917-920`).
- [ ] **Untested new error/fallback branches for tags.**
  `lib/language_app/content/workers/generate_story_worker.ex:239-249` falls back
  to the full word list when selected tags disappeared between queueing and
  generation — untested. `lib/language_app/custom_stories.ex:1296-1305` adds a
  new validation error "the selected categories have no words in your word
  list..." — no test in `custom_stories_test.exs` or the LiveView test asserts
  it.
- [ ] **`tagged_words/3` ordering untested, but it drives truncation.**
  `lib/language_app/custom_stories.ex:475-505` sorts at-or-below level first,
  then above-level, then unlevelled, and `feasible_target_words/2`
  (`custom_stories.ex:540-556`) truncates to `max_target_words`/length cap.
  All tag tests use two level-1 words, so ordering is unverified. Add a mixed
  level + unlevelled set where the cap keeps the at/below words.
- [ ] **No direct unit test for new validator `target_words` stats.**
  `lib/language_app/content/validator.ex:157, 283-287` adds
  `stats.target_words`; the only existing test (`validator_test.exs:456-460`)
  only proves target words are optional. Since `draft_coverage_score`
  (`pipeline.ex:1575-1594`) reads `present`, `present_words`, and
  `total_tokens`, a stats regression would make ranking silently pick the first
  candidate. Add an assertion on `validate(..., target_words: ...).stats`.
- [ ] **Verifier soft-level test covers only one override branch.**
  `test/language_app/content/verifier_test.exs:128-148` uses `passed: false,
  score: 80` (above the 70 threshold). The lower-score `level_only_override`
  branch at `lib/language_app/content/verifier.ex:121-126` (e.g. score 40 with
  only level issues should still pass) is untested, and
  `target_word_mode: :primary` implying `soft_level?` (`verifier.ex:99-101`) is
  untested.
- [ ] **Mobile `tag_ids` alias forms untested.**
  `lib/language_app_web/controllers/mobile/custom_story_controller.ex:259-299`
  accepts `tag_ids` and `tagIds`, and a binary form (e.g. `"1,2"`).
  `custom_story_controller_test.exs:369-443` tests only `tagIds` as a list.
  Add a `tag_ids` snake_case happy path and malformed/non-positive list cases
  (e.g. `[0]`, `"abc"`).
