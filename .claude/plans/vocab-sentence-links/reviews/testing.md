# Test Review: vocab-sentence-links (manifest order / mobile content IDs)

**Verdict: PASS WITH WARNINGS**

Changed test files pass: 81 tests, 0 failures (`content_ids_test`, `story_linker_test`, `seed_manifest_test`, `content_tasks_test`, `russian_content_test`).

## Regression strength (fails before fix?)

Verified against `HEAD` manifests (`stories.json` had `hsk1-1`, `hsk1-10`… at index 27; `authored-hsk2-04` at story 41, not 37; `hsk3-7` at 121, not 102; `hsk9-2` at 154, not 121; ru order started `ru1-4…`, not `ru3-1…`):

- `test/language_app/content/seed_manifest_test.exs:280` — fails pre-fix (`save!` sorted HSK1 before HSK2). Good.
- `test/language_app/content/seed_manifest_test.exs:305` — new `upsert_story/3`; undefined pre-fix. Good.
- `test/language_app/mobile_api/content_ids_test.exs:299,305-315` — prefix and all four anchors fail pre-fix. Anchor 1/2/3/4 target the reported `过`/`回来` unrelated-sentence bug (old story 37/41/121/121 resolved to other sentences). Good.
- `test/language_app/mobile_api/content_ids_test.exs:328-341` — fails pre-fix (37 vs old 41). Good.
- `test/language_app/vocabulary/story_linker_test.exs:452-453` — fails pre-fix (would emit `4101001` / `12102004`); directly covers reported words end-to-end via `MobileJSON`. Good.
- `test/mix/tasks/content_tasks_test.exs:331-358` — fails pre-fix (old `replace_story` re-sorted to `["hsk1-1","hsk2-1"]`). Good.
- `test/language_app/content/russian_content_test.exs:371-374` — maintenance choice, not a regression test; preserves the pre-fix story (`ru2-2`) after reorder made `ru3-1` the first `меня` match.

## Iron Law Violations

None. `async: false` is justified (global `ContentIds` cache, `manifest_index_path` file, `Application.put_env` in task tests). No sleeps/mocks.

## Issues Found

### Critical

None.

### Warnings

- [ ] `test/language_app/content/seed_manifest_test.exs:317` — composite-match test is effectively a no-op: `second` is already `hsk_level` 1, so `Map.put(second, "hsk_level", 1)` changes nothing, and slugs differ anyway. It never exercises `match: ["slug", "hsk_level"]` used by `SeedGenerator.replace_story/2` (same slug + different level should append; same slug + same level should replace). Also the replacement case at :311 replaces index 0 of `[first, second]`, so it cannot distinguish "replace at index" from "prepend replacement"; and the default `match:` option is never used. Add same-slug/different-level, same-slug/same-level at index 1, and default-option cases.
- [ ] `lib/language_app/content/authored_importer.ex:242` — changed `replace_story` (sort → upsert append/in-place) has no distinguishing regression test. `test/language_app/content/authored_importer_test.exs:138-139` only imports two stories into an empty manifest in already-sorted order, which passes with old and new code. Add a test with an existing out-of-order manifest (e.g. HSK2 entry) verifying authored HSK1 is appended, and a rerun/update replaces in place.
- [ ] `test/language_app/content/russian_content_test.exs:37,58,266,327,353,468` — these tests select `hd(manifest["stories"])`, which after the reorder became `ru3-1` (HSK 3) while tests still validate/generate at level 1 (e.g. :39, :70). They pass, but the story under test silently changed and level-mismatch tolerance now masks the intended level-1 fixture. Select a known HSK-1 slug (or use the legacy fixture) instead of `hd/1`.
- [ ] `test/language_app/mobile_api/content_ids_test.exs:299-300,324-325` + `test/fixtures/legacy_mobile_story_order.json` — regression relies entirely on a fixture that is currently untracked (`?? test/fixtures/`); ensure it is committed. Also neither test asserts the fixture's expected lengths (123 / 9) or uniqueness, so accidental truncation or regeneration of the fixture silently weakens the regression. `File.cwd!()` at :523 is also cwd-dependent; prefer `Path.expand("../../fixtures/...", __DIR__)`.
- [ ] `test/language_app/mobile_api/content_ids_test.exs:294-325` — only story slug order is pinned; chapter/sentence array order within legacy stories is only sampled by 4 anchors (:305-315). Since the bug is sentence-ID drift, a sentence/chapter reorder in any other legacy story would pass all tests. Consider pinning per-slug `[chapter_count, sentence_count]` (or a digest of chapter/sentence positions) for the legacy prefix. Russian has no sentence-level anchor at all (:318 only checks slugs).

### Suggestions

- [ ] `test/language_app/mobile_api/content_ids_test.exs:530` — `Enum.find_index(...) + 1` raises `ArithmeticError` if a slug is missing; assert the index first for a readable failure.
- [ ] `test/language_app/content/russian_content_test.exs:371-374` — comment calls `ru2-2` a "legacy story", but it is not in the pinned 9-story legacy prefix; explain why `ru3-1` (now the first `меня` match) is unsuitable, and use `assert record, "ru2-2 missing from ru manifest"` / `flunk`. Consider `assert menya` before indexing `menya["pinyin"]` at :445.
- [ ] `test/language_app/content/seed_manifest_test.exs:258-300` — consider a round-trip of the real manifest (`load!` → `save!` to tmp → assert legacy prefix intact) to guard against `save!` normalization reordering production data.
