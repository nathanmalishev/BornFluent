# Code Review: uncommitted diff (branch `custom_story_fix`)

## Summary
- **Status**: ⚠️ Changes Requested
- **Issues Found**: 12 (0 blocking/critical, 9 warnings, 3 suggestions)
- Scope reviewed: `lib/language_app/content/{pipeline,prompts,prompts/russian,prompts/spanish,validator,validator/russian,validator/spanish,verifier}.ex`, `lib/language_app/content/workers/{generate_story_worker,verify_story_worker}.ex`, `lib/language_app/custom_stories.ex`, `lib/language_app/custom_stories/request.ex`, `lib/language_app_web/live/custom_story_live.ex`, `lib/language_app_web/controllers/mobile/custom_story_controller.ex`, `lib/language_app_web/mobile_json.ex`, migration + tests.

## Critical Issues
None confirmed. No crashes, data-loss, or ownership/security bypass found (tag ownership is enforced both in `resolve_tag_ids/2` and `tagged_words/3`; migration default `"[]"` matches the existing `word_list` text/JSON convention).

## Warnings

1. **Candidate rescue path exceeds the retry budget and misreports `attempts`** — `lib/language_app/content/pipeline.ex:1483`, `1536-1546`, `1562-1566`
   `candidate_max_attempts = max(1, div(max_attempts + candidate_count - 1, candidate_count))` is applied to each of `candidate_count` candidates, and when the best draft has 0 coverage the rescue `draft_loop` runs with the same `candidate_max_attempts` again. Worst case calls = `candidate_count * candidate_max_attempts + candidate_max_attempts` (default: 4 calls for 3 candidates, documented budget is 3). `total_attempts` only sums `results`, so rescue attempts are undercounted.
   ```elixir
   # current: rescue uses candidate_max_attempts, and is excluded from total_attempts
   case draft_loop(..., candidate_max_attempts, 1, [], rescue_feedback) do
   ```
   Suggest fixing rescue to `1` attempt and adding its attempts to `total_attempts`.

2. **Transient LLM errors are multiplied across old + new retry layers** — `lib/language_app/content/workers/generate_story_worker.ex:314-318` + `lib/language_app/content/pipeline.ex:1695-1718`
   `draft_loop/9` already retries generation errors `max_attempts` (3) times internally before returning `{:error, %{stage: :generation}}`, then the new worker branch returns an Oban error so Oban retries the whole job up to 3 times — each retry regenerating 3 candidates. Worst case ~27 LLM calls for one request (and `mark_processing/1` + broadcast re-runs each time). Consider returning/cancelling immediately for hopeless errors (e.g. config/auth), or lowering internal/candidate attempts when the worker retries.

3. **Soft-level verifier override bypasses `verifier_min_score` entirely** — `lib/language_app/content/verifier.ex:117-122`
   ```elixir
   level_only_override = soft_level? and blocking_before_soft != [] and blocking == []
   final_passed =
     (passed or level_only_override) and (score >= min_score or level_only_override) and blocking == []
   ```
   If the only blocking issues are `category == "level"`, the story publishes regardless of score (even `score: 0`). The verifier prompt still says "Set passed: true ONLY if ... publishable" (`prompts.ex:590`), so a model that legitimately sets `passed: false, score: 5` with one level issue will be overridden. Recommend a score floor (e.g. `score >= 50`) for `level_only_override`, and update the verifier Scoring line to mention the soft-level rule.

4. **Unaffected/non-custom `:relax_level` is a dead option in `generate_text/2`; `:target_word_mode` missing there** — `lib/language_app/content/pipeline.ex:209-231`, `252-266`, doc `72-79`
   Module docs describe `:target_word_mode`, `:candidate_count`, `:relax_level` as Pipeline options, but `generate_story/2` / `generate_text/2` neither forward `:target_word_mode` into `base_prompt_opts` nor apply `:relax_level` tolerance (they only `Keyword.take(:relax_level)` into `validator_opts`, where validators ignore it). It works for custom stories only because they use `generate_draft/2`. Either implement it symmetrically or document that these options are `generate_draft/2`-only.

5. **Malformed `tag_ids` payloads are silently dropped, making `validate_tag_ids/1` unreachable** — `lib/language_app/custom_stories.ex:1118-1181`, `lib/language_app/custom_stories/request.ex:155-167`
   `create_request/3` and `change_request/2` run `normalize_attrs/1` first; `normalize_attr("tag_ids", value)` calls `normalize_tag_ids/1`, which turns `%{}`, `123`, `["abc"]`, `"abc"` into `[]`. Consequently `Request.changeset/2`'s `validate_tag_ids/1` error `"must be a list of category ids"` can never fire from any public entry point. Mobile JSON only validates list elements, and `validate_tag_ids_field_type/2` accepts any binary (`"abc"`) without parsing (`custom_story_controller.ex:283-284`), so `POST /api/v1/custom/requests` with `tagIds: "abc"` succeeds and silently ignores the field instead of returning 422 (`docs/MOBILE_API.md` implies invalid ids are rejected). Either validate tokens in `validate_tag_ids_field_type/2` or stop coercing invalid shapes to `[]` before the changeset.

6. **`tagged_words/3` includes `status: "new"` rows, unlike untagged `known_words/3`** — `lib/language_app/custom_stories.ex:424-449` vs `451-510`
   The untagged path filters `p.status != "new"`; `tagged_words/3` (and `tag_options/2`, line 517-539) does not. `Vocabulary.mark_word/3` accepts `"new"` and `update_word_tag_state/4` can attach `WordTag` rows to any existing progress row, so a tagged `"new"` word would be pulled into a `known_words` story and counted in the picker while the info text excludes untagged `"new"` words. Either filter `p.status != "new"` in both new queries or explicitly document that tagged words ignore status (and align `tag_options` counts).

7. **`tag_options/2` omits the `p.user_id` guard** — `lib/language_app/custom_stories.ex:517-539`
   ```elixir
   left_join: p in UserWordProgress, on: p.id == wt.user_word_progress_id,
   ```
   The query relies on the invariant that a `WordTag` row links a tag to a progress row of the same user (not enforced by the join). `Vocabulary`'s own tag counts filter `p.user_id == ^user_id` (`vocabulary.ex:1236-1239`). Add `and p.user_id == ^user_id` to the join `on` (in a `left_join`, safe) for defense in depth.

8. **`word_list` kind with tag_ids can queue an empty-pool request that silently generates a generic story** — `lib/language_app/custom_stories/request.ex:235-246`, `lib/language_app/content/workers/generate_story_worker.ex:270-288`
   `validate_word_list/1` accepts `word_list: []` whenever `tag_ids != []`, without checking the tags contain any words in the request language (unlike `ensure_known_words_available/2` for `known_words`, which does). At generation, `tagged_words/3` returns `[]` → `target_words == []` → `target_word_mode: nil`, `candidate_count: 1`, `story_prompt: nil`, so the worker produces an arbitrary story and charges credits with no warning. Validate non-empty tagged words in `create_request/3` for `word_list` + `tag_ids` (or fail in the worker's `{:error, notes}` branch instead of silently degrading).

9. **Relaxed validation/soft-level now applies to all custom stories, including `kind: "prompt"`** — `lib/language_app/content/workers/verify_story_worker.ex:224-254`
   `custom_story_validation_opts/2` unconditionally appends `allow_unknown_words: true, allow_custom_characters: true, max_out_of_level_tokens: 1_000_000, max_level_delta: 9, soft_level: true` for every `source: "custom"` story, even when the request had no learner word list (`kind: "prompt"`). Comments and the context only justify this for learner-selected words. If intended for prompt stories too, note it explicitly; otherwise scope the relaxation on the request's `kind`/`target_words` presence.

## Suggestions

1. **`candidate_draft_loop/9` readability** — `lib/language_app/content/pipeline.ex:1470-1573` is ~100 lines / 9 positional args with a nested rescue `case`. Extract candidate generation and the rescue step into small named helpers, and consider a small struct/map for the draft-loop options to keep `draft_loop`/`candidate_draft_loop` signatures manageable.

2. **RU coverage occurrence tiebreak normalises asymmetrically** — `lib/language_app/content/pipeline.ex:1575-1597`
   `present_words` comes from `RussianTokenizer.normalize_form/1`, but tokens are matched via `String.downcase(to_string(token.surface))`. Inflected/stress-marked Russian surfaces can therefore rank `occurrences` as 0 even when `present > 0`; the primary `present` ranking is still correct, but using the tokenizer normaliser per language (or `MapSet` of downcased surfaces from `validation.stats[:target_words]`) would make the tiebreak meaningful for RU/ES.

3. **Stale docs on the new options/changeset** — `lib/language_app/content/pipeline.ex:284-296` (`generate_draft/2` `@doc` lists only `:feedback`/`:avoid_words`; should mention `:target_word_mode`, `:candidate_count`, `:relax_level`), `lib/language_app/custom_stories/request.ex:96-101` (changeset doc says it casts word_list but not `:tag_ids`). Also `CustomStories.known_words/3`'s `if tag_ids == []` could be two function heads for clarity (idiomatic pattern matching).

## Verified non-issues (for the record)
- Oban retry contract: `job.attempt` starts at 1 (engines `inc: [attempt: 1]` on fetch) and `GenerateStoryWorker` declares `max_attempts: 3`, so `attempt < max_attempts` guards align with Oban's exhaustion rule (`job.attempt >= job.max_attempts`); the final attempt does mark failed/refund.
- Migration `add :tag_ids, :text, null: false, default: "[]"` matches `word_list`'s convention and `LanguageApp.Ecto.JSON` (`type: :string`, loads `"[]"` → `[]`) — backward compatible.
- `draft_coverage_score/2` token traversal: ZH/RU `validation.tokens` are nested lists of token maps/structs with `.surface` (`List.flatten/1` yields those maps), and all three validators now emit `stats[:target_words][:present_words]`.
- LiveView URL state: `tag_ids` is encoded as comma-joined string and decoded by `normalize_tag_ids_param/1`; unchecked-all drops the field and restores `[]`; `@form[:tag_ids].name <> "[]"` matches `custom_story[tag_ids][]` decoding.
