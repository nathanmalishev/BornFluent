# PR Round 2 Fix Plan

- [x] [PR2-T1][liveview] ToneGuessLive/ListeningGameLive derive route prefix from served URL and build patches with `route_language_path/3`; `/zh` tests for both games.
- [x] [PR2-T2][mobile] Explicit null `tagIds` is a no-op; legacy fallback only when tagIds omitted; mixed-field test.
- [x] [PR2-T3][mobile] Unresolved/deleted legacy `categoryId` leaves surviving tags; regression test deleting primary with two tags.
- [x] [PR2-T4][mobile] Legacy category change is idempotent (already-attached categoryId no-op); retry test.
