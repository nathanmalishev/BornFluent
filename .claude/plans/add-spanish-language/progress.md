# Progress — Add Spanish

- Implemented core language module/registry/routes/helpers/settings/onboarding/layouts/SEO/legal
  and feature gating for game/practice views.
- Implemented Spanish content engine: Tokenizer.Spanish, Validator.Spanish, Prompts.Spanish,
  SpanishImport + `mix content.import_spanish`; generalized pipeline/workers/release/seeds/mix
  tasks and Speech/Cast/Cover/WordAudio.
- Authored Spanish fixture: 549 words / 3,971 forms, 19 stories (57 chapters, 285 sentences,
  2,316 tokens), 19 SVG covers, and 1,545 committed audio clips (549 words, 369 numbers,
  570 story sentence clips incl. English, 57 chapters) under `priv/static/uploads/es/seed/`.
- Enabled listening game + number listening + Spot Your Number for Spanish (tone guesser and
  pronunciation assessment remain Mandarin-only and gated off); added Spanish numbers/audio.
- Added mobile API support (`?language=es`), ContentIds/Cache/MediaManifest es support,
  CEFR level parsing, Spanish word-list validation, and media `es/seed` handling.
- Added tests across registry/onboarding/switching/settings, content pipeline/fixture/audio,
  listener/number games (URL/restore), mobile API/media/IDs, release/seeds, mix tasks; fixed
  review findings from elixir/testing/security reviews.
- Verified: clean `mix ecto.reset` seeds Chinese + Russian + Spanish; `mix dev.seed`; live
  server smoke (`/welcome` es option, `/api/v1/dictionary?language=es`,
  `/api/v1/catalog?language=es`, `/api/v1/media-manifest?language=es` 1564 keys).
- `mix precommit` passed: 1,713 tests, 0 failures (1 excluded `live_r2`).
