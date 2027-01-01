# Ship Report — Add Spanish Language

- PR: https://github.com/nathanmalishev/BornFluent/pull/63
- Branch: `spanish` (head 4f429705)
- Status: committed, pushed, PR opened, `ai-review-now` label applied.

## Delivered
- Spanish (`es`, CEFR A1–C2) language module, routes `/es`, onboarding/settings, reader/library/vocab/flashcards/car/community/custom, SEO/marketing/legal attribution.
- Content fixture: `priv/data/es/words.json` (549 entries, 3,971 forms), `priv/repo/seed_data/es/stories.json` (19 stories, 57 chapters, 285 sentences, 2,316 tokens), 19 SVG covers, 1,545 committed MP3 clips under `priv/static/uploads/es/seed/` (549 words, 369 numbers, 570 story sentences incl. English, 57 chapters). All word/number clips use pinned `es-ES-ElviraNeural`.
- Spanish tokenizer/validator/prompts/importer, `mix content.import_spanish`, language-aware pipeline/workers/release/seeds/mix tasks.
- Listening game + Number listening + Spot Your Number enabled for Spanish with CEFR levels, Spanish number words/audio, URL-driven state, browser es-ES fallback; tone guesser and pronunciation assessment remain Mandarin-only and feature-gated.
- Mobile API `?language=es`, per-language ContentIds/caches, media `es/seed`, CEFR level parsing, Spanish word-list validation.
- Scripts `scripts/es_build_content.py`, `scripts/es_generate_audio.py`.
- Docs updated (README, docs/CONTENT, MOBILE_API, DEPLOYMENT, MANUAL_VERIFICATION, AGENTS Iron Law, attribution pages, priv/data README/ATTRIBUTION).

## Verification
- `mix precommit` (compile warnings-as-errors, deps check, format, full test suite): **1,713 tests, 0 failures (1 excluded live_r2)**.
- `mix ecto.reset` on clean dev DB restored 156 Chinese + 19 Russian + 19 Spanish stories, imported 549 Spanish entries / 3,971 forms, linked all 549 Spanish word clips; `mix dev.seed` passed.
- Live server smoke: `/welcome` shows Spanish; `/api/v1/dictionary?language=es` returns `hola`/`hóla` with `es/seed/audio/words/...`; `/api/v1/catalog?language=es` returns 19 stories; `/api/v1/media-manifest?language=es` returns 1,564 keys.
- Specialist reviews (elixir/testing/security) run; actionable findings fixed (Spanish punctuation/combining marks, number spot duration estimate, release root linking, listening history arity/filter, Spanish number decimal parsing, vocabulary regex anchor, library CEFR level parsing, SpanishImport performance/atom safety, tone-color gating for non-tonal languages, Spanish pipeline/worker/mobile/media tests).

## Round outcomes
- Round 0: PR opened; CI format/compile and full Tests job passed on GitHub Actions (2m33s). CodeRabbit skipped automated review (large PR / comment limit); no AI review threads or comments to address. Local specialist reviews (elixir/testing/security) were run and all actionable findings fixed before push; verification re-run (`mix precommit`: 1,713 tests, 0 failures).
