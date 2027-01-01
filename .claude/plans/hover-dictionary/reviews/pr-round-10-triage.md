# PR round 10 triage (final bounded round)

Feedback on `18965ed5` (3 inline threads), left as follow-ups at the review-loop
limit; each thread was replied to and resolved with a follow-up note:

| Thread | file:line | Verdict | Follow-up |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K8Nbf / 5111802376 | reader_live.ex:1477 | deferred | Preserve active chapter in word-history URLs as part of broader reader URL routing. |
| PRRT_kwDOWW0Hzs7K8Nbi / 5111802380 | word_breakdown.ex:307 | deferred | Reject borrowing base-pinyin CC-CEDICT definitions when dictionary/CC-CEDICT carry explicit conflicting tones (allow neutral tone). |
| PRRT_kwDOWW0Hzs7K8Nbn / 5111802386 | word_breakdown.ex:571 | deferred | Deduplicate candidate base readings per char before alignment backtracking. |

Checks on `18965ed5`: CI format/compile/assets pass, tests pass, CodeRabbit pass.
