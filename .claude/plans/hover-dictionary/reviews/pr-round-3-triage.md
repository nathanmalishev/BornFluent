# PR round 3 triage — CodeRabbit review

Feedback: `pr-round-3-feedback.json` (4 inline threads + 1 summary finding).

| Thread / Finding | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K6pbi / 5111122395 | hover_dictionary.js:224 | real | Scroll during 55ms hover delay left showTimer armed. `handleScroll` now clears show timer before hiding, while preserving scrolls inside the popover. |
| PRRT_kwDOWW0Hzs7K6pbj / 5111122401 | reader_live.ex:1509 | real | Global definition broadcasts rebuilt cards for all readers even when unrelated/unaccepted. `assign_updated_entries` now returns early when no rendered chapter token uses an updated entry, and keeps cards empty when terms are not accepted. |
| PRRT_kwDOWW0Hzs7K6pbp / 5111122409 | cedict.ex:120 | real | `choose/3` ranked simplified match before exact reading; `乾/gān` picked `qián` entry. Sort order is now exact tone signature → simplified match → base pinyin → proper noun → id. Regression test added for 乾/gān and no-reading preference. |
| PRRT_kwDOWW0Hzs7K6pbu / 5111122418 | word_breakdown.ex:390 | real | Character source selection let a mismatched dictionary reading beat an exact CC-CEDICT reading. Selection now: exact dictionary → exact CC-CEDICT → same-base dictionary (neutral tone) → CC-CEDICT fallback; HSK level only from selected dictionary entry. Regression tests added for 音乐/乐、假期/假、东西/西 and existing 爱好/好. |
| Summary: preserve `?word=` through language redirect | reader_live.ex:80 | real | `mount/3` unprefixed story redirect now preserves the `word` query via `language_redirect_path/3`; added language_switching_test asserting redirect + sheet restore for Russian story. |

All real and fixed. `mix precommit`: 1577 tests, 0 failures (1 excluded).
