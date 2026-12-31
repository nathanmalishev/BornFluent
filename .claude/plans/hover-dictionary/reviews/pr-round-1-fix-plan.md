# PR round 1 fix plan

- [x] [PR1-T1] JS focus/hover timer fixes: clear hide timer on focusin, handle keyboard focusout when desktop hover unavailable, clear show timer on popover mouseenter.
- [x] [PR1-T2] Popover positioning: constrain max-height to available side; never cover hovered token.
- [x] [PR1-T3] Word sheet: scrollable body with sticky/fixed close control on small viewports.
- [x] [PR1-T4] Reading-aware card identity: `card_key/3` includes pinyin; reader updates token/card keys on broadcast pinyin fill.
- [x] [PR1-T5] Pinyin syllable alignment for concatenated/erhua forms via `Practice.Pinyin`.
- [x] [PR1-T6] CC-CEDICT batched lookup by `{term, reading}` pairs.
- [x] [PR1-T7] Character dictionary candidates retained and selected by contextual reading.
- [x] [PR1-T8] Add GPL-3.0 license text + attribution references.
- [x] [PR1-T9] Generator pinned source checksum verification, remove master fallback/tmp, add hint overrides for 鸟/麦 + Python test, regenerate JSON and update hash/docs.
- [x] [PR1-T10] Tests: unspaced pinyin alignment, polyphone reading selection (CC-CEDICT + dictionary chars), same-surface distinct cards, word-sheet scroll/close placement.

Deferred: full simplified-character IDS remap (upstream makemeahanzi artifact); noted in top-level PR comment.
