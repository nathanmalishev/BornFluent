# Plan — Add French (`fr`)

Goal: full French study-language parity with Spanish (the most recent European language),
adapted for French (CEFR A1–C2, no tones/stress marks; listening + number games enabled;
custom stories + car mode enabled; practice/assessment and tone guesser remain Mandarin-only).

## Phases
- [x] P1 Core language module, registry, routes, helpers, settings/onboarding, layouts/SEO/legal.
- [x] P2 Content engines: Tokenizer.French, Validator.French, Prompts.French, FrenchImport + mix task,
      Numbers.French; Speech voices/SSML, Cast/Cover/WordAudio/Numbers/NumberAudio/ListeningGrader.
- [x] P3 French content fixtures: curated dictionary + 19 CEFR seed stories (4/3/3/3/3/3) + covers,
      audio for words/numbers/stories under `priv/static/uploads/fr/seed/`, attribution.
- [x] P4 Feature plumbing: pipeline/workers/seed generator/release/seeds/mix tasks/content IDs/
      media manifest/catalog cache/word list validation/word pools/vocabulary.
- [x] P5 Web + mobile surfaces: LiveViews, games language-scoping, mobile `?language=fr`,
      media controller public keys, feature gates.
- [x] P6 Tests + docs: mirror Spanish test coverage for French, docs/README/AGENTS/attribution,
      update invalid-language fixtures that used `fr` as an unsupported code.
- [x] P7 Full verification (`mix precommit`), review, commit/push/PR + AI review loop.

## Non-goals / ignored (does not apply to French)
- Tone colors/tone guesser, Mandarin pronunciation assessment/practice.
- Stress-mark reading aid (French has no written stress marks; reading aid disabled).
