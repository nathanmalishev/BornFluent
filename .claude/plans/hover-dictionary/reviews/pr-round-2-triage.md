# PR round 2 triage — CodeRabbit review

Feedback: `pr-round-2-feedback.json` (5 inline threads + 1 summary finding).

| Thread / Finding | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K6a6O / 5111023559 | reader_live.ex:1531 | real | Card re-keying used displayed pinyin fallback while token key used token reading. Fixed by rebuilding all dictionary cards from the updated token views on `word_definitions_updated` (`assign_updated_entries/2`); token and card keys now derive from the same updated token reading. |
| PRRT_kwDOWW0Hzs7K6a6S / 5111023564 | reader_live.ex:1537 | real | Character breakdown stayed stale after blank word reading arrived. Card rebuild recomputes `chars`; broadcast handler rebuilds the open sheet via `build_word_sheet/4` so `chars` refresh; 苹果 test now asserts character readings `píng`/`guǒ`. |
| PRRT_kwDOWW0Hzs7K6a6U / 5111023567 | cedict.ex:120 | real | `choose/3` now ranks exact normalized tone signature first, then base-pinyin match, then fallback. Test covers 好/hǎo vs 好/hào. |
| PRRT_kwDOWW0Hzs7K6a6X / 5111023574 | word_breakdown.ex:259 | real | CC-CEDICT character pairs are now prepared from the resolved word reading (word-level fallback first, then aligned char readings). Test covers 湖泊 → hú pō with 泊/pō. |
| PRRT_kwDOWW0Hzs7K6a6b / 5111023580 | word_breakdown.ex:377 | real | `choose_char_entry/2` now tries exact `TonePairs.tone_signature/1`, then base pinyin, then sorted fallback. Test covers 爱好/àihào selecting 好/hào HSK 4. |
| Summary: test fallback ambiguity in same-surface test | word_breakdown_test.exs:272 | real | Asserted `hsk_level: 1` / `hsk_level: 5` on character results so dictionary vs CC-CEDICT fallback is distinguished. |

All real and fixed. `mix precommit`: 1572 tests, 0 failures (1 excluded).
