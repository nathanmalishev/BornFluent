# Plan — Add Spanish (`es`)

Goal: full Spanish study-language parity with Russian/Chinese where applicable, including:
Spanish content (dictionary + inflected forms + 19 CEFR seed stories A1–C2 + audio for words,
numbers, sentences/chapters), web `/es` routes/onboarding/settings/reader/vocab/flashcards/car
mode/custom/community, mobile API `?language=es`, and the listening + number games enabled for
Spanish (toque guesser/practice remain Mandarin-only).

## Phase 1 — Core language plumbing
- [ ] P1-T1 Add `Languages.Spanish` (es-ES, CEFR 1..6, features: reading aid stress marks,
      listening_game true, number_games true, tones/tone_guesser/assessment false; voices
      Elvira/Ximena/Alvaro, pinned default Elvira) and register normalize aliases.
- [ ] P1-T2 Relax `~w(zh ru)` validations in settings/story/dictionary_entry/custom request;
      update LanguageHelpers, router `/es` pipeline+session, AdminRoutes reserved prefix.
- [ ] P1-T3 Add Spanish to welcome/settings chooser, layouts/SEO/marketing/legal attribution.
- [ ] P1-T4 Add Spanish copy/branches in library, custom story, vocab, reader components,
      car mode, feature-gate all game/practice LiveViews by `@language_features`.
- [ ] P1-T5 Speech Spanish voices/default/validation/normalize + Practice.WordAudio locale,
      Cast Spanish roles, Cover es defaults, SeedAssets/SeedManifest es roots/paths.

## Phase 2 — Spanish content engine
- [ ] P2-T1 `Content.Tokenizer.Spanish` (Latin/accents/ñ scanner, accent-preserving normalize,
      dictionary+forms index filtered language_code "es").
- [ ] P2-T2 `Content.Validator.Spanish` + `Content.Prompts.Spanish` + `ListeningGrader` es branch.
- [ ] P2-T3 `Content.SpanishImport` + `mix content.import_spanish`; language-aware pipeline/workers/
      seed generator/release/seeds/mix tasks (generate/publish/word audio/number audio).

## Phase 3 — Spanish content fixtures + audio
- [ ] P3-T1 Curated `priv/data/es/words.json` (~450+ entries A1–B2/C with forms, ranks, English
      glosses, stress-marked readings) + `priv/data/es/ATTRIBUTION.md`.
- [ ] P3-T2 19 curated Spanish seed stories (levels 1..6 distributed 4/3/3/3/3/3) in
      `priv/repo/seed_data/es/stories.json` with tokens/readings/covers/word_audio.
- [ ] P3-T3 Generate compliant Spanish audio (pinned Elvira for all word/number clips; story
      cast es-ES voices) under `priv/static/uploads/es/seed/`; verify keys/restore/coverage.

## Phase 4 — Games + mobile + content IDs
- [ ] P4-T1 Listening game: language-scoped rounds/misses/history/counts/levels, feature gate,
      CEFR labels, `/es` paths, browser TTS es-ES locale, Spanish UI copy.
- [ ] P4-T2 Number games: Spanish number words/parse/match/variants, language-aware NumberAudio
      keys/voice/prefix, Spanish pregen clips, feature gates/UI/audio; update mix task.
- [ ] P4-T3 Mobile API: ContentIds es paths/cache/IDs, CatalogCache, MediaManifest es root,
      MediaController `es/seed` public keys, Params language-aware level parsing, word list
      validation Latin, mobile custom/listening/practice checks.
- [ ] P4-T4 Update `test/fixtures/legacy_mobile_story_order.json` with `"es"` slugs (append-only).

## Phase 5 — Tests, docs, verification
- [ ] P5-T1 Add Spanish tests: import/content/tokenizer/validator/prompts/speech, language
      registry, onboarding/switch/URL reload, reader/vocab/flashcards/car/custom, listening &
      number games (URL/reload), mobile API/IDs/media, release/seeds, mix tasks.
- [ ] P5-T2 Update docs: README, AGENTS Iron Law (Spanish voice), docs/CONTENT, MOBILE_API,
      DEPLOYMENT, MANUAL_VERIFICATION, attribution pages.
- [ ] P5-T3 Run focused tests, `mix setup` seed smoke on clean DB, `mix precommit` full suite.
- [ ] P5-T4 Review diff, self-review with specialists, fix findings, commit/push/PR loop.
