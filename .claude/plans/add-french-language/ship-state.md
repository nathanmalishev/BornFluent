# Ship state — Add French (`fr`)

- Feature branch: `french` (base: `main`)
- Phase: 3 (ready for commit/push/PR after audio regen + final precommit)
- Cycle: 1 (review findings fixed: word-audio language key scoping, language filter normalization, vocab reading-aid gate, prompt version alignment, test determinism)
- Round: 0
- PR: pending
- Head SHA: e0a966c4 (base) + working tree changes
- Next action: regenerate French audio (in progress), run mix precommit, commit, push, open PR + ai-review-now label.

## Notes
- French mirrors Spanish (`es`) parity: CEFR 1..6, reading aid disabled (no stress marks),
  tones/tone_guesser/assessment false, listening + number games true, custom stories + car mode true.
- Default pinned female word/number voice: `fr-FR-DeniseNeural`.
- Storage prefix `fr/seed`; data paths `priv/data/fr/*`, `priv/repo/seed_data/fr/*`.
- Dictionary 520 entries / 4,685 forms (A1 271, A2 71, B1 54, B2 33, C1 47, C2 44).
- 19 stories (4/3/3/3/3/3), 57 chapters, 285 sentences, 2,975 tokens, 19 SVG covers, 1,516 MP3 clips.
- mix test: 1,846 tests, 0 failures (1 excluded live_r2) once audio restored.
- Reviews: elixir PASS WITH WARNINGS (2 MAJOR fixed), testing PASS WITH WARNINGS (MAJOR fixed),
  security PASS WITH WARNINGS (MINOR fixed).
