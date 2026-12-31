# PR round 8 triage — CodeRabbit review

Feedback: `pr-round-8-feedback.json` (2 inline threads).

| Thread | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K70jq / 5111631912 | hover_dictionary.js:245 | real | Hide timeout callback now rechecks `shouldKeepForFocus()` at fire time, so focus entering the popover during the 100 ms leave delay keeps it open. Added Node test executing the timer callback after focus arrives. |
| PRRT_kwDOWW0Hzs7K70ju / 5111631918 | word_breakdown.ex:502 | real (major) | Ambiguous pinyin splits (可能 → kěn+éng, 西南 → xīn+án, 别人 → biér+én) are now resolved by matching each character's known readings from dictionary + CC-CEDICT (`Cedict.readings_for/1` batched) via backtracking; display slices preserve original tone marks/neutral tone. Fallback Practice.Pinyin alignment now rejects false erhua (syllable ending in r without following 儿). Added regression tests for 可能/西南/别人 while keeping 银行 and 空儿 passing. |

`mix precommit`, Node tests, and Python tests run before commit.
