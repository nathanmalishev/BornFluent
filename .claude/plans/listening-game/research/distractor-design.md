# Distractor design research

Goal: make choices hard by **whole-translation plausibility**, not by grammar gotchas or partial fragments.

Available signal per published sentence:
- `en_text` (full translation, normalized for dedupe)
- `zh_text` length / token count and linked `Token` dictionary entries (vocabulary overlap)
- `Story.hsk_level` and story/chapter identity
- `Sentence.position` near the target (same story/chapter context)
- Existing preloads used by `SentenceRounds` (`tokens` + `dictionary_entry`)

Proposed candidate ranking for distractors:
1. Exclude target, empty/missing `en_text`, and any sentence with duplicate normalized English/Chinese text.
2. Prefer candidates from the same chapter, then same story, then same HSK level, then whole official corpus.
3. Prefer similar sentence length (English word count + Chinese character count) and shared tokens/dictionary entries so translations share entities/verbs and are semantically plausible.
4. Use deterministic seeded tie-breaking/selection (`:erlang.phash2`/`:rand` seeded RNG) so reload with the same seed reproduces the exact options; shuffle option order with the seed.
5. Keep options to full `en_text` strings from real published story sentences; do not synthesize grammar variants.
6. If the corpus has fewer than 4 unique options, fill with as many unique alternatives as available (at least 2 total options required for a round); otherwise omit the round/return empty.

Difficulty balance: choose from a top plausible band rather than always picking the single closest candidate, so different seeds produce varied but still plausible sets.
