# PR Round 2 Triage — CodeRabbit

| threadId | file:line | author | verdict | evidence | task/decline |
|---|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7KsyMP | tone_guess_live.ex / listening_game_live.ex | coderabbitai | real | `/zh` links from VocabLive now preserve prefix but game patch helpers used `scoped_path/1` which drops `/zh` | PR2-T1 route-prefix-aware patch paths in ToneGuessLive + ListeningGameLive with `/zh` tests |
| PRRT_kwDOWW0Hzs7KsyMT | sync.ex:457 | coderabbitai | real | explicit `tagIds: null` fell through to legacy categoryId clearing | PR2-T2 `tagIds: null` returns `:absent`; fallback only when omitted; mixed-field test |
| PRRT_kwDOWW0Hzs7KsyMY | sync.ex:489 | coderabbitai | real | unresolved/deleted legacy categoryId converted to empty tag set, deleting survivors | PR2-T3 unresolved legacy categoryId leaves tags unchanged; test deletion with two tags |
| PRRT_kwDOWW0Hzs7KsyMc | sync.ex:508 | coderabbitai | real | repeated legacy categoryId change removed another lowest tag each retry | PR2-T4 any already-attached legacy categoryId is a no-op; new ID replaces primary once; idempotency test |
