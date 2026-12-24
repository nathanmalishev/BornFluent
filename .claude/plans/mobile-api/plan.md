# Mobile App API (`/api/v1`) Implementation Plan

**Input spec:** `docs/MOBILE_API.md` (detailed contract; supersedes `/Users/nathan/coding/language_device/docs/MOBILE_API_PLAN.md`)
**Reference implementation / tests:** `/Users/nathan/coding/language_device/api-mock/` and `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`
**Research evidence:** `.claude/plans/mobile-api/research/T1-auth.md` … `T6-router-tests-seed.md`

## Goal

Add a bearer-authenticated JSON API under `/api/v1` that serves the BornFluent Capacitor mobile app (accounts, catalog/dictionary, public media with Range, sync backup/restore, community, custom story generation, listening grading, speaking assessment) **without changing or breaking the existing web LiveView app, session-cookie auth, web `/practice/assess`, `/uploads/*`, or health endpoints**.

**Definition of done:**
- Mobile contract suite (`npm run test:contract` in `/Users/nathan/coding/language_device/app`) passes against Phoenix (`11 passed`).
- ExUnit tests for every endpoint, `ContentIds`, sync, community/custom, listening, practice, media/Range/CORS, and seed parity pass.
- Existing web test suite + `mix compile --warnings-as-errors` + `mix format --check-formatted` + `mix precommit` pass.
- Dev/test seed provides `demo`/`password1234`, seeded progress, and a published community story; no demo credentials in production.

## Depth / routing

Depth: **deep** (new API surface, auth token lifecycle, cross-system ID translation, media/Range, sync persistence, Oban-backed custom stories, seed parity, external contract suite).
Split: **single plan** — every endpoint depends on the same four foundations (bearer auth, error envelope/CORS, `ContentIds`, serializers) and the acceptance suite is global. Phases are ordered so each is independently testable and the contract suite can be run once Phase 7 lands.

## Decisions (from spec recommendations + research)

1. **Router/controller layout**: new `:mobile_api` and `:mobile_api_auth` pipelines (no `:browser`, no session, no CSRF, no `accepts ["json"]` for media). Controllers under `lib/language_app_web/controllers/mobile/` (`LanguageAppWeb.Mobile.AuthController`, `MeController`, `CatalogController`, `MediaController`, `SyncController`, `CommunityController`, `CustomStoryController`, `ListeningController`, `PracticeController`). `GET/HEAD /api/v1/media/*key` mounted in a CORS-only scope. Add `/api/v1/*path` catch-all returning JSON envelopes for unknown routes/methods and an explicit `OPTIONS` handler for all `/api/v1` paths. Leave `/health`, `/ping`, `/uploads/*`, web `/practice/assess`, and all LiveViews untouched.
2. **Bearer tokens**: reuse `users_tokens` with `context: "mobile_api"`, no migration. Generate 32 random bytes → raw token `Base.url_encode64(raw, padding: false)`, store `SHA-256(raw bytes)` (same convention as session tokens; guard ~/.claude snippet discrepancy). 30-day validity. `DELETE /auth/session` deletes only the presented `mobile_api` token; web and mobile tokens are fully isolated.
3. **Registration/login**: mobile register bypasses Cloudflare Turnstile (current app sends no token); web stays protected. Reuse `Accounts.register_user/1`, `authenticate_user/2`, `record_login/1`; 150 signup credits. Rate-limit keys isolated per surface with the same numeric limits: register IP 5/5min, register username 3/5min, login IP 10/5min, login username 5/5min (`RateLimiter` fixed window, `429` + `Retry-After` ceil seconds + envelope).
4. **Terms on mobile registration**: auto-accept current Terms (`Accounts.accept_terms/2`) on mobile registration because the current app has no accept-terms endpoint and custom story creation requires acceptance. Return the resulting `termsAcceptedAt` (if user wants `null` instead, custom create will surface `fields.terms_accepted`; flag for product confirmation).
5. **Error envelope**: every `/api/v1` non-2xx returns `{"error":{"code","message","fields"?}}`. `LanguageAppWeb.MobileJSON.error/6` + `validation_error/3`. 422 `fields` built with `Ecto.Changeset.traverse_errors/2` (interpolating `%{count}`); field names follow spec (`username`, `password`, `password_confirmation`, `credits`, `terms_accepted`, `kind`, `format`, `title`, `prompt`, `word_list`, `hsk_level`, `voice`, `max_story_tokens`, `vocab_preference`, `target_id`, `audio`, `answer`, `sentence_id`). Framework-level errors for `/api/v1` (malformed JSON → 400 `invalid_json`, oversized JSON/multipart → 413 `payload_too_large`, missing route → 404 `not_found`) are normalized by an API-aware parser wrapper + catch-all route, without changing legacy `ErrorJSON` (its tests must stay green).
6. **Body limits**: configure parser wrapper for `/api/v1`: JSON ≤ ~1 MB, multipart ≤ 16 MB (8 MB audio validated per-field). Multipart audio > 8 MB → 422 `validation_error` `fields: {audio: ["must be 8 MB or smaller"]}` (matches mock/web UX); raw body over the multipart parser limit → 413 `payload_too_large`.
7. **CORS**: hand-written `LanguageAppWeb.Plugs.MobileCORS` (no new deps): `Access-Control-Allow-Origin: *`, methods `GET, POST, PUT, DELETE, HEAD, OPTIONS`, headers `Authorization, Content-Type`, expose `Content-Range, ETag, Retry-After, Accept-Ranges`, max-age `86400`. `OPTIONS` → `204`. Headers present on success, errors, and media; no `Allow-Credentials`.
8. **Mobile IDs** (`LanguageApp.MobileAPI.ContentIds`): dictionary mobile ID = 1-based first occurrence of `(simplified, pinyin || "")` in `priv/data/hsk_words.json` file order (11,008); story = 1-based manifest order in `priv/repo/seed_data/stories.json`; chapter = `story_id * 100 + index + 1`; sentence = `chapter_id * 1000 + index + 1`; token `dictionaryEntryId` via `(dictionary_simplified, dictionary_pinyin)` with simplified fallback, null if absent. DB matching: seed story by `source: "seed"` + `cover_image_url` (`seed/covers/<slug>.svg`), chapters/sentences/tokens by `position`; dictionary by `(simplified, pinyin)` with lowest-DB-id fallback. Custom/community IDs use non-colliding offsets: story `1_000_000 + db_id`, chapter `10_000_000 + db_id`, sentence `100_000_000 + db_id`; decode inbound. Cache maps in `:persistent_term` lazily; add `reset/0` invoked from `SeedManifest.restore!/restore_missing!` (child DB IDs change on restore) and test reset helper. Never expose DB IDs for seed content.
9. **Catalog/dictionary serialization**: dictionary payload built from `hsk_words.json` first-occurrence rows (not DB import order/merged definitions) with deterministic `WordAudio.key(simplified, pinyin, "seed")`. Catalog contains published official manifest-backed seed stories only, iterated in manifest order; batched nested preload (one query per association level, no per-story N+1), cached serialized payload keyed by a DB fingerprint (counts + max `updated_at`) in `:persistent_term`. `slug` from manifest; `cast` from `story.cast`; raw audio keys from DB columns; `coverUrl` absolute (see decision 12). Both endpoints expose stable `version`, `ETag` (`"<version>"`), `Cache-Control: public, max-age=300`, and `If-None-Match` → `304` with no body (also handle HEAD via `Plug.Head`).
10. **Media**: public `GET/HEAD /api/v1/media/*key` (no Bearer; players cannot send headers). Strict raw-key validation: reject empty segments, `.`/`..`, leading `/`, NUL, backslash, control chars, and keys not starting `seed/` unless referenced by a **published** story (custom generated content allowed only when referenced by `stories.status == "published"` cover/audio columns; draft/failed custom media not exposed). Local adapter: resolve under `Local.root()`, verify regular file + realpath containment, `send_file` with `offset`/`length`; `Accept-Ranges: bytes`, `Content-Type` via `MIME`, `Cache-Control: public, max-age=31536000, immutable` for seed. Range parser mirrors `UploadController` (support `start-end`, `start-`, `-suffix`, clamp end, reject multiple/malformed/`start >= size` → `416` + `Content-Range: bytes */size` + envelope). Explicit `HEAD` returns headers without body. Missing file → 404 envelope. Production R2: extend R2 adapter with ranged GET/proxy or redirect to presigned GET (verify Range/HEAD with AVPlayer/ExoPlayer; document choice) — Local path is what tests/contract exercise.
11. **Media manifest**: `GET /api/v1/media-manifest` scans `priv/static/uploads/seed` via `SeedAssets.files/1`, computes sorted `{key, bytes, sha256}` and `version` (digest of lines), cached lazily in `:persistent_term` (optionally warmed in a background task via existing `Task.Supervisor`; never scan per request; ~14,945 files / 226 MB). Supports `HEAD`; test reset/root override hook for fast tests.
12. **Absolute `coverUrl`**: optional `MOBILE_PUBLIC_BASE_URL` override; otherwise derive from the request (`conn.scheme`, host, non-default port) so `http://localhost:4010` works in dev/contract, falling back to `Endpoint.url()`. Build as `base <> "/api/v1/media/" <> cover_key` directly (do **not** use `~p` which escapes `/`). Return absolute URLs for community/custom stories (and catalog for consistency).
13. **Community serialization**: context entries omit `created_at` and don't preload sentence/token trees — enrich by batched nested preload for all listed story IDs (no per-story N+1). Entry shape `{story, author_username, word_list, upvotes_count, upvoted, created_at}` (snake_case wrapper, camelCase Story, offset IDs, full tree). `created_at` = `story.published_at` (fallback linked request `inserted_at`); guest `upvoted` false and `liked: []`. `/community/levels` returns all levels 1..9 with counts (zeros included, matching mock). Upvote `:id` is mobile story ID → decode offset → `CustomStories.toggle_upvote/2`; success `{upvoted, upvotes_count}`; invalid/unknown → 404 envelope; unauth → 401.
14. **Custom stories**: controller maps app payload (`word_list_text` → `CustomStories.parse_word_list/1` → `word_list`; `known_words` uses `word_list: []`; blank `prompt`/`title` → nil) and calls `CustomStories.create_request(user.id, attrs)` (Oban enqueue; no AI validation in controller). Map context errors to 422 `fields` (`credits`, `terms_accepted`, `kind`, `format`, `prompt`, `title`, `word_list`, `hsk_level`, `vocab_preference`, `voice`, `max_story_tokens`); `{:error, {:enqueue_failed, _}}` → 500 `internal_server_error` (credits rolled back). Request serializer camelCase with `storyId` emitted as offset mobile story ID, statuses `queued|processing|published|failed`, `wordList` stored list, `error` string/nil, timestamps ISO8601 UTC. List clamps limit 1..50/default 10 and returns `{requests, credits: current balance}`; show is owner-only else 404. `/custom/options` snake_case top-level `{voices: [{id, label}], max_story_tokens: {min, max, default}, credit_cost_per_token: 1}` from `Speech.voice_options/0` + `StoryLength`. `/custom/word-list/validate` returns `{recognized, unrecognized, hsk_level_hint}`: recognized from `CustomStories.word_list_breakdown/1`; also split raw input on whitespace/punctuation to report non-Han tokens (e.g. `qwerty`) as unrecognized (new helper so existing `WordPool` behavior is unchanged); `words: [{word, level}]` for recognized words via dictionary lookup, `suggested` = max level or nil, include `above_words` when selected HSK is supplied; empty input → `{recognized: [], unrecognized: [], hsk_level_hint: null}`.
15. **Sync**: both directions translate mobile ↔ DB IDs. `GET` serializes settings camelCase, all `user_word_progress` rows (with `updatedAt`; mobile `dictionaryEntryId`, `categoryId`, `referenceSentenceId`), categories (`createdAt`), story progress (offset/seed mobile IDs, `updatedAt`), listening misses (seed mobile sentence IDs), `votes` (user's upvoted mobile story IDs or `[]`), `revision` = stable number derived from max updated timestamp in unix ms (monotonic-ish, ≥ 0), never writes settings. `POST` runs in a single `Repo.transaction/1`, last-write-wins per record (compare `updatedAt` where provided; write server `updated_at`), skips unknown/invalid rows instead of failing or 500ing, does not delete word/story rows absent from payload. Settings: map camelCase→snake, drop/clamp invalid fields instead of rejecting whole sync, insert/update row. Categories: per-user name lookup/create (ownership-safe), build client-id→server-id map for same-request word progress references, unknown → nil, return canonical categories. Word progress: set non-castable `user_id`/`dictionary_entry_id`/`category_id` directly + changeset for castable SRS fields (`mark_word`/`review_word` NOT used); validate `referenceSentenceId` translation; skip invalid; preserve SRS fields. Story progress: translate and validate chapter/sentence belong to story (null invalid refs or skip row), pass explicit `last_read_at`, update via `Library.update_user_story_progress/3` or direct changeset. Listening misses: incoming list is authoritative snapshot — translate seed mobile sentence IDs, delete user rows not in incoming (empty clears all), upsert counts/`last_score`/`last_missed_at` directly (not `record_result/4`, which increments/overwrites now/deletes passes). Return `{revision, applied, serverState}` where `serverState` is identical to `GET /sync`; malformed top-level types → 422 envelope (array/object checks).
16. **Listening**: `POST /listening/grade` translates mobile sentence ID → DB `Sentence`, requires published official (non-custom) story with non-empty text → else 404/422 envelope; validates `answer` via `ListeningGrader.normalize_answer/1` (blank/too long/>300 graphemes → 422 `fields.answer`), rate-limits with shared key `{:listening_grade, user_id}` 30/5 min (mirrors web; `429` + `Retry-After`), calls `ListeningGrader.grade(sentence, answer)`, persists via `ListeningMisses.record_result/4` + `ListeningHistory.record_seen/2`, returns `{score, passed}`. Provider/DeepSeek errors → 503 `grader_unavailable` generic learner message (no provider details). `GET /listening/misses`: `missed_counts` with string keys `"1".."9"` (zeros included) from `ListeningMisses.missed_counts/1`; `focus_sentence_ids` from `list_focus_sentence_ids(user.id, level, 10)` for levels 1..9, DB→seed mobile IDs, `Enum.uniq`, seed sentences only.
17. **Practice**: `GET /practice/config` public `{enabled: Practice.assessment_enabled?()}`. `POST /practice/assess` Bearer multipart. Validation order mirrors mock/spec: auth → `kind` (`word|sentence`) → `target_id` positive integer parse → translate mobile ID to DB `DictionaryEntry`/`Sentence` (published official; unknown → **422** `validation_error` `fields: {target_id: ["does not exist"]}`) → `audio` file validation (same allowed MIME set as web, normalize `;codecs=...` and lowercase, ≤ 8 MB, non-empty, fallback filename) → if `not Practice.assessment_enabled?()` return **503** `assessment_unavailable` ("Speaking assessment is not configured.") → rate limit `{:practice_assess, user_id}` `Practice.rate_limit()/rate_window_ms()` (429 + `retry-after`) → `Practice.assess_word/6` / `assess_sentence/6`. Response: resolve attempt via `Practice.get_attempt(user.id, payload.attempt_id)` and return `{"attempt_id": id, "result": Practice.result_for_attempt(attempt)}` (includes `chart`, sentence `characters`), falling back to the payload if load fails; translate `result.sentence_id` DB→mobile (seed/offset) and add `result.dictionary_entry_id` mobile ID for word attempts. Provider error mapping copied from web controller with safe messages (`:busy` → 503 `practice_busy`; `:not_configured` → 503 `assessment_unavailable`; `rate_limit` → 429; invalid audio/reference → 422; others → 503 `practice_unavailable`; never leak provider details). `GET /practice/attempts/:id` positive integer parse, `Practice.get_attempt(user.id, id)` else 404 `attempt_not_found`, same `{attempt_id, result}` with ID translation.
18. **Seed parity (dev/test only)**: extend `LanguageApp.DevSeed` (callable behind `Mix.env() in [:dev, :test]` guard; also guard `DevSeed.seed!/1` itself) with:
    - `demo` / `password1234`, terms accepted, credits 150, default settings (no `user_settings` row needed), seeded six words (`谢谢 known`, `我们 learning` due now/past, `今天 needs_practice` due past, `学校 known`, `朋友 learning` after `:good` review reps 1 ease 2.5 interval 1.0 due future lastReviewedAt now, `老师 saved`), story progress for manifest stories 1 and 2 (story 1 35% chapter `min(1, chapters-1)`, first sentence, lastReadAt ~2h ago, completedAt nil; story 2 100% last chapter/last sentence, completedAt yesterday, lastReadAt set) selected by cover key (`seed/covers/authored-hsk1-01.svg`, `authored-hsk1-02.svg`) not query order; leave `demo` credits untouched by seeding.
    - At least one published community story (`source: "custom"`, `status: "published"`, complete chapter/sentence/token tree with valid dictionary links and media keys pointing at existing seed files, cover file present), owned by a non-demo writer account (e.g. `demo_writer`), with a linked `CustomStoryRequest` (`status: "published"`, `word_list` recognized, `story_id` set; create with `enqueue_fun: fn _ -> :ok end` so no Oban job/credit effects on demo). Idempotent. Keep `learner_active`; update `test/language_app/dev_seed_test.exs`, mix task output expectations, and README account docs.
19. **Verification**: add ExUnit tests under `test/language_app_web/controllers/mobile/` (or `mobile_*_test.exs`) and `test/language_app/mobile_api/`; add bearer helpers to ConnCase or new `MobileApiCase`. In dev, `.env` may set `TONEPERFECT_API_KEY` making assessment enabled; run the contract suite with `PRACTICE_ENABLED=false` (or unset key) so the `503 assessment_unavailable` branch is deterministic, and separately verify enabled 200 with the Assessment Fake in ExUnit. Listening contract uses real DeepSeek from `.env`; if unavailable, document how to run with a local fake adapter/ensure key present.

## System map (breadboard)

- **New content translation** — `LanguageApp.MobileAPI.ContentIds` (`lib/language_app/mobile_api/content_ids.ex`)
  - Manifest read from `priv/repo/seed_data/stories.json`, dictionary order from `priv/data/hsk_words.json`.
  - Forward maps: `mobile_dict_id → {simplified, pinyin}` / DB entry; `mobile story/chapter/sentence id → DB id`; token dict mapping. Reverse maps: DB id → mobile id; custom offset encode/decode.
  - Lazy `:persistent_term` cache; `reset/0`; explicit error/`:not_found` returns for unknown IDs.
- **New serializers** — `LanguageAppWeb.MobileJSON` (`lib/language_app_web/mobile_json.ex`)
  - `user/1`, `settings/1`, `dictionary_entry/1`, `story/2` (with mobile IDs, absolute cover URL), `community_entry/1`, `custom_request/1`, `sync_state/2`, `practice_result/2`, `error/6`, `validation_error/3`, `base_url/1`.
- **New plugs** — `lib/language_app_web/plugs/mobile_cors.ex`, `fetch_mobile_user.ex` (optional Bearer, never halts), `require_mobile_user.ex` (401 envelope), `mobile_parsers.ex` (API-aware body limit + JSON/multipart parse error envelopes).
- **New controllers** — `lib/language_app_web/controllers/mobile/{auth,me,catalog,media,sync,community,custom_story,listening,practice}_controller.ex`.
- **Modified** — `accounts/user_token.ex` + `accounts.ex` (mobile_api token helpers), `router.ex` (mobile scopes/catch-all/OPTIONS), `endpoint.ex` (parser wrapper), `storage/r2.ex` (optional ranged streaming/proxy), `content/seed_manifest.ex` (cache reset hook), `dev_seed.ex` (demo + community story), test support (`conn_case.ex`/new helper), `test/language_app/dev_seed_test.exs`, README.
- **Existing reused** — `Accounts`, `Settings`, `Vocabulary`, `Library`, `Library.ListeningMisses`, `CustomStories`, `ListeningGrader`, `Practice`, `Storage.Local`, `SeedAssets`, `WordAudio`, `Speech`, `StoryLength`, `RateLimiter`, `Oban` (`GenerateStoryWorker`).

## Code patterns (reference)

```elixir
# MobileJSON error envelope
def error(conn, status, code, message, fields \\ nil, headers \\ []) do
  error = %{code: code, message: message}
  error = if fields, do: Map.put(error, :fields, fields), else: error
  conn
  |> put_extra_headers(headers) # e.g. retry-after
  |> put_status(status)
  |> Phoenix.Controller.json(%{error: error})
  |> halt()
end

def validation_error(conn, %Ecto.Changeset{} = changeset, message \\ "Validation failed.") do
  fields =
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r/%{(\w+)}/, msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  error(conn, 422, "validation_error", message, fields)
end

# Router wiring
pipeline :mobile_api do
  plug LanguageAppWeb.Plugs.MobileCORS
  plug LanguageAppWeb.Plugs.FetchMobileUser   # assigns :current_user when valid Bearer
end

pipeline :mobile_api_auth do
  plug LanguageAppWeb.Plugs.MobileCORS
  plug LanguageAppWeb.Plugs.FetchMobileUser
  plug LanguageAppWeb.Plugs.RequireMobileUser
end

scope "/api/v1", LanguageAppWeb.Mobile do
  pipe_through :mobile_api
  get "/catalog", CatalogController, :index
  # dictionary, media-manifest, community stories/levels, practice config, auth register/login,
  # media GET/HEAD in a CORS-only scope, OPTIONS catch-all + match :* fallback here
end

scope "/api/v1", LanguageAppWeb.Mobile do
  pipe_through :mobile_api_auth
  delete "/auth/session", AuthController, :logout
  # me, sync, community liked/upvote, custom/*, listening/*, practice/assess|attempts
end

# ContentIds API (representative)
ContentIds.dict_mobile_id(simplified, pinyin) :: pos_integer() | nil
ContentIds.mobile_dict_to_db_entry(id) :: {:ok, %DictionaryEntry{}} | :error
ContentIds.db_entry_to_mobile_dict_id(db_entry) :: pos_integer() | nil
ContentIds.seed_story_mobile_id(db_story) / db_story_id(id)
ContentIds.seed_sentence_mobile_id(db_sentence) / db_sentence_id(id)
ContentIds.custom_story_id(db_id) # 1_000_000 + id, and decode/1
ContentIds.custom_chapter_id(db_id) / custom_sentence_id(db_id)
ContentIds.reset()

# Sync POST transaction skeleton
Repo.transaction(fn ->
  {:ok, settings} = upsert_settings(user.id, attrs["settings"])
  {categories, category_map} = upsert_categories(user.id, attrs["categories"] || [])
  applied_words = upsert_word_progress(user.id, attrs["wordProgress"] || [], category_map)
  applied_stories = upsert_story_progress(user.id, attrs["storyProgress"] || [])
  applied_misses = replace_listening_misses(user.id, attrs["listeningMisses"] || [])
  %{applied: ..., server_state: build_sync_state(user)}
end)
```

## Phases

### Phase 1 — Foundations: mobile IDs, serializers, API plumbing `[phoenix]`

- [x] **P1-T1 Add `LanguageApp.MobileAPI.ContentIds` + unit tests** — done: `ContentIds` dict/manifest/DB/offset maps cached in persistent_term with reset + stale-miss refresh; 14 unit tests pass
  - Files: `lib/language_app/mobile_api/content_ids.ex`, `test/language_app/mobile_api/content_ids_test.exs`
  - Build dictionary first-occurrence map from `hsk_words.json` (11,008 entries; `你`=271, `谢谢`=410) and manifest story/chapter/sentence maps (story 1 → `authored-hsk1-01`, chapter 101, sentence 101001; max ranges as spec).
  - Implement forward/reverse translation: DB `DictionaryEntry` lookup by `(simplified, pinyin)` fallback lowest id; seed story match `source: "seed"` + `cover_image_url` (fallback `(hsk_level, title_zh)`); chapter/sentence/token by `position`; token id via manifest `(dictionary_simplified, dictionary_pinyin)` fallback simplified; custom offsets encode/decode (`1_000_000`, `10_000_000`, `100_000_000`).
  - Lazy `:persistent_term` cache keyed with manifest fingerprint; `reset/0`; handle missing DB rows gracefully (`:error`/nil) and refresh on miss once.
  - Tests: mobile IDs for known words/stories/chapters/sentences; round-trips; fallback for duplicate simplified; offset round-trips/no collision with seed ranges; token null for unmatched names; cache reset after DB changes; unknown ids.

- [x] **P1-T2 Add `LanguageAppWeb.MobileJSON` serializers and error helpers + unit tests** — done: `MobileJSON` serializers + error envelope helpers, base URL/cover URL, sync/practice translation; 28 tests pass
  - Files: `lib/language_app_web/mobile_json.ex`, `test/language_app_web/mobile_json_test.exs`
  - Error helpers (`error/6`, `validation_error/3`, `not_found/2`, `unauthorized/1`, `rate_limited/2`, fields traversal interpolation).
  - Serializers with exact casing per spec §2.3: `user/1` (`id, username, credits, termsAcceptedAt, createdAt`), `settings/1` (13 camelCase keys from `UserSettings` defaults), `dictionary_entry` (mobile id + `audioKey`), `story/2` (complete tree, mobile IDs, raw audio keys, `coverKey`, absolute `coverUrl`, `cast`, `source`, `status`, `publishedAt`, `slug`), `community_entry/1` (snake wrapper), `custom_request/1`, `sync_state`, practice result translation (`sentence_id`/`dictionary_entry_id`), timestamps ISO8601 UTC.
  - `base_url/1` from conn (`scheme`, host, non-default port) with `MOBILE_PUBLIC_BASE_URL` override; raw `/api/v1/media/` joining (no `~p` slash escaping).
  - Tests: exact keys/casing, defaults without settings row, null timestamps, story tree IDs/cover URL, custom request storyId offset, error envelope/fields, base URL with port/override.

- [x] **P1-T3 Add mobile plugs, parser error normalization, and router scopes + tests** — done: CORS/Fetch/Require plugs, API-aware parser wrapper with 1MB/16MB limits + envelopes, catch-all OPTIONS/404 routes; 13 tests pass
  - Files: `lib/language_app_web/plugs/mobile_cors.ex`, `lib/language_app_web/plugs/fetch_mobile_user.ex`, `lib/language_app_web/plugs/require_mobile_user.ex`, `lib/language_app_web/plugs/mobile_parsers.ex` (or equivalent wrapper around `Plug.Parsers` in `endpoint.ex`), `lib/language_app_web/router.ex`, `lib/language_app_web/endpoint.ex`, tests `test/language_app_web/controllers/mobile/plumbing_test.exs`.
  - CORS headers on all `/api/v1` responses incl. errors/media; `OPTIONS` preflight → 204 + max-age; `FetchMobileUser` parses `Authorization: Bearer <raw>` via `Accounts.get_user_by_mobile_token/1` and assigns `:current_user`/`:current_scope`, never halts on invalid/missing; `RequireMobileUser` → 401 envelope (`unauthenticated`/`unauthorized`).
  - Parser wrapper: for `/api/v1` enforce JSON ~1 MB/multipart ~16 MB, return 400 `invalid_json`/`invalid_request` and 413 `payload_too_large` envelopes; leave non-API behavior unchanged.
  - Router: `:mobile_api`, `:mobile_api_auth` pipelines; media scope with CORS only; explicit `OPTIONS /api/v1/*path` (204) and catch-all `match :*, "/api/v1/*path"` JSON 404/405 envelope; keep existing routes/health/ping unchanged.
  - Tests: CORS on success/404/401/OPTIONS/media; 401 envelopes; malformed JSON/oversized JSON → envelopes; unknown `/api/v1` route → 404 envelope; existing web route still works.

### Phase 2 — Auth & account `[auth]`

- [x] **P2-T1 Add mobile token helpers to `UserToken` and `Accounts` + tests** — done: mobile_api token build/verify (30d raw-byte SHA-256) + Accounts helpers; 8 tests pass
  - Files: `lib/language_app/accounts/user_token.ex`, `lib/language_app/accounts.ex`, `test/language_app/accounts_test.exs` (or `mobile_token_test.exs`)
  - `UserToken.build_mobile_token/1` (context `"mobile_api"`, raw 32 bytes → base64url client token, stored SHA-256 of raw bytes), `verify_mobile_token_query/1` (30-day cutoff, joins user, returns user), validity helper; `Accounts.generate_mobile_token/1`, `get_user_by_mobile_token/1`, `delete_mobile_token/1` (hash raw bytes, delete only `context: "mobile_api"`, idempotent).
  - Tests: stored token is hash not raw; raw token works; malformed/unknown/nil → nil; 29 days valid, 31 days expired; logout deletes only presented mobile token; session token helpers don't verify mobile tokens and vice versa; deleting user cascades.

- [x] **P2-T2 Add `AuthController` register/login/logout + tests** — done: AuthController register/login/logout with auto-accept terms, Turnstile bypass, isolated rate limits; 16 tests pass
  - Files: `lib/language_app_web/controllers/mobile/auth_controller.ex`, `test/language_app_web/controllers/mobile/auth_controller_test.exs`
  - Register: flat params `username/password/password_confirmation`, IP+username rate limits (mobile-prefixed keys, mirror web values) → `RateLimiter.hit`; **no Turnstile**; `Accounts.register_user/1`; auto-accept terms (`Accounts.accept_terms/2`); generate mobile token; return 201 `{token, user}`; `{:error, changeset}` → 422 `validation_error` with `fields` (`username`, `password`, `password_confirmation`); 429 with `Retry-After`.
  - Login: IP+username limits → `Accounts.authenticate_user/2` + `record_login/1` → 200 `{token, user}`; bad credentials → 401 `invalid_credentials` "Invalid username or password"; 429.
  - Logout: Bearer via auth pipeline → `Accounts.delete_mobile_token(raw)` → 204 no body (idempotent).
  - Tests: register 201 + 150 credits + terms accepted + no session cookie; validation fields; duplicate username; Turnstile bypass (set `verify: true` and assert register still succeeds / no Turnstile call); rate limit loops + clock reset; login/me/logout lifecycle; mobile token isolated from web session token; 401 envelopes; logout invalidates only presented token.

- [x] **P2-T3 Add `MeController` (`GET /api/v1/me`) + tests** — done: MeController GET /me user+default settings no row write; 6 tests pass
  - Files: `lib/language_app_web/controllers/mobile/me_controller.ex`, `test/language_app_web/controllers/mobile/me_controller_test.exs`
  - Bearer required; returns `{user, settings}` with camelCase settings from `Settings.get_user_settings/1` defaults without writing a row; 401 expired/revoked/missing token.
  - Tests: shape/casing, defaults with zero settings rows, existing settings reflected, token expiry/revocation, no session cookie needed.

### Phase 3 — Catalog, dictionary, and media `[media]`

- [x] **P3-T1 Add `CatalogController` catalog + dictionary with ETag/304 and caching + tests** — done: CatalogCache (dictionary 11,008 + manifest-ordered catalog with batched preloads, ETag/304, HEAD), CatalogController + 10 tests
  - Files: `lib/language_app_web/controllers/mobile/catalog_controller.ex`, helper/cache module if needed (`lib/language_app/mobile_api/catalog_cache.ex`), `test/language_app_web/controllers/mobile/catalog_controller_test.exs`
  - Dictionary: build 11,008 entries from `hsk_words.json` first-occurrence order with mobile IDs and `WordAudio.key(simplified, pinyin, "seed")`; cached in `:persistent_term`; `{version, entries}`; `ETag`/304.
  - Catalog: manifest order of published official seed stories; batched nested preload (no N+1), serialize via `MobileJSON.story` with mobile IDs, raw audio keys, cast, slug, absolute coverUrl; cache serialized JSON keyed by DB fingerprint (counts + max `updated_at`); `{version, stories}`; `ETag`/`If-None-Match` → 304; support `HEAD`; ignore unknown query params.
  - Tests: >1000 entries, first `audioKey` prefix, exact keys/casing, `你` id 271/`谢谢` id 410, catalog story 1 IDs/chapters/sentences/tokens, token `dictionaryEntryId` mobile, only published official, manifest ordering, ETag round-trip 304/no body, cache reuse/reset, media URL absolute.

- [x] **P3-T2 Add public `MediaController` (GET/HEAD, Range, traversal, cache, custom allowlist) + R2 handling + tests** — done: public MediaController with strict key validation, published-custom allowlist, Range/416/HEAD, immutable seed cache, R2 redirect; 11 tests
  - Files: `lib/language_app_web/controllers/mobile/media_controller.ex`, optional `lib/language_app/storage/r2.ex` updates, `test/language_app_web/controllers/mobile/media_controller_test.exs`
  - Raw key validation (reject leading `/`, `..`, `.`, empty segments, NUL/backslash/control, encoded traversal) → 404/400 envelope; seed keys always public; non-seed keys allowed only when referenced by a published story's cover/audio columns (cache/query allowlist; drafts/failed excluded).
  - Local: resolve under `Local.root()`, verify real file/containment, headers `Accept-Ranges: bytes`, `Content-Type` via `MIME`, `Content-Length`, immutable cache for seed, full GET 200 / Range 206 / invalid 416 with `Content-Range: bytes */size` + envelope / missing 404; explicit HEAD without body; CORS headers present.
  - R2 (production): implement ranged proxy (add `get_range`/stream to R2 via Req with `Range` header and pass through status/headers) or presigned redirect; document Range/HEAD verification with native players; tests cover Local and stub adapter.
  - Tests: full/HEAD/Range formats (`0-99`, `start-`, `-suffix`, clamp), 416 out-of-range/malformed, traversal encoded/plain/backslash/NUL, missing file, MIME for mp3/svg/png, immutable cache, unauthenticated access, published custom key allowed vs draft custom key rejected, CORS headers.

- [x] **P3-T3 Add `GET/HEAD /api/v1/media-manifest` with lazy cached scanning + tests** — done: MediaManifest lazy persistent_term scan/hash cache + ETag/HEAD + boot warm hook; 5 tests
  - Files: manifest cache module or in catalog/media controller (`lib/language_app/mobile_api/media_manifest.ex`), `test/language_app_web/controllers/mobile/media_manifest_test.exs`
  - Scan `SeedAssets.files/1` under seed root; compute sorted `{key, bytes, sha256}` and stable `version` digest; lazy `:persistent_term` cache (optional background warm via `Task.Supervisor`; do not block boot/request repeatedly); test override root/reset hook.
  - Routes in public mobile scope; ETag optional; HEAD supported; ignore unknown params.
  - Tests: shape/keys sorted/bytes/sha256 correct for fixture files, version stable across calls, cache not rescanned (instrument/mtime), missing root → empty manifest, HEAD no body, fast repeated request.

### Phase 4 — Sync `[ecto]`

- [x] **P4-T1 Add `GET /api/v1/sync` serialization + tests** — done: GET /sync via MobileJSON.sync_state (settings/categories/word/story progress/misses/votes/revision) + 5 tests incl unknown dictionary skip and custom offsets
  - Files: `lib/language_app_web/controllers/mobile/sync_controller.ex`, `lib/language_app_web/mobile_json.ex` (sync_state), `test/language_app_web/controllers/mobile/sync_controller_test.exs`
  - Query settings (defaults, no write), `user_word_progress` rows → mobile `dictionaryEntryId`/`referenceSentenceId`/`categoryId`, `updatedAt`; categories (`id, name, createdAt`); user story progress → mobile seed/offset story/chapter/sentence IDs + `updatedAt`; listening misses direct query on `user_listening_misses` translated to seed mobile sentence IDs; votes (upvoted mobile story IDs or `[]`); revision = max updated timestamp unix ms (stable).
  - Skip rows whose dictionary/sentence translation is unknown rather than crashing; ensure all expected keys always present.
  - Tests: seeded fixtures shape/casing/updatedAt/createdAt, mobile ID translation (word 谢谢=410 etc. via ContentIds; story 1/2; custom offsets), no settings row written, listening misses translation, votes, revision stable/monotonic.

- [x] **P4-T2 Add transactional `POST /api/v1/sync` upserts + tests** — done: transactional LanguageApp.MobileAPI.Sync.apply (settings drop-invalid, name-based categories, LWW word/story, authoritative miss replace, 422 validation) + 7 tests; 12 total sync tests
  - Files: `lib/language_app_web/controllers/mobile/sync_controller.ex`, new context helper `lib/language_app/mobile_api/sync.ex` (or `LanguageApp.Sync`), `test/language_app_web/controllers/mobile/sync_controller_test.exs`
  - Request validation (arrays/object types; malformed → 422 envelope), single `Repo.transaction`.
  - Settings: camel→snake, drop/clamp invalid values (enums/ranges/booleans), upsert row even if none existed; ignore unknown keys.
  - Categories: per-user find-or-create by trimmed name; map client ids → canonical DB ids; invalid names skipped; return canonical list.
  - Word progress: translate mobile dict id → DB unless known; LWW by `updatedAt`; set `user_id`/`dictionary_entry_id`/`category_id` directly + changeset for castable fields; validate `referenceSentenceId` translation; skip invalid rows; do not call `mark_word`/`review_word`; never delete absent rows.
  - Story progress: translate story/chapter/sentence mobile IDs; validate chapter/sentence belong to story (null invalid optional refs or skip row); pass explicit `lastReadAt`; LWW via `updatedAt`/server timestamp; preserve `completedAt`/`percentComplete`; skip invalid.
  - Listening misses: authoritative snapshot replace (delete user rows not in incoming; empty clears all); translate seed mobile sentence IDs; upsert `miss_count`, `last_score`, `last_missed_at` directly with `UserListeningMiss` changeset; skip unknown.
  - Return `{revision, applied, serverState}` with `serverState` identical to GET; `applied` counts upserted/replaced records (settings as 1 when present); baseRevision ignored safely.
  - Tests: round-trip POST then GET; word/story progress ID translation + SRS field preservation + category mapping; settings partial-invalid dropped not 500; unknown IDs skipped; malformed payload 422; listening empty clears/all replaced; absent word/story rows preserved; transaction rollback on failure; custom offset story progress; applied/revision shape; unauth 401.

### Phase 5 — Community, custom stories `[ecto]` `[oban]`

- [x] **P5-T1 Add community endpoints (stories, liked, levels, upvote) + tests** — done: CommunityController list/liked/levels/upvote with batched full-tree enrichment, snake wrappers, offset ids; 9 tests
  - Files: `lib/language_app_web/controllers/mobile/community_controller.ex`, `lib/language_app_web/mobile_json.ex`, `test/language_app_web/controllers/mobile/community_controller_test.exs`
  - Stories: optional Bearer; `level` omitted/all/1..9 (invalid gracefully empty); call `CustomStories.list_community_stories(level, viewer_id: viewer_id)` then enrich each story with full nested tree batched (no N+1), serialize mobile offset IDs + absolute `coverUrl` + camel Story; entry `{story, author_username, word_list, upvotes_count, upvoted, created_at}`; `liked` from `list_liked_community_stories` when authed else `[]`; guest `upvoted` false.
  - Liked: Bearer; `{stories: [entry]}`.
  - Levels: public `{levels: [{level, count}]}` for all 1..9 with zero counts.
  - Upvote: Bearer; decode offset mobile story ID → DB; `CustomStories.toggle_upvote/2`; response `{upvoted, upvotes_count}`; unknown/not published-custom → 404 envelope; unauth 401.
  - Tests: guest/authed shapes/casing, complete tree and mobile IDs, offsets don't collide, `created_at` from published_at/request, level filter, liked list/none for guest, levels counts/zeros, upvote toggle twice restore count, 404 unknown, 401 unauth, draft/failed custom excluded.

- [x] **P5-T2 Add custom options + word-list validate endpoints + tests** — done: custom options + WordListValidation (non-Han unrecognized, levels, selected hint) via CustomStoryController; 8 tests
  - Files: `lib/language_app_web/controllers/mobile/custom_story_controller.ex`, helper for validation (e.g. `LanguageApp.MobileAPI.WordListValidation` or new `CustomStories` function), `test/language_app_web/controllers/mobile/custom_story_controller_test.exs`
  - Options: Bearer; `{voices: Enum.map(Speech.voice_options(), fn {label, voice} -> %{id: voice, label: label} end), max_story_tokens: %{min: StoryLength.min_tokens(), max: StoryLength.max_tokens(), default: StoryLength.default_tokens()}, credit_cost_per_token: 1}` (ensure default voice present).
  - Validate: Bearer; accept `text` (aliases tolerated); empty → `{recognized: [], unrecognized: [], hsk_level_hint: nil}`; recognized via `CustomStories.word_list_breakdown/1`; unrecognized includes non-Han tokens split on whitespace/punctuation; `words: [{word, level}]` via `Vocabulary` dictionary lookup; `suggested` = max level or nil; optional `selected_level`/`hsk_level` adds `above_words`/`suggested_level` when applicable.
  - Tests: options exact keys/12 voices includes default; validate `"苹果 猫 qwerty 旅游"` recognized/unrecognized/words/suggested, empty input, all-unrecognized, selected-level hint above words, nil levels handled.

- [x] **P5-T3 Add custom request create/list/show endpoints + tests** — done: custom request create/list/show (payload mapping, 422 fields, enqueue, limit clamp 1..50, status transitions, ownership) + 14 tests; 22 total custom tests
  - Files: `lib/language_app_web/controllers/mobile/custom_story_controller.ex`, `test/language_app_web/controllers/mobile/custom_story_controller_test.exs`
  - Create: Bearer; map payload (`kind`, `format`, `title`, `prompt`, `word_list_text`→`CustomStories.parse_word_list/1`→`word_list`, `known_words` force `word_list: []`, `hsk_level`, `vocab_preference`, `voice`, `max_story_tokens`) → `CustomStories.create_request(user.id, attrs)`; no synchronous generation; success 201 `{request}` camelCase with status `queued`/`storyId` nil; changeset → 422 `validation_error` with context field keys (map `word_list`↔`word_list_text` tolerated; keep spec keys); `{:error, {:enqueue_failed, _}}` → 500 envelope (credits rolled back); terms/credits fields preserved.
  - List: limit clamp 1..50 default 10; `{requests, credits: current_user.credits}`; order from context; preload story for published `storyId` offset translation.
  - Show: owner-only else 404; same serializer.
  - Tests: valid create 201/enqueued Oban job/credit deduction/word_list parsed/prompt nil for non-prompt; `known_words`; invalid kind/format/hsk/max/tokens/voice/prompt/word_list/terms/credits → 422 fields; enqueue failure rollback; list limit clamp/credits/serializer; show ownership 404; published request storyId matches community mobile ID; status transitions queued→processing→published/failed reflect serializer; unauth 401.

### Phase 6 — Listening & speaking practice `[ecto]`

- [x] **P6-T1 Add listening grade + misses endpoints + tests** — done: ListeningController grade/misses with official-only translation, answer validation, shared rate limit, miss/history persistence, 503 grader_unavailable; 10 tests
  - Files: `lib/language_app_web/controllers/mobile/listening_controller.ex`, `test/language_app_web/controllers/mobile/listening_controller_test.exs`
  - Grade: Bearer; parse/translate `sentence_id` mobile → DB sentence, require published official (non-custom) story + non-empty text; unknown → 404/422 envelope; validate `answer` (`normalize_answer`, blank/over 300 graphemes → 422 `fields.answer`); rate limit `{:listening_grade, user_id}` 30/300_000 (429 + `Retry-After`); call `ListeningGrader.grade(sentence_map, answer)`; on ok persist `ListeningMisses.record_result(user.id, sentence.id, score, passing_score: 80)` + `ListeningHistory.record_seen/2`; return `{score, passed}`; provider errors → 503 `grader_unavailable` generic message (no provider details).
  - Misses: Bearer; `missed_counts` string keys `"1".."9"` from `ListeningMisses.missed_counts/1`; `focus_sentence_ids` union over levels 1..9 of `list_focus_sentence_ids(user.id, level, 10)` translated DB→seed mobile sentence IDs, dedup; only seed official.
  - Tests with `DeepSeek.Fake` scripting: wrong answer <80/failed persists miss; exact zhText passes clears miss; unknown/non-official/draft/custom sentence rejected; blank/too-long/non-string answer 422 fields; rate limit 429 Retry-After; provider error 503 code no secrets; misses counts all 9 string keys zeros + focus IDs mobile/deduped; per-user isolation; unauth 401.

- [x] **P6-T2 Add practice config + assess + attempts endpoints + tests** — done: mobile PracticeController config/assess/attempts, validation order, audio rules, rate limit/concurrency, safe provider mapping, attempt translation; 14 tests
  - Files: `lib/language_app_web/controllers/mobile/practice_controller.ex`, `test/language_app_web/controllers/mobile/practice_controller_test.exs`
  - Config: public `{enabled: Practice.assessment_enabled?()}`.
  - Assess: Bearer multipart; validation order: kind → target_id strict positive int → translate mobile dictionary/sentence ID to DB `DictionaryEntry`/published official `Sentence` (unknown → 422 `validation_error` `fields.target_id: ["does not exist"]`) → audio (`%Plug.Upload{}` required, allowed MIME set mirrored from web incl. codecs stripping, non-empty, ≤8 MB → 422 fields.audio; missing source filename fallback) → `assessment_enabled?` false → 503 `assessment_unavailable` "Speaking assessment is not configured." → rate limit `{:practice_assess, user_id}` (`Practice.rate_limit()`/`rate_window_ms()`, 429 + `retry-after`) → `Practice.assess_word/6`/`assess_sentence/6` with `(user, target, bytes, filename, content_type, [])`; temp upload deleted, no audio persisted.
  - Success: `{:ok, payload}` → load `Practice.get_attempt(user.id, payload.attempt_id)` → `result = Practice.result_for_attempt(attempt)` (fallback payload), translate `sentence_id` to mobile, set `result.dictionary_entry_id` mobile for words; return 200 `{attempt_id, result}`.
  - Error mapping: `:busy` → 503 `practice_busy`; `:invalid_target` → 422/404 envelope; `:invalid_user` → 401; `{:toneperfect, :not_configured}` → 503 `assessment_unavailable`; `invalid_audio`/`missing_audio`/`invalid_content_type` → 422 `invalid_audio`; invalid reference/language/request → 422 `invalid_reference`; `rate_limit` → 429 `rate_limited`; other provider errors → 503 `practice_unavailable` generic message, no secrets/keys; `different_content`/`incomplete_reading` are 200 unassessable payloads (context behavior).
  - Attempt show: Bearer; parse positive int; `Practice.get_attempt(user.id, id)` else 404 `attempt_not_found`; return `{attempt_id, result}` with translated IDs and chart.
  - Tests using `Assessment.Fake` (`start_supervised!`, reset) and ConnCase upload helper: config boolean; disabled (override adapter TonePerfect + nil api_key + delete env) returns 503 after validating fields with exact code; multipart validation errors (`fields.kind`, `fields.target_id`, missing/oversized audio, unsupported type, >8 MB, malformed/missing multipart); mobile target translation includes catalog token ID → DB word; success word returns `{attempt_id, result}` with chart/scores + mobile dictionary_entry_id and no audio bytes; success sentence returns translated mobile `sentence_id` + `characters`; provider errors mapped safely; rate limit 429 + retry-after; concurrency busy 503; attempt show ownership 404 and translated result; 401 unauth; no attempt created on validation failure.

### Phase 7 — Seed parity, API test coverage, contract verification `[seed]`

- [x] **P7-T1 Extend `DevSeed` with mobile demo state + published community story + update tests/docs** — done: DevSeed guard + demo/demo_writer accounts, deterministic demo vocab/story progress, published community story tree/request; tests+README updated (8 DevSeed tests)
  - Files: `lib/language_app/dev_seed.ex`, `lib/mix/tasks/dev.seed.ex` (if output/guard changes), `test/language_app/dev_seed_test.exs`, `README.md`, optionally docs note
  - Guard seeding inside `DevSeed` itself for dev/test (`Mix.env()` check with test-safe fallback) in addition to mix task; never seed demo credentials in prod.
  - Add `demo` / `password1234` with terms accepted, credits 150, default settings (no row unless needed), six word-progress rows matching §5 (lookup by simplified; due timestamps past/now/future; `朋友` via `:good` review), story progress for manifest story 1 (35%, chapter `min(1, count-1)`, first sentence, last_read_at ~2h ago, completed_at nil) and story 2 (100%, last chapter/sentence, completed_at yesterday, last_read_at set) found by cover keys `seed/covers/authored-hsk1-01.svg`/`authored-hsk1-02.svg`.
  - Add published community story (`source: "custom"`, `status: "published"`, complete chapter/sentence/token tree with dictionary links and existing media keys under `priv/static/uploads/seed/...` so playback works) authored by a non-demo writer (e.g. `demo_writer`), with linked request `status: "published"` + `word_list` (created via context with `enqueue_fun: fn _ -> :ok end` or direct struct/Repo), idempotent (check existing by title/cover/request before creating), not spending demo credits. Keep `learner_active`.
  - Update `dev_seed_test.exs`: usernames list, task output strings, demo progress/community assertions (story IDs/mobile mapping, word statuses/due, settings defaults, credits 150 after seed), idempotency for demo/writer/community, no seeding in prod guard test where feasible. Update README account docs and mix task output.

- [x] **P7-T2 Add bearer/API test helpers and contract-parity ExUnit coverage + run full web suite** — done: ConnCase bearer/json helpers + contract_parity_test.exs mirroring all 11 contract checks; full mix test 1331 tests pass
  - Files: `test/support/conn_case.ex` or new `test/support/mobile_api_case.ex`, `test/language_app_web/controllers/mobile/contract_parity_test.exs` (plus ensure each endpoint test file from earlier phases exists)
  - Helpers: create mobile token for user + `put_bearer(conn, token)`, JSON request helpers, assert envelope helpers, upload helper, rate-limit/clock helpers reuse.
  - Parity tests mirror `api.contract.test.ts`: health/ping; login demo/me/bad creds/register/logout/token persistence; validation error envelope; catalog+dictionary+ETag; media manifest/full/Range/416/traversal; sync get/post; community list/upvote toggle/liked/levels; custom options/validate/list/invalid create; listening grade fail/pass/misses (with fake); practice config/assess 200 or 503 code; unauth 401 for sync/me/community/liked.
  - Run `mix test` full suite and fix any regressions (especially `ErrorJSON`, web auth flow, `practice_controller_test`, LiveView tests, `dev_seed_test`).

- [x] **P7-T3 Run mobile contract suite against Phoenix + CORS smoke + `mix precommit`** — done: mix dev.seed + server on 4010 with PRACTICE_ENABLED=false, contract suite 11 passed, CORS/Range/community curl smoke, format/compile/precommit clean
  - Seed dev/test: `mix dev.seed` (creates demo/community state), start server `PRACTICE_ENABLED=false PORT=4010 mix phx.server` (so practice assess returns deterministic 503 `assessment_unavailable`; ensure DeepSeek key available for listening grade or note local fake alternative).
  - Run from `/Users/nathan/coding/language_device/app`: `API_BASE_URL=http://localhost:4010 npm run test:contract` → expect `11 passed`. Fix any remaining field/status mismatches.
  - CORS curl `OPTIONS /api/v1/auth/login` with Origin/headers → 204 + expected `Access-Control-*`; spot-check media Range and community story readable IDs.
  - Run `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, then `mix precommit`; fix all issues. Manual/native smoke checklist from spec §9.3 noted for follow-up (login, sync hydration, community story word definitions/upvote, custom request polling, listening grade, practice disabled/enabled, media playback).

## Risks / self-check (deep)

1. **What could break existing web?** Router/endpoint/parser changes touch shared code paths. Mitigations: new `/api/v1` scopes only; `ErrorJSON` legacy shape untouched (API wrapper handles parser/404 envelopes); web `PracticeController` and `/uploads` untouched; `DevSeed` changes guarded and existing `learner_active` behavior preserved; run full `mix test` in P7-T2/T3.
2. **Riskiest assumptions**:
   - **Contract env**: dev `.env` has `TONEPERFECT_API_KEY` / DeepSeek keys. If practice is enabled in dev, the contract's 3-byte audio would hit the real provider and fail the accepted `200|503` branch. Run contract with `PRACTICE_ENABLED=false` (and document); ExUnit covers enabled path with Fake. Ensure listening grade works in the contract env (DeepSeek key present/working; otherwise use a deterministic dev adapter or flag).
   - **Absolute cover URL port**: `Endpoint.url()` lacks port 4010 in dev/test; derive base from request conn (or `MOBILE_PUBLIC_BASE_URL`) and test with a non-standard port.
   - **ContentIds cache staleness**: `SeedManifest.restore!` rebuilds chapter/sentence/token rows with new DB IDs. Must call `ContentIds.reset/0` from restore paths (and catalog cache invalidation via DB fingerprint) or mappings break after re-seed.
   - **Media manifest cost**: scanning/hashing 14,945 files (~226 MB) per request is unacceptable; lazy `:persistent_term` cache with reset hook, warm asynchronously if needed. Contract expects fast response.
   - **Framework error envelope**: Plug.Parsers and NoRoute errors would otherwise render legacy `ErrorJSON`; API-aware parser wrapper + `/api/v1/*path` catch-all must cover malformed JSON/oversized body/unknown routes and keep CORS headers.
   - **Story matching ambiguity**: `(hsk_level, title_zh)` has 3 collisions in 123 stories — always match seed story by `source: "seed"` + `cover_image_url` first.
   - **Words/unrecognized mismatch**: existing `WordPool.parse` drops non-Han; add a controller-level validation helper without changing LiveView behavior.
   - **Sync edge behavior**: non-castable `category_id`/FK fields and SQLite FK enforcement mean sync must pre-validate/translate and skip invalid rows inside one transaction; `ListeningMisses.record_result/4` is unsuitable for snapshot restore (increments/overwrites/deletes) — use direct upsert/delete.
   - **Custom media privacy**: public media route must allow only seed keys + keys referenced by published stories; draft/failed custom story media must remain inaccessible. Production R2 needs ranged streaming or verified presigned redirect.
   - **Oban async**: contract creates only invalid custom request (no generation dependency), but app polls statuses; serializer must reflect context status transitions and offset `storyId` matching community list.

## Open product decisions (assumed defaults; flag before/at review if different)

- Auto-accept Terms on mobile registration (vs returning `termsAcceptedAt: null` and requiring a future accept endpoint/app update).
- Mobile-prefixed rate-limit keys (isolated budgets from web; same numeric limits).
- Public media for published custom story media referenced keys (per current app's no-auth media fetch limitation).
- Mobile practice validation uses `422 validation_error` + `fields` (spec §3.7/§6.9) rather than web's legacy codes/404 for target.
