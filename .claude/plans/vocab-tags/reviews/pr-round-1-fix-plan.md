# PR Round 1 Fix Plan

- [x] [PR1-T1][liveview] Preserve `tags=untagged` when filtered result is empty; keep active pill visible; regression test.
- [x] [PR1-T2][liveview] Add `route_language_path/3`; use served route prefix for VocabLive/TagsLive patches and links; `/zh` tests.
- [x] [PR1-T3][liveview] Guard tag query params to binaries in VocabLive + FlashcardsLive; structured map param tests.
- [x] [PR1-T4][mobile] Skip malformed `tagIds`/`categoryId` rows; tests for malformed + explicit clears.
- [x] [PR1-T5][mobile] Preserve other tags on legacy `categoryId` echo; replace primary on deliberate change; docs + tests.
- [x] [PR1-T6][migration] Carry `sqlite_sequence` high-water mark both directions; verified on throwaway DB.
- [x] [PR1-T7][test] Assert tag count span text instead of raw HTML digits.
