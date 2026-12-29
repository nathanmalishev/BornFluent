# PR #52 Round 1 Triage

| Thread | File | Verdict | Evidence | Task |
|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7KNFvE | flashcards_live.ex:861 | real | review_path uses scoped_path -> unprefixed /vocab/review for /zh; car_path same | PR1-T1 |
| PRRT_kwDOWW0Hzs7KNFvJ | flashcards_live.ex:1778 | real (Iron Law) | browser speechSynthesis chooses arbitrary device voice | PR1-T2 |
| PRRT_kwDOWW0Hzs7KNFvM | settings_live.ex:69 | real | same-language branch resets pending/form and misses theme preview | PR1-T3 |
| PRRT_kwDOWW0Hzs7KNFvS | router.ex:135 | real | unprefixed /stories/:id filters by zh and rejects ru stories | PR1-T4 |
| PRRT_kwDOWW0Hzs7KNFvU | backup/worker.ex:3 | real | unique period 86400 includes completed jobs; can suppress daily run | PR1-T5 |
| PRRT_kwDOWW0Hzs7KNFvX | validator/russian.ex:646 | real | hyphen split makes unstressed particle -нибудь fail | PR1-T6 |
| PRRT_kwDOWW0Hzs7KNFvZ | sync_revision.ex:92 | real | new watermark table not backfilled; legacy Chinese clear lost | PR1-T7 |
| PRRT_kwDOWW0Hzs7KNFvf | practice/word_audio.ex:121 | real | regenerated voice keeps old contour | PR1-T8 |
| PRRT_kwDOWW0Hzs7KNFvm | vocabulary.ex:88 | real | rename/delete not reconciled with mobile category snapshot | PR1-T9 |
| PRRT_kwDOWW0Hzs7KNFvs | vocabulary.ex:107 | real | deletion can lower GET-derived revision / not bump durable revision | PR1-T10 |
