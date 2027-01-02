# Ship report — Add French (`fr`)

- **PR:** [#68](https://github.com/nathanmalishev/BornFluent/pull/68) (branch `french` → `main`)
- **Rounds used:** 1 of 5 (clean on round 1); branch rebased onto latest `main` (includes PR #67 Spanish UI and PR #66 import fixes)
- **Final head SHA (round 1):** `7cd6eda4464d70360c18361abd8d1f2b1d4638cfd3321f13ffef8308c42ff014`
- **Status:** complete — no unresolved actionable review threads; CI green; AI review summary only.

## What shipped
- French (`fr`) as a study language mirroring Spanish parity, adapted to French (CEFR A1–C2,
  reading aid disabled since French orthography already carries accents, listening + number games
  enabled, tone guesser and Mandarin pronunciation assessment disabled).
- Core plumbing: `Languages.French`, registry aliases, `/fr` routes + `:language_fr` pipeline,
  admin prefix reservation, onboarding/Settings cards (`Français`), SEO/marketing/legal attribution,
  library/vocab/custom/reader/car-mode/community/flashcards copy and CEFR labels, capability-gated
  feature redirects, reading-aid UI gating for French.
- Content engines: `Tokenizer.French` (splits on apostrophe/hyphen, preserves accents),
  `Validator.French`, `Prompts.French`, `FrenchImport` + `mix content.import_french`,
  `Numbers.French` (0..99,999), French speech voices (`fr-FR-DeniseNeural` pinned default word/number
  voice; `fr-FR-EloiseNeural`/`fr-FR-HenriNeural` story cast), SSML locale, Cast/Cover/WordAudio/
  NumberAudio/ListeningGrader, pipeline/workers/seed generator/release/seeds/mix tasks, mobile
  `?language=fr` API support, media `fr/seed` public keys/manifest.
- French content fixture (offline): 520 dictionary entries / 4,685 forms
  (A1 271, A2 71, B1 54, B2 33, C1 47, C2 44), 19 stories (4/3/3/3/3/3) across 57 chapters /
  285 sentences / 2,975 tokens, 19 SVG covers, 1,516 MP3 clips (520 word, 369 number,
  285 French + 285 English sentence, 57 chapter) under `priv/static/uploads/fr/seed/`, plus
  `scripts/fr_build_content.py` and `scripts/fr_generate_audio.py`.
- Review fixes applied before PR: language-scoped lazy word-audio keys (prevents fr/es collisions
  on shared surfaces like `de`, `que`, `y`), normalized language filter handling, vocab reading-aid
  gate, aligned manifest prompt versions, deterministic prompt-export test, safer test cleanup.

## Verification
- `mix precommit` (compile warnings-as-errors, deps.unlock --unused, format, full suite):
  **1,885 tests, 0 failures, 1 excluded (`live_r2`)**.
- CI on PR #68: Format/compile/asset checks pass, Tests pass (4 checks, 0 failing).
- Manual/internal reviews: `reviews/elixir.md` (PASS WITH WARNINGS, all MAJOR fixed),
  `reviews/testing.md` (PASS WITH WARNINGS, MAJOR fixed), `reviews/security.md`
  (PASS WITH WARNINGS, MINOR fixed).

## PR review loop
- **Round 1** (baseline `2027-01-01T13:29:00Z`): watcher settled after CodeRabbit top-level summary
  comment; `threads: 0`, `reviews: 0`; CI green. No actionable findings; no replies/resolutions
  required. Details: `reviews/pr-round-1-feedback.json`, `reviews/pr-round-1-triage.md`.

## Deferred / follow-ups
- French production dictionary licensing/provenance can be expanded from permissive/CC BY-SA
  sources per `priv/data/fr/ATTRIBUTION.md` (bundled fixture is original curated content with
  deterministic frequency ordering, no external corpus).
- French custom/generated stories that use compounds like `aujourd'hui` / `peut-être` will split
  at apostrophe/hyphen by design (tokenizer keeps accents and splits those separators); future
  content expansion can add compound handling if desired.
- Manual browser/audio QA checklist for `/fr` added in `docs/MANUAL_VERIFICATION.md` §13.
