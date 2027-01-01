# PR round 2 fix plan

- [x] [PR2-T1] Rebuild dictionary cards from updated tokens after definition broadcasts; refresh open word sheet from rebuilt card (fixes keys and char breakdown).
- [x] [PR2-T2] Prefer exact tonal readings in `Cedict.choose/3` and `WordBreakdown.choose_char_entry/2`.
- [x] [PR2-T3] Prepare CC-CEDICT character lookups from resolved word reading (湖泊 → pō).
- [x] [PR2-T4] Tests: tone-distinct CEDICT/char selection, 湖泊/泊, 苹果 char pinyin refresh, hsk_level fallback discrimination.
