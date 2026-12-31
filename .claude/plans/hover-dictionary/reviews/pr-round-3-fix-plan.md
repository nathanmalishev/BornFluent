# PR round 3 fix plan

- [x] [PR3-T1] `handleScroll` clears pending show timer.
- [x] [PR3-T2] Skip unrelated definition broadcasts and avoid card builds when terms unaccepted.
- [x] [PR3-T3] `Cedict.choose/3` ranks exact tonal reading before simplified-form preference; regression test 乾/gān.
- [x] [PR3-T4] Character source precedence (exact dict → exact CEDICT → base dict → CEDICT fallback) with HSK from selected dict entry; tests for 音乐/假期/东西.
- [x] [PR3-T5] Preserve `?word=` through unprefixed language redirect; test added.
