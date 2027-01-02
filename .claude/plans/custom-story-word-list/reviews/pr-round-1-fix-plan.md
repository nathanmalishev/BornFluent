# PR round 1 fix plan

- [x] [PR1-T1][liveview] Canonicalize invalid/duplicate/unowned `tag_ids` in URL via replace patch; add tests.
- [x] [PR1-T2][liveview] Render category validation errors for both word_list and known_words pickers; add deleted-category submit test.
- [x] [PR1-T3][pipeline] Retry once with validator feedback when all candidates fail validation; prefer transient generation failure for Oban retries; add tests.
- [x] [PR1-T4][validator] Match multi-token target/required phrases across contiguous sentence tokens in zh/es/ru; add phrase coverage tests.
- [x] [PR1-T5][verifier] Include minor level-only issues in soft-level override while preserving score floor and other blocking issues; add tests.
- [x] [PR1-T6][workers] Fail/refund category-only word_list requests when category words disappear; add regression test.
- [x] [PR1-T7][tests] Add 40/41 grapheme word-pool length boundary regression test.
- [x] [PR1-T8][verify] Run mix format, compile --warnings-as-errors, full test suite.
