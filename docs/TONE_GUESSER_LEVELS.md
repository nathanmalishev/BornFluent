# Tone Guesser Difficulty Levels

The tone guesser word mode uses four curated difficulty pools instead of HSK
levels: **Easy**, **Medium**, **Hard**, and **Expert**. Each pool contains 100
words arranged as 50 same-sound/different-tone pairs, so a 20-round session has
plenty of variety and can be replayed with different seeds.

## Research summary

Tone-acquisition literature consistently finds that:

- **Tone 1 (high level) and Tone 4 (falling)** are the easiest contrasts for
  non-native listeners to identify. Kiriloff (1969, *Phonetica*) and Gottfried &
  Suiter (1997, *Journal of Phonetics*) found these "extreme" tones are
  identified much more reliably than contour tones.
- **Tone 2 vs Tone 3 is the hardest and most-confused contrast** (Kiriloff,
  1969; Wang, Spence, Jongman & Sereno, 1999, *JASA*). Both have low onsets and
  the cue is a small endpoint/contour difference. Tone 3's common half-third
  realization makes it even less stable in connected speech.
- **Tone 2 vs Tone 4** is also harder than Tone 1 anchors because it relies on
  contour direction rather than a large pitch-height difference.
- **Neutral tone and sandhi are hardest in context**: neutral-tone pitch depends
  on the preceding tone (Chao, 1968), and connected speech applies Tone 3 sandhi
  and 一/不 sandhi (Xu, 1997).
- **Familiar, high-frequency words** help learners get initial success, but
  over-reliance on known vocabulary can let them recognize words from segments
  instead of pitch. The pool progression therefore moves from very frequent
  clear contrasts to less common words with more subtle/connected-speech cues.

## Level design

| Level | Word selection | Tone contrasts | Why |
|---|---|---|---|
| **Easy** | High-frequency single syllables (HSK 1-2, frequent), 100 words | T1/T4 anchors first, then T1/T3 and T3/T4; no T2, neutral tone, or sandhi | Isolates clear pitch-height contrasts with familiar, short words |
| **Medium** | Adds Tone 2 and high-frequency two-syllable words, 100 words | T2 vs T1/T4; high-frequency disyllables using T1/T2/T4 only; no T2/T3, neutral, or Tone 3 sandhi | Introduces contour contrasts without the hardest T2/T3 pair |
| **Hard** | Mid-frequency words including multi-tone contrasts and Tone 3 patterns, 100 words | Full 4-way contrasts including many T2/T3 minimal pairs, plus T3/T4, T1/T3 and disyllabic Tone 3 sandhi items | Trains the hardest perceptual contrast and connected-speech Tone 3 realization |
| **Expert** | Advanced HSK 6-9, lower-frequency words, 100 words | Neutral tone, T3 sandhi, 一/不 sandhi, multi-syllable and subtle contrasts | Closest to natural connected speech and advanced vocabulary |

Pools are disjoint (no word key appears in two levels), so each difficulty
feels like its own category and switching levels exposes new words.

## Implementation

- Source data: `priv/data/hsk_words.json` (HSK 3.0 dictionary source).
- Generated pools: `priv/data/tone_pools.json` (committed; each level has
  `words`, `description`, `focus`, and contrast summary metadata).
- Generator: `scripts/generate_tone_pools.py` (deterministic; run with
  `python3 scripts/generate_tone_pools.py`) merges duplicate `(simplified,
  pinyin)` keys the same way as `LanguageApp.Content.HskImport`, groups by
  segmental pinyin, and selects 50 pair groups per level using the criteria
  above.
- Runtime: `LanguageApp.Vocabulary.TonePools` embeds the JSON at compile time;
  `TonePairs.list_rounds(difficulty: :easy | :medium | :hard | :expert, ...)`
  filters dictionary entries to the chosen pool. The tone guesser encodes the
  level in the URL as `set=difficulty&level=easy` (and canonicalizes invalid or
  legacy parameters).
- Sentence mode continues to use published HSK library sentences with HSK 1-9
  filters because those exercises are generated from the existing story
  corpus.

## References (research basis)

- Kiriloff, C. (1969). On the auditory perception of tones in Mandarin.
  *Phonetica*, 20, 63-67.
- Gottfried, T. L., & Suiter, T. L. (1997). Effect of linguistic experience on
  the identification of Mandarin vowels and tones. *Journal of Phonetics*, 25,
  207-231.
- Wang, Y., Spence, M. M., Jongman, A., & Sereno, J. A. (1999). Training
  American listeners to perceive Mandarin tones. *Journal of the Acoustical
  Society of America*, 106(6), 3649-3658.
- Hao, Y.-C. (2012). L2 acquisition of Mandarin tones by tonal and non-tonal
  language speakers. *Journal of Phonetics*, 40(2), 269-279.
- Chao, Y. R. (1968). *A Grammar of Spoken Chinese*. University of California
  Press.
- Xu, Y. (1997). Contextual tonal variations in Mandarin. *Journal of
  Phonetics*, 25, 61-83.
