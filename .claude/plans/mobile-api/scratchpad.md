# Mobile API (/api/v1) — Research Scratchpad

Input: `docs/MOBILE_API.md` (detailed contract spec; supersedes `/Users/nathan/coding/language_device/docs/MOBILE_API_PLAN.md`)
Depth: deep (new API surface, auth tokens, ID translation, media, sync, CORS, seed parity, contract suite)
Split decision: single plan (shared auth/envelope/ContentIds foundations + global contract suite)

## Concern tracks

- [x] T1 Auth & tokens: `Accounts`, `UserToken` schema, session token helpers, `RateLimiter`, Turnstile usage, registration flow
- [x] T2 Content IDs & media: `SeedManifest`, story/chapter/sentence/dictionary schemas/fields, `WordAudio`, `Storage`/`Local`/`R2`, `UploadController` range handling, seed files presence
- [x] T3 Sync & persistence: `Settings`/`UserSettings`, `Vocabulary`/`UserWordProgress`/categories, `Library`/`UserStoryProgress`, `ListeningMisses`, schema fields & changesets
- [x] T4 Community/custom/listening: `CustomStories` API + `Request` schema/changeset/status fields, `Vote`, `GenerateStoryWorker`, `ListeningGrader`, story tree preloads/queries
- [x] T5 Practice: `PracticeController` validation & errors, `Practice` API/adapters/attempts/`result_for_attempt`
- [x] T6 Router/config/tests/seed: router pipelines & route layout, endpoint config, `DevSeed`, `mix.exs` aliases/precommit, test helpers & existing controller test patterns, mobile contract test file

## Evidence files

- research/T1-auth.md
- research/T2-content-media.md
- research/T3-sync.md
- research/T4-community-custom-listening.md
- research/T5-practice.md
- research/T6-router-tests-seed.md

## Key decisions / dead-ends (running log)

- Token hashing: hash raw 32 random bytes (consistent with session tokens); doc snippet inconsistency noted.
- No migration needed for mobile tokens/sync/custom requests — reuse `users_tokens` (`context: "mobile_api"`), existing progress/settings/miss tables; Request already has all fields.
- Custom request expects `word_list` (not `word_list_text`); controller parses. `create_request/3` already enforces terms/credits/filtering/Oban; `enqueue_failed` rolls back credits.
- Community context entries lack `created_at` and full sentence/token preloads; enrich batched (avoid N+1). `list_community_hsk_levels/0` returns levels only; API must compute counts.
- `ListeningMisses.record_result/4` unsuitable for sync snapshot replace; use direct transactional upsert/delete. `list_focus_sentence_ids/3` filters unpublished/custom and non-blank; used for `/listening/misses`.
- Practice `assess_*` payload lacks `chart`/`dictionary_entry_id`; load saved attempt + `Practice.result_for_attempt/1`, translate IDs, wrap `{attempt_id, result}`. Disabled mobile code is `assessment_unavailable` (after basic field validation).
- Word-list validation: existing `WordPool.parse` drops non-Han tokens; add API-level validation helper for `unrecognized` parity without changing LiveView behavior.
- Media: public route must allow seed keys + published custom referenced keys; no auth; immutable caching; R2 adapter lacks Range streaming (add ranged proxy or presigned redirect). Media manifest must be lazily cached (14,945 files / ~226 MB).
- DevSeed lacks `demo` and published community story; existing story-progress selection uses query order (not manifest 1/2) — select by cover key. Guard seeding for dev/test only.
- Contract env risk: `.env` TONEPERFECT_API_KEY enables practice in dev; run contract with `PRACTICE_ENABLED=false` for deterministic 503 branch; ExUnit covers enabled path with Assessment.Fake.
- Framework parser/NoRoute errors use legacy `ErrorJSON`; add API-aware parser wrapper + `/api/v1/*path` catch-all while keeping web tests green.

