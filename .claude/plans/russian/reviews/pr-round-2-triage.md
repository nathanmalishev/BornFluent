# PR #52 Round 2 Triage

| Thread | File | Verdict | Evidence | Task |
|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7KO_it | car_mode_live.ex:1031 | real (test gap) | no scoped patch/reload regression coverage | PR2-T1 |
| PRRT_kwDOWW0Hzs7KO_iv | reader_live.ex:602 | real | closed-sheet broadcast discarded cached token update | PR2-T2 |
| PRRT_kwDOWW0Hzs7KO_iy | reader_live.ex:1296 | real | definition update overwrote nonblank surface-form token reading | PR2-T3 |
| PRRT_kwDOWW0Hzs7KO_i2 | reader_live.ex:1304 | real | tokens updated without rebuilding sentence segments/tone | PR2-T4 |
| PRRT_kwDOWW0Hzs7KO_i8 | sync.ex:307 | real | tombstone/snapshot timestamps truncated to seconds | PR2-T5 |
| PRRT_kwDOWW0Hzs7KO_jE | vocabulary.ex:77 | real | category name reuse deleted historical tombstones | PR2-T6 |
