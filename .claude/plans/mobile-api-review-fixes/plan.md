# Mobile API Review Fixes Implementation Plan

**Input:** Review findings in `.claude/plans/mobile-api/plan.md` worktree review (current uncommitted mobile API changes).
**Scope:** Five findings (four warnings, one suggestion) from `/skill:phx-review`; no new features or contract changes.

## Goal

Harden the `/api/v1` mobile API against malformed input (no 500s / silent defaults), remove introduced N+1 query paths, and make production R2 media `HEAD` method-safe while preserving all existing mobile contract behavior (`11/11` contract tests, full ExUnit suite, `mix precommit`).

**Definition of done:**
- Malformed query/body types return contract-compliant envelopes or empty 200 previews; never 500.
- Community/custom story serialization does not issue per-chapter/sentence/entry DB queries.
- Remote media `HEAD` does not redirect to a GET-only presigned URL; stub/R2 tests cover GET redirect vs HEAD headers.
- Focused regression tests for every finding pass; full suite + `mix precommit` pass; existing mobile contract suite still passes if re-run.

## Decisions

1. **Level query param:** Non-binary/non-string `level` values (including `?level[]=...` and `?level[x]=...`) map to an invalid level string or `nil`, yielding an empty list rather than reaching `CustomStories.filter_hsk_level/2` with a list/map.
2. **Custom request field types:** `create` validates `kind`/`format`/`title`/`prompt`/`word_list_text`/`word_list` types before calling `CustomStories.create_request/3`; non-string non-nil values return 422 `validation_error` with the corresponding field instead of raising or silently defaulting through `normalize_attrs/1`.
3. **Word-list preview types:** `POST /custom/word-list/validate` safely filters non-binary list elements and treats non-string/non-list input as empty; it remains a 200 preview endpoint.
4. **ContentIds refresh:** Keep inbound refresh-on-miss behavior (e.g., dictionary/sentence lookup after DB change) but guard it so at most one DB count check is performed per cache generation/request, and short-circuit outbound non-seed chapter/sentence translation without an aggregate query. Keep `reset/0` as the canonical invalidation hook.
5. **Community `created_at`:** Batched enrichment always supplies `:created_at` (including `nil`) from the batched request map; serializer does not fall back to per-entry `CustomStories.get_request_by_story_id/1`.
6. **Remote media HEAD:** GET continues to return a presigned GET redirect (Range handled by R2 target); HEAD/remote metadata uses an adapter `head/2` capability (R2 already has `head/2`; extend `StorageStub` for tests) to return status/headers (`Content-Type`, `Content-Length`, `Accept-Ranges`, `Cache-Control`, `ETag`) with no body and no GET-signed redirect. Document native-player verification in module docs.

## Phases

### Phase 1 — Malformed input hardening `[phoenix]`

- [x] **P1-T1 Harden community `level` query handling + regression tests** — done: level_param maps non-binary list/map to invalid level (empty 200), tests for level[]/level[x] on stories+liked
  - Files: `lib/language_app_web/controllers/mobile/community_controller.ex`, `test/language_app_web/controllers/mobile/community_controller_test.exs`
  - `level_param/1`: only return trimmed binaries (with `all`/blank → `nil`); for lists/maps/other values return an invalid string (or `nil`) so context returns empty results instead of raising.
  - Tests: `?level[]=1&level[]=2` and `?level[x]=1` on `GET /community/stories` and `/community/liked` return 200 with arrays/empty lists and never 500; valid `1`/`all`/omitted behavior unchanged.

- [x] **P1-T2 Harden custom request and word-list validation JSON field types + regression tests** — done: custom create validates string/word-list JSON field types (422 fields), WordListValidation ignores non-string list elements safely; regression tests
  - Files: `lib/language_app_web/controllers/mobile/custom_story_controller.ex`, `lib/language_app/mobile_api/word_list_validation.ex`, tests `test/language_app_web/controllers/mobile/custom_story_controller_test.exs`
  - In `build_create_attrs/1`: validate optional string fields (`kind`, `format`, `title`, `prompt`) and `word_list_text`/`word_list` types; non-string values that are not `nil` → 422 `validation_error` fields matching the request field (keep blank-string normalization behavior where appropriate). Remove unsafe `to_string(params["kind"])` coercion; compare only when binary.
  - In `WordListValidation.blank_input?/1`: replace `to_string/1` on arbitrary list elements with safe binary trimming/filtering; non-binary elements ignored so `{"text": [{}]}` returns empty preview 200.
  - Tests: `kind`/`format` as object/array/integer → 422 fields (not 500/default); `title`/`prompt` as object → 422; `{"text": [{}]}` and `{"text": [123, {}]}` return 200 empty/valid preview; valid string behavior unchanged.

### Phase 2 — Query efficiency `[ecto]`

- [x] **P2-T1 Remove per-object DB count queries from ContentIds misses + tests** — done: ContentIds custom outbound short-circuits without refresh queries; inbound refresh guarded per cache generation/process; telemetry tests assert 0 outbound aggregate queries and 1 per repeated inbound misses
  - Files: `lib/language_app/mobile_api/content_ids.ex`, `lib/language_app_web/mobile_json.ex`, tests `test/language_app/mobile_api/content_ids_test.exs`, `test/language_app_web/controllers/mobile/community_controller_test.exs`
  - Refactor `maybe_refresh/1` usage so custom/non-seed chapter/sentence lookups do not call `Repo.aggregate`; share/limit inbound refresh-on-miss checks per cache generation/request (or make outbound custom paths return `nil` directly without refresh).
  - Keep `reset/0` working and retain/update existing "refreshes once on miss after DB changes" test to reflect the new bounded behavior.
  - Add test/proof that serializing a community story with multiple chapters/sentences or resolving unknown IDs does not issue one aggregate query per miss (e.g., count Ecto queries via telemetry/Repo logging in test or expose/assert a refresh-check counter).

- [x] **P2-T2 Batch community `created_at` always and remove serializer fallback query + tests** — done: community enrich always supplies batched created_at from published_at/request map; serializer no longer queries per entry; tests for request fallback and <=2 batched request queries
  - Files: `lib/language_app_web/controllers/mobile/community_controller.ex`, `lib/language_app_web/mobile_json.ex`, tests `test/language_app_web/controllers/mobile/community_controller_test.exs` / `test/language_app_web/mobile_json_test.exs`
  - `enrich_entries/1` always puts `:created_at` (value from published_at or batched request inserted_at, or `nil` sentinel); `MobileJSON.community_entry/2` uses the provided value (and story.published_at) without calling `CustomStories.get_request_by_story_id/1` per entry. Keep existing `created_at` output for normal stories.
  - Tests: multiple published custom stories with nil `published_at` / missing request do not issue per-entry request queries; fallback timestamp when request exists still matches request inserted_at.

### Phase 3 — Remote media HEAD safety `[phoenix]`

- [x] **P3-T1 Make remote media HEAD method-safe + stub tests + documentation** — done: CaptureRequestMethod plug, Storage.head/2 capability, R2/stub HEAD metadata path, GET redirect unchanged, tests for remote HEAD 200/404/503 no redirect
  - Files: `lib/language_app_web/controllers/mobile/media_controller.ex`, optional storage capability helper (`lib/language_app/storage.ex` / `lib/language_app/storage/r2.ex`), `test/support/storage_stub.ex`, tests `test/language_app_web/controllers/mobile/media_controller_test.exs`
  - Split remote handling by request method: GET keeps presigned GET 302 redirect; HEAD uses adapter `head/2` (R2 existing `head/2`; extend stub adapter with `head/2`) to return 200 metadata headers/no body (`Content-Type` derived from key/path, `Content-Length`, `Accept-Ranges: bytes`, cache-control, `ETag` if present) or 404 envelope on `:missing`; no GET-signed redirect for HEAD.
  - Update module docs noting chosen behavior and native Range/HEAD verification for production R2.
  - Tests: stub adapter GET still 302; HEAD returns 200 headers with empty body and no `location`; missing HEAD returns 404 envelope; Local HEAD/Range/416/CORS tests remain green.

### Phase 4 — Final verification `[phoenix]`

- [x] **P4-T1 Run focused + full verification and mobile contract suite** — done: format/compile/precommit pass; full mix test 1340 tests, 0 failures (1 excluded live_r2); mobile contract suite 11/11 passed
  - Run affected tests per phase, then `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `mix precommit`.
  - Re-run `mix dev.seed` + `PRACTICE_ENABLED=false PORT=4010 mix phx.server` + mobile contract suite in `/Users/nathan/coding/language_device/app` (`API_BASE_URL=http://localhost:4010 npm run test:contract`) to confirm 11/11 still passes; clean up server.

## Verification Tiers

- Per-task: `mix format --check-formatted <changed_files>` + `mix compile --warnings-as-errors`; focused `mix test test/...`.
- Per-phase: focused tests + `mix credo --strict` if configured/available.
- Final: full `mix test`, `mix precommit`, mobile contract suite (11 passed).

## Risks / self-check

1. **Could the ContentIds refresh change break existing cache tests or stale-cache behavior?** Mitigation: keep `reset/0` called by seed restore and update the existing refresh-on-miss test to assert bounded refresh; add a new test that custom chapter/sentence serialization does not perform one aggregate per object.
2. **Could stricter create field type validation reject existing valid app payloads?** Mitigation: only reject non-binary values for fields the app sends as strings; keep blank-string normalization and null title/prompt behavior unchanged; run full custom story tests + contract suite.
3. **Could HEAD metadata differ from Local headers/status?** Mitigation: reuse same MIME/cache helpers and assert headers in stub and Local tests; return 404 envelope for missing remote objects; document manual native verification for R2 Range/HEAD.
