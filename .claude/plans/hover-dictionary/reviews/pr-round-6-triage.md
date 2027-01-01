# PR round 6 triage — CodeRabbit review

Feedback: `pr-round-6-feedback.json` (6 inline threads).

| Thread | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K7WAY / 5111426994 | hover_dictionary.js:85 | real | LiveView patch can strip hook-set `aria-describedby`; `updated()` now restores it after refreshing the open card. Added Node test (4 passing tests). |
| PRRT_kwDOWW0Hzs7K7WAe / 5111427008 | reader_components.ex:512 | real | Component meanings were title-only on non-focusable spans. Now rendered visibly in component chips with `data-component-meaning`; tests assert presence in hover cards and word sheet. |
| PRRT_kwDOWW0Hzs7K7WAn / 5111427021 | reader_live.ex:1463 | real (major) | `reader_path/2` used language_path stripping `/zh`, so word patches failed on `/zh/stories/:id`. Now captures `current_path` from `handle_params` URI and uses `route_prefix/1`; added `/zh` patch/close test. |
| PRRT_kwDOWW0Hzs7K7WAv / 5111427033 | reader_live.ex:1496 | real | Broadcast relevance filter only checked token entry ids; now also includes card/character/component `entry_id` dependencies. Added broadcast test for character dictionary entry dependency. |
| PRRT_kwDOWW0Hzs7K7WA5 / 5111427047 | word_breakdown.ex:261 | real | Blank-pinyin character fallback could pair dictionary pinyin with a different-reading CC-CEDICT definition. Char batches now include dictionary readings, `build_chars` looks up CC-CEDICT with the dictionary reading when no contextual reading, and `choose_char_content` only uses CC-CEDICT definitions matching that reading. Regression test for 行行 with xíng dictionary + lower-id háng CC-CEDICT. |
| PRRT_kwDOWW0Hzs7K7WBB / 5111427056 | scripts/generate_hanzi_components.py:52 | real | Added `from __future__ import annotations` for Python 3.9 compatibility; Python unit tests pass. |

`mix precommit`, `node --test scripts/test_hover_dictionary.mjs`, and Python unit tests run before commit.
