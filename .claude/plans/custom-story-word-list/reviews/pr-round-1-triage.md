# PR round 1 triage (CodeRabbit, 9 actionable comments)

| threadId | file:line | author | verdict | evidence | task/decline reason |
|---|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7LPCkp | custom_story_live.ex:445 | coderabbitai | real | invalid/duplicate/foreign `tag_ids` stayed in URL; Iron Law requires canonical URL | PR1-T1 canonicalize tag params via `push_patch(replace: true)` |
| PRRT_kwDOWW0Hzs7LPCkr | custom_story_live.ex:953 | coderabbitai | real | submit error on deleted category rendered no message | PR1-T2 render `@form[:tag_ids].errors` outside picker condition for both kinds |
| PRRT_kwDOWW0Hzs7LPCkt | pipeline.ex:1515 | coderabbitai | real | all-invalid multi-candidate drafts had no validator-feedback retry; final error picked last only | PR1-T3 add one feedback retry when no candidate validates + prefer generation failure for Oban retry |
| PRRT_kwDOWW0Hzs7LPCkx | validator.ex:286 | coderabbitai | real | phrase targets like 对了 tokenized to multiple tokens never matched | PR1-T4 match contiguous normalized token spans for required/target stats |
| PRRT_kwDOWW0Hzs7LPCkz | validator/russian.ex:490 | coderabbitai | real | multiword Russian headwords like до свидания split on space | PR1-T4 phrase span matching for Russian target stats |
| PRRT_kwDOWW0Hzs7LPCk4 | validator/spanish.ex:515 | coderabbitai | real | multiword Spanish headwords like por favor split into tokens | PR1-T4 phrase span matching for Spanish target stats |
| PRRT_kwDOWW0Hzs7LPCk8 | verifier.ex:120 | coderabbitai | real | minor-severity level-only rejection bypassed soft-level override | PR1-T5 detect level-only rejection from all normalized level issues; preserve score floor/other blocking |
| PRRT_kwDOWW0Hzs7LPClB | generate_story_worker.ex:285 | coderabbitai | real | category-only word_list whose tag deleted produced generic story and charged credits | PR1-T6 reject empty word-list target pool so request fails/refunds |
| PRRT_kwDOWW0Hzs7LPClG | word_pool.ex:48 | coderabbitai | real | 40/41 grapheme length boundary untested | PR1-T7 add boundary regression test |
