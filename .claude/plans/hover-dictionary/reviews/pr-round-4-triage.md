# PR round 4 triage — CodeRabbit review

Feedback: `pr-round-4-feedback.json` (2 inline threads, no separate summary findings).

| Thread | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K64vh / 5111226451 | hover_dictionary.js:270 | real | Pointer-driven dismissal (`mouseleave`/`handleMouseOut`) could hide a popover still holding keyboard focus. Added `shouldKeepForFocus/0` and made `scheduleHide/1` skip when the popover or source token (`:focus-visible`) has focus; Escape and genuine focusout still dismiss. Added Node test script `scripts/test_hover_dictionary.mjs` (3 tests). |
| PRRT_kwDOWW0Hzs7K64vo / 5111226459 | word_breakdown.ex:415 | real | Erhua display readings (`kòngr`, `nàr`) were used for dictionary/CC-CEDICT char lookups. Added `char_lookup_readings/2` which strips trailing `r` for the char before 儿 only when alignment marks the following 儿 as the `r` suffix; display keeps full erhua, independent `r`/`èr` untouched. Applied to both CC-CEDICT pair preparation and dictionary matching; added 空儿/kòngr regression test (wrong-tone inserted first) asserting kòng definitions + HSK 4. |

`mix precommit` and `node --test scripts/test_hover_dictionary.mjs` run before commit.
