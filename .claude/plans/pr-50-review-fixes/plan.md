# PR #50 Review Fixes Implementation Plan

**Input:** Unresolved review threads from https://github.com/nathanmalishev/BornFluent/pull/50
(17 inline CodeRabbit threads + 3 actionable review-summary architecture findings).

**Goal:** Resolve every open review finding without regressing the `/api/v1` mobile contract,
existing web app, or sync/account data integrity. All findings are covered; none are deferred.

**Definition of done:**
- All 17 inline threads' findings are fixed with regression tests.
- All 3 review-summary architecture findings are addressed (sync listening-miss ordering/race,
  monotonic revisions, media-manifest R2 readiness).
- `mix format --check-formatted`, `mix compile --warnings-as-errors`, focused tests, full
  `mix test`, `mix precommit`, and mobile contract suite (11/11) pass.

## Decisions

1. **Bounded integer parsing:** Share a bounded positive-integer parser (SQLite signed 64-bit max)
   for path IDs; `hsk_level` accepts only complete integer strings/ints 1..9, `max_story_tokens`
   only complete integer strings/ints; community `level` only passes `1..9` to the context.
2. **Sync revision:** Add a durable per-user sync revision row (migration) that increases on every
   sync/listening change and never depends on surviving row timestamps; `GET /sync` returns it even
   after deletions/empty listening misses.
3. **Listening queue ordering:** Add durable listening-clear tombstones + clear watermark; sync
   only replaces listening misses when the field is explicitly present (omitted/null = no-op),
   keeps resolved sentence IDs in the keep-set even if attributes are invalid, applies per-row LWW
   against miss timestamps/tombstones, and only performs destructive deletion/clear when
   `baseRevision` is current/authorized; grade/pass writes update the same ordering state. This
   gives sync and `/listening/grade` a shared ordering rule and prevents stale snapshots from
   reverting newer grades.
4. **Client LWW timestamps:** Add nullable `client_updated_at` columns to `user_word_progress` and
   `user_story_progress`; compare incoming `updatedAt` against it (fallback server `updated_at`) and
   return it as `updatedAt` while preserving server timestamps internally.
5. **Listening persistence:** Make miss increment an atomic upsert (`miss_count = miss_count + 1`)
   and return an error envelope if persistence fails instead of silently returning 200.
6. **Media redirect caching:** Keep immutable/bounded caching on actual 200/HEAD object responses,
   but return `Cache-Control: no-store` (or private max-age=0) on temporary 302 redirect responses.
7. **Media manifest readiness:** Track seed-asset publication readiness for remote storage. Local
   storage is ready immediately; production R2 advertises/serves media-manifest keys only after the
   boot seed-asset sync completes (else 503 + Retry-After), and warms the manifest cache afterward.
8. **Catalog cache invalidation:** Explicitly invalidate catalog cache on token mutations (including
   `Library.update_token/2`) in addition to the DB fingerprint; cover token field edits with tests.
9. **DevSeed community story:** Wrap request + story/tree creation in one transaction; return
   distinct community story statuses (`created` / `present` / `skipped_missing_content`); replace
   mismatched audio with clips that match the displayed Chinese/English text and token timings.

## Phases

### Phase 1 — Input validation, bounds, and parser error handling `[phoenix]`

- [x] **P1-T1 Validate custom story numeric fields and bound request path IDs** — covers threads #1 (`PRRT_kwDOWW0Hzs7IZgAt`), #2 (`PRRT_kwDOWW0Hzs7IZgAv` custom request ID part) — Done: Shared `Mobile.Params` bounded integer parser; numeric field validation rejects suffix/non-integer values; custom/practice/listening/community path IDs bounded.
  - Files: `lib/language_app_web/controllers/mobile/custom_story_controller.ex`, shared parser helper (e.g. `lib/language_app_web/controllers/mobile/params.ex` or private helper), tests `test/language_app_web/controllers/mobile/custom_story_controller_test.exs`
  - Validate `hsk_level` and `max_story_tokens`: accept integers or trimmed numeric strings only when `Integer.parse/1` consumes the entire string; reject `"1oops"`, `"90abc"`, floats/maps/lists with 422 `fields` (`hsk_level` / `max_story_tokens`). Preserve blank/default handling.
  - Bound `parse_positive_int` for `GET /custom/requests/:id` (and audit other mobile path-ID parsers, e.g. practice attempt/listening) so values above SQLite signed 64-bit max return 404/422 before `Repo.get`.
  - Tests: invalid numeric suffixes return 422 and do not create requests/charge credits; huge request ID returns 404 without DB error; valid integer/string inputs still succeed.

- [x] **P1-T2 Restrict community levels and normalize query-decoding errors** — covers threads #2 community-level part (`PRRT_kwDOWW0Hzs7IZgAv`), #6 (`PRRT_kwDOWW0Hzs7IZgA_`) — Done: Community levels restricted to nil/"1".."9"; MobileParsers rescues InvalidQueryError (400/414 + CORS); endpoint parses API params before dashboard logger.
  - Files: `lib/language_app_web/controllers/mobile/community_controller.ex`, `lib/language_app_web/plugs/mobile_parsers.ex`, tests `community_controller_test.exs`, `plumbing_test.exs`
  - In `level_param/1`, return only `nil` or `"1".."9"` (invalid/out-of-range/list/map → `"invalid"`/nil → empty result); never pass huge integers to `filter_hsk_level`.
  - In `MobileParsers.call/2`, rescue `Plug.Conn.InvalidQueryError` (including oversized-query status such as 414 if exposed by Plug) and return a mobile error envelope (`invalid_request`/`payload_too_large` as appropriate, preserving status) with CORS headers; ensure non-API paths keep existing behavior.
  - Tests: `?level=9223372036854775808`/`level[]=...` returns 200 empty; `GET /api/v1/catalog?x=%FF` returns mobile JSON envelope + CORS (400/414), not legacy `ErrorJSON`.

### Phase 2 — Media, cache invalidation, seed restore, content IDs, manifest readiness `[phoenix]` `[media]`

- [x] **P2-T1 Separate redirect caching from object caching** — covers thread #4 (`PRRT_kwDOWW0Hzs7IZgA2`) — Done: Remote media GET 302 now returns `Cache-Control: no-store`; HEAD/object policies unchanged.
  - Files: `lib/language_app_web/controllers/mobile/media_controller.ex`, tests `media_controller_test.exs`
  - Remote GET 302 responses use `Cache-Control: no-store` (or bounded short policy shorter than presigned lifetime), never immutable seed policy; 200/HEAD object responses keep existing immutable/bounded cache policies.
  - Tests: stub remote GET 302 has no-store/not immutable; HEAD 200 still has immutable/cache policy; Local 200/Range unchanged.

- [x] **P2-T2 Reset ContentIds cache even on partial seed restore failure** — covers thread #7 (`PRRT_kwDOWW0Hzs7IZgBD`) — Done: SeedManifest restore!/restore_missing! reset ContentIds cache in `after` on partial failures.
  - Files: `lib/language_app/content/seed_manifest.ex`, tests `test/language_app/content/seed_manifest_test.exs`, `content_ids_test.exs`
  - Wrap `restore!/2` and `restore_missing!/2` reductions in `try ... after LanguageApp.MobileAPI.ContentIds.reset() end` (or reset after every committed story) so committed first stories do not leave stale chapter/sentence mappings when a later story raises; preserve original exception.
  - Tests: force a second-story restore failure after first story commits; assert ContentIds cache is reset/rebuilds fresh mappings for first story's committed rows and original error propagates.

- [x] **P2-T3 Invalidate catalog cache on token updates** — covers thread #10 (`PRRT_kwDOWW0Hzs7IZgBM`) — Done: Library token create/update invalidate CatalogCache on success; catalog ETag/body regression tested.
  - Files: `lib/language_app/library.ex` (token mutations such as `update_token/2`), optional `lib/language_app/mobile_api/catalog_cache.ex`, tests `catalog_controller_test.exs` / `library_test.exs`
  - Add explicit catalog cache invalidation when existing tokens are edited (start_ms/end_ms/dictionary_entry_id/etc), in addition to count/max-id fingerprint; ensure restore paths also invalidate.
  - Tests: update an existing token field without changing row counts/max ID; next catalog request returns updated token and new ETag/body (not 304/old cache).

- [x] **P2-T4 Align ContentIds saved DB counts with refresh count queries** — covers thread #11 (`PRRT_kwDOWW0Hzs7IZgBU`) — Done: ContentIds db_counts use current_db_count query scope for seed chapters/sentences; extra rows no longer cause reload loops.
  - Files: `lib/language_app/mobile_api/content_ids.ex`, tests `content_ids_test.exs`
  - Store `db_counts` using the same query scope as `current_db_count/1` (all seed chapters/sentences, not only manifest-mapped rows), separate mapped-row counts if needed; ensure misses do not repeatedly reset/rebuild when extra non-manifest rows exist.
  - Tests: add extra chapter/sentence under a seed story outside manifest; repeated misses do not trigger perpetual cache reloads; mapped seed lookups still work.

- [x] **P2-T5 Gate advertised media inventory on remote seed readiness and warm manifest** — covers review-summary finding S3 (media manifest advertises packaged inventory before R2 objects are downloadable) — Done: SeedReadiness gates remote media manifest 503/Retry-After until Release sync succeeds; MediaManifest.warm and boot wiring added.
  - Files: `lib/language_app/release.ex`, `lib/language_app/application.ex`, `lib/language_app/mobile_api/media_manifest.ex`, `lib/language_app_web/controllers/mobile/catalog_controller.ex`, optional readiness module (`lib/language_app/mobile_api/seed_readiness.ex`), tests `media_manifest_test.exs`, `release_test.exs`
  - Track seed-asset sync readiness for remote storage (Local/dev/test ready immediately). On production R2, set unready at boot until `Release.sync_seed_assets_safely/0` finishes successfully; on failure remain unready/log.
  - `GET/HEAD /api/v1/media-manifest` returns 503 `media_unavailable` (with `Retry-After`) while remote seed assets are not ready, instead of advertising keys whose R2 objects may be missing; after readiness, build/warm manifest cache in background before/after serving (avoid 15s first request).
  - Tests: stub remote adapter readiness false → 503 envelope/CORS/HEAD no body; mark ready → manifest 200; Local always 200; warm task/cache reset hooks deterministic.

### Phase 3 — Sync and listening data integrity `[ecto]`

- [x] **P3-T1 Make listening miss increments atomic and surface persistence failures** — covers thread #3 (`PRRT_kwDOWW0Hzs7IZgAy`) — Done: Listening miss writes use atomic ON CONFLICT increment; controller maps persistence/validation failures to safe 503; concurrent grade test added.
  - Files: `lib/language_app/library/listening_misses.ex`, `lib/language_app_web/controllers/mobile/listening_controller.ex`, tests `test/language_app/library/listening_misses_test.exs`, `listening_controller_test.exs`
  - Replace read-modify-write miss update with atomic upsert/increment (`insert_all`/`on_conflict` SQL update incrementing `miss_count`, updating `last_score`/`last_missed_at`) so overlapping failed grades preserve both increments; handle unique/insert races.
  - In controller, check `record_result/4` result before returning 200; on changeset/persistence error return a safe error envelope (503/500 generic) without leaking internals; tests overlapping grades converge to count 3 and injected persistence failure does not return 200.

- [x] **P3-T2 Persist monotonic sync revision surviving deletions** — covers thread #5 (`PRRT_kwDOWW0Hzs7IZgA7`) and supports S2 — Done: Added durable user_sync_revisions migration/module; SyncRevision.current/bump wired into MobileJSON, sync, listening grades.
  - Files: new migration `priv/repo/migrations/*_create_user_sync_revisions.exs`, new module `lib/language_app/mobile_api/sync_revision.ex` (or in `sync.ex`), `lib/language_app_web/mobile_json.ex`, `lib/language_app/mobile_api/sync.ex`, `lib/language_app_web/controllers/mobile/listening_controller.ex`, tests `sync_controller_test.exs`
  - Create per-user revision table (unique user_id, revision integer, clear watermark/timestamps); lazily initialize from existing max timestamps; `bump/1` atomically increments in the same transaction as sync/listening writes; `current/1` returns durable revision (never decreases when rows are deleted).
  - Use durable revision in `MobileJSON.revision/1`; bump on sync mutations and listening grade pass/fail/clear.
  - Tests: revision increases after clearing listening misses / deleting rows and stays >= previous even when no rows remain; repeated GET stable; new user starts >=0.

- [x] **P3-T3 Fix sync listening-miss presence, keep-set, LWW ordering, and shared grade race** — covers threads #12 (`PRRT_kwDOWW0Hzs7IZgBW`), #14 (`PRRT_kwDOWW0Hzs7IZgBe`), review-summary S1 and S2 — Done: Listening tombstones/clear watermark + baseRevision-gated destructive snapshots; omitted/null no-op; keep-set/LWW ordering shared with grades.
  - Files: migration for listening tombstones/clear state (or separate migration), `lib/language_app/mobile_api/sync.ex`, `lib/language_app/library/listening_misses.ex`, `lib/language_app_web/mobile_json.ex`, tests `sync_controller_test.exs`, `listening_misses_test.exs`, `listening_controller_test.exs`
  - Presence: distinguish `listeningMisses` omitted/null (no-op preserving all rows) from explicit list; explicit `[]` clears only when destructive snapshot is authorized (`baseRevision` current/valid).
  - Keep-set: resolve sentence IDs before attribute validation; invalid miss rows are skipped for update but keep existing rows (not deleted); unknown sentence IDs skipped without crashing; explicit snapshot with invalid row for existing sentence preserves existing.
  - Ordering: per-row LWW using incoming `lastMissedAt` vs existing miss timestamp and clear tombstone; add tombstones/clear watermark on grade pass or authorized clear; stale snapshot rows cannot restore cleared misses or delete newer grades. Destructive deletion/clear requires `baseRevision` to match/current durable revision; legacy `baseRevision: 0` skips destructive deletions rather than clobbering newer data; row upserts still LWW.
  - Shared authority: `ListeningMisses.record_result` and sync bump same durable revision/markers inside transactions; concurrent/newer grade survives older sync snapshot replay.
  - Tests: omitted/null preserves; explicit [] with current baseRevision clears; stale baseRevision clear no-op; invalid row preserves existing; stale snapshot after pass/newer fail cannot revert/delete; unknown IDs skipped; mixed snapshot valid/invalid counts/state correct.

- [x] **P3-T4 Skip invalid story progress rows instead of rolling back whole sync** — covers thread #13 (`PRRT_kwDOWW0Hzs7IZgBd`) — Done: percentComplete validated as 0..100 number; invalid rows skipped; per-row Ecto error guards return 200 without rollback.
  - Files: `lib/language_app/mobile_api/sync.ex`, tests `sync_controller_test.exs`
  - Validate `percentComplete` type/range before attrs write (accept number 0..100; null/non-number/out-of-range → skip row). Also ensure no DB constraint exception can escape per-row processing; catch/skip changeset/DB errors where appropriate.
  - Tests: mixed payload with valid settings/word/story/progress + one `percentComplete: null` row commits valid updates, skips invalid row, returns 200 without rollback; all-invalid rows skip.

- [x] **P3-T5 Retain client write timestamps for LWW checks** — covers thread #15 (`PRRT_kwDOWW0Hzs7IZgBh`) — Done: Added client_updated_at columns/schema fields; sync LWW compares and persists client timestamp; serializer prefers it with legacy fallback.
  - Files: migration adding `client_updated_at` to `user_word_progress` and `user_story_progress`, schemas `user_word_progress.ex` / `user_story_progress.ex`, `lib/language_app/mobile_api/sync.ex`, `lib/language_app_web/mobile_json.ex`, `lib/language_app/library.ex` (story progress write path), tests `sync_controller_test.exs`
  - Compare incoming `updatedAt` against stored `client_updated_at || updated_at`; persist incoming client timestamp for applied word/story rows (without overwriting server `updated_at` semantics); serializer returns `updatedAt` from client timestamp when present.
  - Tests: delayed snapshots 10:00/10:01 arriving out of order (server receipt 12:00) accept newer 10:01 and reject older 10:00 for both word and story progress; legacy rows fallback to server updated_at.

### Phase 4 — DevSeed and test isolation `[seed]` `[phoenix]`

- [x] **P4-T1 Make community seeding transactional and distinguish skipped vs present** — covers threads #8 (`PRRT_kwDOWW0Hzs7IZgBI`), #16 (`PRRT_kwDOWW0Hzs7IZgBi`) — Done: DevSeed community story writes in one transaction with injectable hook; statuses created/present/skipped_missing_content; mix task output distinct.
  - Files: `lib/language_app/dev_seed.ex`, `lib/mix/tasks/dev.seed.ex`, tests `test/language_app/dev_seed_test.exs`
  - Wrap community writer request (including credit debit/request row via context), story/chapter/sentence/token tree, publish, and attach/publish request in one retryable transaction; handle missing dictionary entries as explicit `skipped_missing_content` status; return report field and task output distinct statuses (`community story seeded` vs `present` vs `skipped (missing content)`).
  - Tests: injected second-half failure rolls back debit/request/story so retry succeeds; `--no-content` without 谢谢/老师 reports skipped (not present); idempotent rerun reports present.

- [x] **P4-T2 Match seeded community story text/tokens/audio** — covers thread #9 (`PRRT_kwDOWW0Hzs7IZgBL`) — Done: Community story now uses manifest-consistent 你好！/你/好 tokens, timings, cover/title/cast and audio keys; README updated.
  - Files: `lib/language_app/dev_seed.ex`, tests `test/language_app/dev_seed_test.exs`, README/docs if seeded story title/word list changes
  - Seed community story using manifest-consistent content whose committed seed clips actually match: e.g. one-sentence “你好！” from manifest story 1 with matching `你`/`好` tokens, timings, sentence/english/chapter audio keys (point chapter audio to matching clip or seed a matching multi-sentence tree), and recognized request word list; update cover/title/cast accordingly.
  - Tests: seeded story text, token surfaces/offsets, audio keys exist and correspond to same manifest sentence/clip; community API serialization shows matching tokens/audio; request word list recognized.

- [x] **P4-T3 Isolate MOBILE_PUBLIC_BASE_URL in tests** — covers thread #17 (`PRRT_kwDOWW0Hzs7IZgBl`) — Done: ConnCase isolates MOBILE_PUBLIC_BASE_URL per test (delete + restore); verified with env preset externally.
  - Files: `test/language_app_web/mobile_json_test.exs` (and any other environment-sensitive test setup)
  - Save/delete `MOBILE_PUBLIC_BASE_URL` in module-level setup and restore on exit; remove implicit dependency from story URL assertions; keep override test responsible for its own env setup/restore.
  - Tests pass with env unset and with env preset externally; override test still verifies precedence.

### Phase 5 — Final verification `[phoenix]`

- [x] **P5-T1 Run focused tests, full suite, precommit, and contract suite** — Done: Full `mix precommit` 1365 tests passed; mobile contract suite 11/11 passed against seeded local server.
  - Run focused tests after each phase/task; then `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test` (full), `mix precommit`.
  - Run mobile contract suite against a local Phoenix seeded server:
    1. In terminal 1 from this repository: `mix dev.seed`, then `PRACTICE_ENABLED=false PORT=4010 mix phx.server` (keep running in foreground).
    2. In terminal 2 from the separate mobile checkout (`/Users/nathan/coding/language_device/app`): `API_BASE_URL=http://localhost:4010 npm run test:contract`, expecting 11/11.
    3. Stop the server in terminal 1 when finished.
  - Confirm no regressions in `ErrorJSON`, web auth/practice/LiveView, seed tests, and `release_test`.

## Verification Tiers

- Per-task: `mix format --check-formatted <changed_files>` + `mix compile --warnings-as-errors`; focused affected tests.
- Per-phase: focused tests + `mix credo --strict` if available.
- Final: full `mix test`, `mix precommit`, mobile contract suite 11/11.

## Risks / self-check (deep)

1. **Could durable revision/tombstone migrations break existing production SQLite data or sync clients?** Mitigate with additive nullable/defaulted tables/columns, lazy initialization from existing timestamps, explicit migration tests, and compatibility handling for legacy `baseRevision: 0` (no destructive listening clear; row upserts LWW). Run migration tests and full sync/listening suite.
2. **Could stricter numeric/type validation claim valid app payloads?** Accept both integers and complete numeric strings for story settings, keep blank/default behavior, and verify against existing mobile contract payloads/tests.
3. **Could media readiness gating break Local/dev/test or contract suite?** Local adapter reports ready immediately; readiness gate only applies to remote storage and resets in tests via deterministic hook; keep 11/11 contract run green.
