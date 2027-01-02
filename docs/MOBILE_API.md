# Mobile App API — Instructions for the Backend / API Agent

**Audience:** the agent implementing the mobile API in this Phoenix application.

**Goal:** add a JSON API under `/api/v1` that serves the BornFluent mobile app
(`/Users/nathan/coding/language_device`, Capacitor iOS + Android + mobile web),
**without changing or breaking the existing web LiveView app**.

**Source of truth for the wire format**

- The mobile app's TypeScript client is `app/src/lib/api.ts` in
  `/Users/nathan/coding/language_device/app`.
- A complete executable reference implementation of this contract (the local
  dev mock) is at `/Users/nathan/coding/language_device/api-mock/`
  (`src/app.mjs`, `src/content.mjs`, `src/store.mjs`). It is the best place to
  check exact JSON field names and edge-case status codes.
- The mobile app's API contract test suite is
  `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`.
  It must pass against your Phoenix implementation (see §9).
- Additional planning context:
  `/Users/nathan/coding/language_device/docs/MOBILE_API_PLAN.md` (earlier
  high-level contract; this document is more detailed and supersedes it where
  they differ).

---

## 0. TL;DR checklist for the implementer

1. Add a `/api/v1` JSON API with bearer-token auth. Do **not** touch the
   existing web routes, session cookie auth, `/practice/assess` (web CSRF
   route), `/uploads/*` (signed storage URLs), or any LiveView behaviour.
2. Use the **exact field casing** in §2 and the endpoint shapes in §3. The
   mobile app is strict about key names on some responses (notably `settings`,
   `user`, `story`, `custom requests`, `upvote`, listening misses).
3. Implement the **ID translation layer** in §4. This is critical: the mobile
   app bundles content with deterministic IDs, and the dictionary IDs in the
   mobile app do **not** equal the Phoenix DB `dictionary_entries.id` values.
   Without translation, community stories, listening grading, speaking
   practice, sync, and word saving will map to the wrong rows.
4. Media must be playable via plain `GET {API_BASE}/api/v1/media/<storage_key>`
   **without an `Authorization` header** for published content, supporting
   `Range` requests. `coverUrl` in API story payloads must be an **absolute
   URL** (native WebViews cannot resolve app-relative URLs against the API
   host).
5. Return every error as the JSON envelope in §2 (including 404/422/429/503).
6. Add CORS for Capacitor/web origins (§6).
7. Mobile registration must work **without a Cloudflare Turnstile token**
   (the current app sends only username/password; see §8).
8. For the contract tests, add dev/test-only seed parity (`demo` user + seeded
   progress + at least one published community story, §5). Never seed demo
   passwords in production.
9. Run the mobile contract suite against your server and add ExUnit tests for
   every endpoint (`test/language_app_web/controllers/mobile_*_test.exs`).

---

## 1. Mobile app facts you need

- **Location:** `/Users/nathan/coding/language_device/app` (React + Capacitor 7).
- **Local-first:** the app bundles the catalog (`public/content/catalog.json`,
  generated from the backend seed manifest; the current mobile snapshot has
  123 stories and needs rebuilding when the manifest adds stories), dictionary
  (`public/content/dictionary.json`, 11,008 entries),
  and covers; reading progress, vocabulary SRS, settings and offline downloads
  work offline. The API powers accounts, sync backup, community, custom-story
  generation, listening grading, speaking assessment and media delivery.
- **API base URL** (`app/src/lib/api.ts`):
  - `VITE_API_BASE_URL` env if set at build time;
  - Android native default `http://10.0.2.2:8787`, iOS simulator
    `http://localhost:8787`;
  - web dev/preview uses same-origin `/api/...` (proxied to the mock); real
    deployments must build with `VITE_API_BASE_URL` pointing at the Phoenix
    host, or serve the API from the same origin.
  - Native builds need an **absolute** API base URL.
- **Auth header:** `Authorization: Bearer <token>` on every authenticated call.
  Login/register return `{token, user}`; the app stores the raw token in
  `localStorage["bf:token"]` and in IndexedDB state, sends it as Bearer, and
  clears the session when `/api/v1/me` returns 401.
- **Errors:** the app's `ApiError` parses non-2xx JSON bodies as
  `{"error": {"code", "message", "fields"?: {...}}}`. It displays `message`
  and maps `fields` keys to form fields. Network failures are `status 0`.
- **Sync is best-effort/local-first:** the app debounces a full `POST /sync`
  ~600 ms after local mutations and silently ignores failures; `GET /sync` is
  called after login and on startup refresh. Failure or 401 must not break
  local use (except 401 on `/me` signs the user out).
- **Media:** audio/cover requests are made directly by HTMLAudio / native
  players / `<img>` and therefore **cannot attach a bearer header**. See §3.3.

---

## 2. Conventions

### 2.1 Request/response basics

- Base path: `/api/v1` (health `GET /health` and `GET /ping` already exist and
  must stay working; `GET /health` returns plain `ok`, `GET /ping` JSON
  `{"status":"ok","version":"..."}`).
- JSON request bodies (`Content-Type: application/json; charset=utf-8`) and
  JSON responses. UTF-8 for Chinese text.
- No CSRF token; do not run `protect_from_forgery` on `/api/v1` routes. Do not
  use the browser session cookie; bearer token only.
- Timestamps: ISO-8601 UTC strings (`2026-01-04T10:00:00Z` or with `.sssZ`),
  e.g. `DateTime.to_iso8601/1`.
- IDs: integers (numeric JSON numbers), except where noted.
- Unknown query params should be ignored; never 500 on bad input.
- Request body size limits: JSON ≤ ~1 MB; multipart audio ≤ 8 MB.

### 2.1.1 Study language parameter

All `/api/v1` endpoints accept an optional `language` query parameter (`zh` default, `ru`, `es`, and `fr` supported). Chinese requests without the parameter remain byte-for-byte compatible with the existing contract and deterministic IDs. Russian, Spanish, and French requests return their own catalog/dictionary/community/custom content with per-language deterministic ID namespaces; unknown languages return `422 validation_error` with `fields.language`. Practice assessment is disabled for Russian, Spanish, and French (`enabled: false`, `503` on assess) in v1. Media manifest requests accept `language` and return only that language's keys (`seed/...`, `ru/seed/...`, `es/seed/...`, or `fr/seed/...`). Spanish and French levels are CEFR 1..6 (A1–C2); listening and number-game endpoints are enabled for Spanish and French.

### 2.2 Error envelope and status codes

Every non-2xx response (API routes) must be:

```json
{
  "error": {
    "code": "snake_case_code",
    "message": "Human readable message shown to the learner",
    "fields": { "username": ["has invalid format"] }
  }
}
```

`fields` is optional (present for `422 validation_error`). Use:

| HTTP | `code` | When |
|---|---|---|
| 400 | `invalid_request` / `invalid_json` | malformed request |
| 401 | `unauthorized` / `invalid_credentials` | missing/expired/invalid bearer token, wrong login password |
| 403 | `forbidden` | authenticated but not allowed (e.g. accessing another user's attempt) |
| 404 | `not_found` | unknown route/resource/request/attempt |
| 413 | `payload_too_large` | body/audio over limit |
| 422 | `validation_error` | bad/missing fields; `fields: {field: [msg]}` |
| 429 | `rate_limited` | rate limit exceeded, include `Retry-After` seconds header |
| 503 | `assessment_unavailable` / `grader_unavailable` / `practice_unavailable` | provider not configured |
| 500 | `internal_server_error` | unexpected error (no secrets/stack traces) |

For 422, `fields` key names matter to the app in a few places:
- auth: `username`, `password`, `password_confirmation`
- custom create: `credits`, `terms_accepted`, `kind`, `format`, `title`,
  `prompt`, `word_list` (or `word_list_text`), `tag_ids` (or `tagIds`),
  `hsk_level` (or `hskLevel`), `voice`, `max_story_tokens` (or `maxStoryTokens`),
  `vocab_preference` (or `vocabPreference`)

### 2.3 Field casing (mixed on purpose — copy exactly)

The mobile app and mock use **camelCase for most objects** but **snake_case
for a few wrappers/fields**. Do not “normalize” the API globally.

| Payload | Casing | Exact keys |
|---|---|---|
| `user` | camelCase | `id`, `username`, `credits`, `termsAcceptedAt`, `createdAt` |
| `settings` | camelCase | `pinyinMode`, `showEnglish`, `toneColors`, `theme`, `fontSize`, `playbackSpeed`, `autoScroll`, `continuousReading`, `flashcardMode`, `shadowReading`, `shadowPauseSeconds`, `repeatSentence`, `repeatPauseSeconds` |
| `Story` / catalog / community nested story | camelCase | see §3.4 / Appendix A |
| `DictionaryEntry` | camelCase | `id`, `simplified`, `traditional`, `pinyin`, `definitions`, `hskLevel`, `pos`, `frequencyRank`, `audioKey` |
| sync (`GET/POST /sync`) | camelCase | `revision`, `settings`, `wordProgress[]`, `tags[]` (legacy `categories[]`), `storyProgress[]`, `listeningMisses[]`, `votes[]` |
| `CustomStoryRequest` | camelCase | `id`, `title`, `kind`, `format`, `prompt`, `hskLevel`, `maxStoryTokens`, `creditsCharged`, `vocabPreference`, `voice`, `wordList`, `status`, `error`, `storyId`, `createdAt`, `updatedAt` |
| `GET /custom/options` | **snake_case top-level** | `voices: [{id, label}]`, `max_story_tokens: {min,max,default}`, `credit_cost_per_token` |
| `POST /custom/word-list/validate` | snake_case wrapper (app accepts camel too) | `{recognized, unrecognized, hsk_level_hint: {suggested?, words?: [{word, level}], ...}}` |
| `GET /custom/requests` | camelCase | `{requests: [CustomStoryRequest], credits: number}` |
| community list entry | **snake_case wrapper** | `{story: Story, author_username, word_list, upvotes_count, upvoted, created_at}` |
| upvote response | **snake_case** | `{upvoted: boolean, upvotes_count: integer}` |
| community levels | snake_case | `{levels: [{level, count}]}` |
| listening grade | camel/simple | `{score, passed}` |
| listening misses | **snake_case** | `{missed_counts: {"1": n, …}, focus_sentence_ids: [int]}` |
| practice config | snake_case | `{enabled: boolean}` |
| practice assess/attempt response | wrapper camel/snake | `{attempt_id: int, result: PracticeResult}` (`result` keys follow §3.9) |
| media manifest | camel/snake | `{version, keys: [{key, bytes, sha256}]}` |

### 2.4 Rate limits

Mirror the existing web limits using `LanguageApp.RateLimiter`:
- login: 10 / 5 min per IP, 5 / 5 min per username
- register: 5 / 5 min per IP, 3 / 5 min per username
- practice assess: existing per-user limit (30 / 10 min default) +
  concurrency gate inside `Practice.assess_word/6` / `assess_sentence/6`
- On limit: `429` + `Retry-After` (seconds) + error envelope.

---

## 3. Endpoint reference

All routes are under `/api/v1` unless noted. `—` = public, `Bearer` =
requires `Authorization: Bearer <token>`, `optional Bearer` = works both ways,
`viewer_id` set when valid token present.

### 3.0 Summary table

| Method | Path | Auth |
|---|---|---|
| POST | `/api/v1/auth/register` | — |
| POST | `/api/v1/auth/login` | — |
| DELETE | `/api/v1/auth/session` | Bearer |
| GET | `/api/v1/me` | Bearer |
| GET | `/api/v1/catalog` | — |
| GET | `/api/v1/dictionary` | — |
| GET/HEAD | `/api/v1/media/*key` | — for published content (see §3.3) |
| GET | `/api/v1/media-manifest` | — |
| GET | `/api/v1/sync` | Bearer |
| POST | `/api/v1/sync` | Bearer |
| GET | `/api/v1/community/stories?level=` | optional Bearer |
| GET | `/api/v1/community/liked?level=` | Bearer |
| GET | `/api/v1/community/levels` | — |
| POST | `/api/v1/community/stories/:id/upvote` | Bearer |
| GET | `/api/v1/custom/options` | Bearer |
| POST | `/api/v1/custom/word-list/validate` | Bearer |
| POST | `/api/v1/custom/requests` | Bearer |
| GET | `/api/v1/custom/requests?limit=` | Bearer |
| GET | `/api/v1/custom/requests/:id` | Bearer |
| POST | `/api/v1/listening/grade` | Bearer |
| GET | `/api/v1/listening/misses` | Bearer |
| GET | `/api/v1/practice/config` | — |
| POST | `/api/v1/practice/assess` | Bearer |
| GET | `/api/v1/practice/attempts/:id` | Bearer |

### 3.1 Auth

#### `POST /api/v1/auth/register`
Request:
```json
{"username": "learner_01", "password": "password1234", "password_confirmation": "password1234"}
```
`password_confirmation` is optional (the register form sends it). **No
Turnstile token is sent** (see §8). Rate limit by IP and username.

Success `201` (200 also accepted by the app):
```json
{
  "token": "raw-urlsafe-base64-token",
  "user": {"id": 12, "username": "learner_01", "credits": 150,
           "termsAcceptedAt": null, "createdAt": "2026-01-01T00:00:00Z"}
}
```
Use `Accounts.register_user/1` (150 signup credits). Errors: `422 validation_error`
with `fields` for username/password; `429 rate_limited`.

#### `POST /api/v1/auth/login`
Request `{"username", "password"}`. Success `200 {token, user}`; bad credentials
`401 {"error":{"code":"invalid_credentials","message":"Invalid username or password"}}`;
rate-limited `429`. Use `Accounts.authenticate_user/2` + `Accounts.record_login/1`.

#### `DELETE /api/v1/auth/session`
Bearer. Delete the presented token (only that token, context `mobile_api`) → `204`
(no body). Idempotent: unknown token still `204` or `401` is fine, but with a valid
token delete it and return 204. The app clears its local session regardless.

#### `GET /api/v1/me`
Bearer. `200`:
```json
{
  "user": {"id": 12, "username": "demo", "credits": 150,
           "termsAcceptedAt": "2026-01-01T00:00:00Z", "createdAt": "2026-01-01T00:00:03Z"},
  "settings": {
    "pinyinMode": "smart", "showEnglish": false, "toneColors": true, "theme": "light",
    "fontSize": "medium", "playbackSpeed": 1.0, "autoScroll": true,
    "continuousReading": true, "flashcardMode": "read", "shadowReading": false,
    "shadowPauseSeconds": 3.0, "repeatSentence": false, "repeatPauseSeconds": 3.0
  }
}
```
`settings` must be **camelCase** (see §2.3) and reflect
`Settings.get_user_settings(user.id)` defaults without writing a row.
`401` for expired/revoked/missing token (the app signs out on `/me` 401).

### 3.2 Catalog & dictionary

#### `GET /api/v1/catalog`
Public. Returns `{version, stories: [Story...]}` where `Story` is the mobile
shape (Appendix A). It must include complete chapter → sentence → token trees
with audio storage keys and timings. `version` is any non-empty stable string
(e.g. digest of payload). Support `ETag` + `If-None-Match` → `304` with no body.
The contract test checks `stories.length > 0`, `stories[0].chapters` truthy,
`version` truthy, and `ETag` round-trip.

- Return published official stories (`status == "published"`, `source != "custom"`).
- **IDs must be mobile IDs** (§4), and token `dictionaryEntryId` must be a
  mobile dictionary ID. (The app currently uses its bundled catalog offline;
  this endpoint is for contract/refresh and future use, but it must be
  consistent because the contract test sends a catalog sentence id to
  `/listening/grade` and a catalog token dictionary id to `/practice/assess`.)

#### `GET /api/v1/dictionary`
Public. `{version, entries: [DictionaryEntry...]}`:
```json
{"id": 271, "simplified": "你", "traditional": "你", "pinyin": "nǐ",
 "definitions": ["you"], "hskLevel": 1, "pos": null, "frequencyRank": 3,
 "audioKey": "seed/audio/words/<24-hex>.mp3"}
```
IDs are **mobile dictionary IDs** (§4). `audioKey` is the deterministic word
clip key from `LanguageApp.Content.WordAudio.key(simplified, pinyin, "seed")`
(all 11,008 clips exist in the committed seed). Contract test checks
`entries.length > 1000` and the first `audioKey` starts with `seed/audio/words/`.
Support `ETag`/`304` if convenient; version non-empty.

### 3.3 Media

#### `GET` / `HEAD /api/v1/media/*key`
Public for all published/official content (and published custom stories — see
the privacy note below). `*key` is the raw storage key already present in the
DB/manifest, e.g.:
- `seed/audio/hsk1-1/chapter-1.mp3`
- `seed/audio/hsk1-1/chapter-1/sentence-1.mp3`
- `seed/audio/words/<hash>.mp3`
- `seed/covers/<slug>.svg`

Requirements:
- Resolve files from the local uploads root
  (`priv/static/uploads/<key>`) in dev/test, or stream/redirect from R2 in
  production. **Reject path traversal** (`..`, absolute paths, encoded slashes);
  validate against the seed manifest/known key shape → 404/400.
- Support `Range: bytes=start-end` → `206` with `Content-Range`,
  `Accept-Ranges: bytes`, `Content-Length`; invalid range → `416` with
  `Content-Range: bytes */size`. Support `HEAD`.
- `Content-Type`: `audio/mpeg` for `.mp3`, `image/svg+xml` for `.svg`,
  `image/png`, `application/json`, etc.
- `Cache-Control: public, max-age=31536000, immutable` for seed content.
- **No Bearer header is sent by the app for media** (native AVPlayer/ExoPlayer,
  HTMLAudio, `<img>`, offline downloader fetch without auth headers). Therefore
  `GET /api/v1/media/*key` must succeed unauthenticated for every audio/cover
  key referenced in `/catalog`, `/dictionary`, `/community/stories`, and
  `/custom/requests` published stories. The simplest compatible policy is:
  published media is public (keys are unguessable content hashes/names); draft
  or failed custom-story media must not be exposed. If you need private custom
  media, coordinate an app change first — the current mobile build cannot
  attach auth to media requests.
- Production R2: either proxy the bytes (best Range fidelity) or redirect to a
  presigned GET URL (R2 supports Range on the final URL; verify AVPlayer and
  ExoPlayer follow redirects with Range headers; the contract suite runs
  against Local storage so use `Plug.Conn.send_file` with offset/length there).

**Privacy note:** the `docs/MOBILE_API_PLAN.md` says custom media is private,
but the shipped mobile client resolves all media via
`GET {API_BASE}/api/v1/media/{storage_key}` with no auth. To accommodate the
current app, serve published custom story media through this public route (or
change the app to use signed URLs returned in the payload — not implemented).

#### `GET /api/v1/media-manifest`
Public. Used by the contract suite/offline downloads:
```json
{"version": "…", "keys": [{"key": "seed/audio/words/abc.mp3", "bytes": 12345, "sha256": "…"}]}
```
Build by scanning `priv/static/uploads/seed` (14k files). Cache the result in
`:persistent_term`/ETS (compute lazily or at boot in a background task; do not
recompute per request). `version` stable hash; ETag optional. Contract test
fetches a `.mp3` key from this list and exercises Range on it.

### 3.4 Community

Community entries wrap a complete mobile `Story` object. `Story` shape is in
Appendix A. **Always serialize the full tree** (chapters → sentences → tokens,
cast, cover, audio keys, timings) — the mobile reader opens community stories
directly from this payload stored in JS storage; there is no follow-up story
fetch.

#### `GET /api/v1/community/stories?level=`
Optional Bearer. Backed by
`CustomStories.list_community_stories(level, viewer_id: user && user.id)`.
Response:
```json
{
  "stories": [
    {
      "story": { /* complete Story with mobile IDs */ },
      "author_username": "demo_writer",
      "word_list": ["你", "好", "我"],
      "upvotes_count": 2,
      "upvoted": false,
      "created_at": "2026-01-04T10:00:00Z"
    }
  ],
  "liked": [ /* same entry shape, only when authenticated; [] for guests */ ]
}
```
`level` query accepts 1..9 or omitted/`all`. Guests get `liked: []` and
`upvoted: false` everywhere.

#### `GET /api/v1/community/liked?level=`
Bearer. `{stories: [entry...]}` from `CustomStories.list_liked_community_stories/2`.

#### `GET /api/v1/community/levels`
Public. `{levels: [{level: 1, count: 12}, …]}` derived from
`CustomStories.list_community_hsk_levels/0` + counts. (App also derives levels
from stories if absent, but implement this endpoint.)

#### `POST /api/v1/community/stories/:id/upvote`
Bearer. Toggle one upvote for the current user on a published community story
(`CustomStories.toggle_upvote/2`). `:id` is the **mobile story ID** (decode
offset IDs per §4). Response:
```json
{"upvoted": true, "upvotes_count": 3}
```
Unknown story → 404 envelope; unauthenticated → 401.

### 3.5 Custom stories

All require Bearer. Use `LanguageApp.CustomStories` and existing
`GenerateStoryWorker` via `CustomStories.create_request/3`. Never generate or
validate AI content in the controller.

#### `GET /api/v1/custom/options`
```json
{
  "voices": [{"id": "zh-CN-XiaoxiaoNeural", "label": "Xiaoxiao · warm female"}, …],
  "max_story_tokens": {"min": 30, "max": 500, "default": 90},
  "credit_cost_per_token": 1
}
```
Build voices from `LanguageApp.Content.Speech.voice_options/0` (label, voice) →
`[{id: voice, label: label}]`; ensure the default voice is included.
Limits from `Content.StoryLength.{min_tokens,max_tokens,default_tokens}` (§ they
are 30/500/90). Cost per token is 1 (see `CustomStories.story_credit_cost/1`).

#### `POST /api/v1/custom/word-list/validate`
Request `{"text": "苹果 猫 qwerty 旅游"}`. Use
`CustomStories.word_list_breakdown/1` + `CustomStories.hsk_level_hint/2`.
Response (shape used by the mock; app also tolerates camelCase/`above_words`):
```json
{
  "recognized": ["苹果", "猫", "旅游"],
  "unrecognized": ["qwerty"],
  "hsk_level_hint": {
    "suggested": 3,
    "words": [{"word": "苹果", "level": 3}, {"word": "猫", "level": 2}, {"word": "旅游", "level": 2}],
    "above_words": ["苹果"]
  }
}
```
Requirements: reference `hsk_level_hint/2` returns a map with
`selected_level`, `suggested_level`, `above_words`, `above_count` or `nil`.
`POST` body does not include `selected_level` in the mobile app (word-list
validation happens before/independent of HSK selection; the app derives its own
hint threshold against the selected HSK via `words[].level` and/or
`above_words`). Include `words: [{word, level}]` for every recognized word (as
in the mock) and `suggested` = the maximum word level (or `nil` if none), plus
`above_words`/`suggested_level` aliases if convenient. `unrecognized` must list
words to discard (non-blocking). Empty input → `{recognized: [], unrecognized: [], hsk_level_hint: null}`.

#### `POST /api/v1/custom/requests`
Request (exact keys the app sends):
```json
{
  "kind": "word_list",                // "prompt" | "word_list" | "known_words"
  "format": "story",                  // "story" | "dialogue"
  "title": "My Cat",                  // optional, "" allowed
  "prompt": "",                       // non-empty for kind=prompt
  "word_list_text": "苹果 猫",        // non-empty for kind=word_list
  "hsk_level": 1,                     // 1..9
  "vocab_preference": "level",        // "level" | "my_words"
  "voice": "zh-CN-XiaoxiaoNeural",
  "max_story_tokens": 90,             // 30..500
  "tagIds": []                        // optional user-owned vocabulary tags/categories
}
```
Backend mapping:
- Parse `word_list_text` with `CustomStories.parse_word_list/1` into `word_list`
  for the Request attrs (for `kind: "known_words"`, use empty list; the worker
  uses the user's known words, filtered to `tagIds` when provided). `tagIds`
  (or `tag_ids`) is an optional list of the user's vocabulary tag/category ids;
  for `kind: "known_words"` it restricts the word pool to words in those
  categories, and for `kind: "word_list"` it adds those category words to the
  selected word pool. Selected words are the primary mandate for generation;
  the worker generates multiple candidates and picks the one with the most
  selected words used, and custom stories never fail due to above-level or
  unknown/hard words. Foreign or unknown tag ids are rejected with a 422
  `tag_ids` field error (mixed valid/owned ids keep owned ids).
- `prompt`: trim; treat `""` as nil for non-prompt kinds.
- Treat `vocab_preference: "my_words"` as the reference preference (map to the
  allowed enum in `Request.changeset`; redirect `"level"` otherwise). For
  `known_words`, force/accept `"level"` (app already sends `"level"`).
- Call `CustomStories.create_request(user.id, attrs)`; it checks terms
  acceptance, reserves credits (`max_story_tokens` credits), discards
  unrecognized words, enqueues Oban. `{:error, changeset}` → `422
  validation_error` with `fields` keys (use `:credits` → `"credits"`,
  `:terms_accepted` → `"terms_accepted"`, `:hsk_level`, `:max_story_tokens`,
  `:format`, `:kind`, `:prompt`, `:word_list`, `:voice`, `:vocab_preference`).
  `{:error, {:enqueue_failed, _}}` → 500/503 envelope; do not debit credits
  (the context already rolls back).
- Success `201`:
```json
{"request": {
  "id": 2, "title": "My Cat", "kind": "word_list", "format": "story",
  "prompt": null, "hskLevel": 1, "maxStoryTokens": 90, "creditsCharged": 90,
  "vocabPreference": "level", "voice": "zh-CN-XiaoxiaoNeural",
  "wordList": ["苹果", "猫"], "tagIds": [], "status": "queued",
  "error": null, "storyId": null,
  "createdAt": "2026-12-24T00:18:57.764Z", "updatedAt": "2026-12-24T00:18:57.764Z"
}}
```
`status` is one of `queued | processing | published | failed` (the app polls
every 2.5 s while any request is `queued`/`processing`; `processing` is
displayed as “Generating”; `published` should include `storyId`; `failed`
should include a human `error` message). `wordList` is the recognized word list
stored on the request. `prompt` is a string or null. `title` string or null.
The `Request.changeset` currently may not have a `hsk_level`/`voice`/`format`
field for all kinds — check `lib/language_app/custom_stories/request.ex`; the
serializer should emit the stored values with defaults matching what the app
sent. Model on the reference LiveView's rendering (`custom_story_live.ex`).

#### `GET /api/v1/custom/requests?limit=10`
Bearer. `{requests: [CustomStoryRequest…], credits: user.credits}` (limit
clamped 1..50, default 10). `CustomStories.list_user_requests(user_id, limit:)`
with `story` maybe preloaded; map to camelCase. Published requests must have
`storyId` set (mobile story ID per §4 — the app uses it to find the story in
`/community/stories`; published custom stories must therefore also appear in
the community list). Credits should reflect current user balance.

#### `GET /api/v1/custom/requests/:id`
Bearer. `{request: CustomStoryRequest}` owned by the user else 404. `:id` is
the request id (DB id — the app only gets this from create/list responses).

### 3.6 Listening game

The mobile app computes listening rounds **locally** from its bundled official
catalog (mobile sentence IDs). It calls the API only to grade answers and to
fetch/record misses.

#### `POST /api/v1/listening/grade`
Bearer. Request `{"sentence_id": 101001, "answer": "你好"}`. `sentence_id` is a
**mobile sentence ID** (§4). Translate to the DB sentence (must be published,
official/non-custom; mobile catalog has only official seed stories → 404/422
for unknown). Grade with `LanguageApp.Content.ListeningGrader.grade(sentence,
answer)` (passing score 80; non-Chinese answers capped at 90; max 300
graphemes; validate empty/too-long answers → 422 envelope). On success:
```json
{"score": 100, "passed": true}
```
Persist the result server-side with `Library.ListeningMisses.record_result/4`
(pass ≥ 80 clears the miss; failure increments `miss_count`, stores
`last_score`). Provider/DeepSeek errors → `503 {"error":{"code":"grader_unavailable",…}}`.
Rate-limit grading if you have a suitable key (mirror web behaviour/limits) and
never expose provider details.

#### `GET /api/v1/listening/misses`
Bearer. Response (snake_case keys):
```json
{"missed_counts": {"1": 0, "2": 0, "3": 0, "4": 0, "5": 0, "6": 0, "7": 0, "8": 0, "9": 0},
 "focus_sentence_ids": [101001, 102003]}
```
Use `ListeningMisses.missed_counts(user.id)` and
`ListeningMisses.list_focus_sentence_ids(user.id, level, 10)` for each level
(1..9), collecting focus IDs; return **mobile sentence IDs** (translate DB
sentence IDs back via §4; seed sentences only). `missed_counts` must have
string keys 1..9 for all levels (missing level = 0). The app treats this as
best-effort hydration; local misses remain source of truth offline.

### 3.7 Speaking / pitch practice

Mirror the existing web controller's validation/rules but with Bearer auth and
JSON responses. Read `lib/language_app_web/controllers/practice_controller.ex`
and `lib/language_app/practice.ex` first; reuse the same allowed MIME types,
8 MB max, rate limiting, concurrency gate and error mapping.

#### `GET /api/v1/practice/config`
Public. `{"enabled": Practice.assessment_enabled?()}`.

#### `POST /api/v1/practice/assess`
Bearer, `multipart/form-data` fields:
- `kind`: `"word"` or `"sentence"`
- `target_id`: **mobile** dictionary entry ID for words, **mobile** sentence ID
  for sentences (§4). Translate to the DB `DictionaryEntry` / `Sentence`
  (published official content; reject unknown → 422 `fields: {target_id: ["does not exist"]}`).
- `audio`: file (`audio/webm`, `audio/ogg`, `audio/mp4`, `audio/m4a`,
  `audio/wav`, `audio/mpeg` and their common variants; accept the same set as
  the web controller; ≤ 8 MB; required). Missing/oversized → 422/413 envelopes.

When assessment is disabled (`not Practice.assessment_enabled?()`), after
validating auth/basic fields, return **503**:
```json
{"error": {"code": "assessment_unavailable", "message": "Speaking assessment is not configured."}}
```
The app checks `code === "assessment_unavailable"` or `status === 503` and
shows the reference “not configured” state. (Prefer this code over the web's
`practice_unavailable` so the mobile message is exact.)

When enabled, call `Practice.assess_word/6` / `assess_sentence/6` with the
audio bytes/filename/content_type and return `200`:
```json
{"attempt_id": 42, "result": { /* Practice.result_for_attempt(attempt) */ }}
```
`result` must be the JSON-friendly payload from
`Practice.result_for_attempt(attempt)` (includes `kind`, `sentence_id`, `text`,
`scores`, `syllables`, `characters` for sentences, `chart`, `summary`, etc.).
The app verifies `result.kind`, `result.text`, `result.sentence_id`, and (if
present) `result.dictionary_entry_id` against the selected item; **translate
`result.sentence_id` back to the mobile sentence ID** and set
`result.dictionary_entry_id` to the mobile dictionary ID for word attempts
(or omit optional fields safely, but sentence_id/text matching is essential).
Provider errors mapped like the web controller (`429`, `503`, `502`, etc. with
JSON envelope; no secrets). Rate limits same as web.

#### `GET /api/v1/practice/attempts/:id`
Bearer. Return attempts owned by the current user else 404/403 envelope:
`{"attempt_id": id, "result": Practice.result_for_attempt(attempt)}` with the
same ID translation (`sentence_id`, `dictionary_entry_id` mobile IDs). The app
uses this to restore a result from the URL (`?attempt=42`).

### 3.8 Sync (local-first backup/restore)

Both require Bearer. The mobile app owns local state and pushes a full snapshot
after mutations; treat endpoints as idempotent upserts. See §4 for ID
translation and §3.8.1 for the exact payload.

#### `GET /api/v1/sync`
Response:
```json
{
  "revision": 12,
  "settings": { /* camelCase UserSettings */ },
  "wordProgress": [
    {"dictionaryEntryId": 271, "status": "learning", "dueAt": "2026-12-23T23:00:00Z",
     "intervalDays": 0.0, "easeFactor": 2.5, "reps": 0, "lapses": 0,
     "knownStreak": 0, "lastReviewedAt": null, "categoryId": null, "tagIds": [],
     "referenceSentenceId": null, "updatedAt": "2026-12-23T23:00:00Z"}
  ],
  "tags": [{"id": 1, "name": "Animals", "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"}],
  "categories": [{"id": 1, "name": "Animals", "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"}],
  "storyProgress": [
    {"storyId": 1, "chapterId": 101, "sentenceId": 101001, "percentComplete": 35.0,
     "completedAt": null, "lastReadAt": "2026-01-01T00:00:00Z",
     "updatedAt": "2026-01-01T00:00:00Z"}
  ],
  "listeningMisses": [
    {"sentenceId": 101001, "missCount": 1, "lastScore": 40, "lastMissedAt": "2026-01-01T00:00:00Z"}
  ],
  "votes": []
}
```
- `wordProgress` maps `user_word_progress` rows for the user; `status` is
  `new|saved|learning|known|needs_practice` (the app only persists non-new rows;
  include all rows or at least non-new); `dueAt`/`lastReviewedAt` null or ISO;
  `dictionaryEntryId` **mobile dictionary ID**; `tagIds` is the sorted list of
  DB tag IDs attached to the word; `categoryId` is the legacy single-category
  alias for the first tag (or null); `referenceSentenceId` mobile sentence ID
  or null.
- `storyProgress` maps `user_story_progress` rows; `storyId`/`chapterId`/
  `sentenceId` are **mobile IDs** (seed or offset custom IDs, §4).
- `tags` are the user's vocab tags (`id`, `name`, `createdAt`, `updatedAt`).
  `categories` is a legacy alias carrying the same array so older builds keep
  working.
- `listeningMisses` from `user_listening_misses` with **mobile sentence IDs**.
- `settings` from `Settings.get_user_settings(user.id)` in camelCase.
- `revision` is a durable monotonically increasing per-user integer. The app
  stores the latest revision returned by GET/POST sync and sends it back as
  `baseRevision` on the next POST; a legacy `baseRevision: 0` is not authorized
  for destructive listening-miss replacements.

#### `POST /api/v1/sync`
Request from the app:
```json
{
  "baseRevision": 13,
  "settings": { /* camelCase settings */ },
  "wordProgress": [ /* same shape as GET; tagIds replaces categoryId when present */ ],
  "tags": [{"id": 1, "name": "Animals", "createdAt": "...", "updatedAt": "..."}],
  "categories": [{"id": 1, "name": "Animals", "createdAt": "...", "updatedAt": "..."}],
  "storyProgress": [ /* same shape */ ],
  "listeningMisses": [{"sentenceId": 101001, "missCount": 1, "lastScore": 40, "lastMissedAt": "..."}]
}
```
Semantics (last-write-wins is fine; local-first):
- Upsert settings into `user_settings` (insert defaults if missing; validate
  ranges/enums like `Settings.update_user_settings/2`; ignore invalid fields or
  clamp rather than failing the whole sync).
- Upsert word progress by `(user_id, dictionary_entry_id)` using the mobile
  dictionary ID translated to the DB entry; keep SRS fields
  (`status, due_at, interval_days, ease_factor, reps, lapses, known_streak,
  last_reviewed_at`), update only if incoming `updatedAt` is newer than stored
  or always (LWW with timestamps; rows have `updated_at`). Apply tags from
  `tagIds` (`[]` clears all, `null` leaves tags unchanged, exact set of client
  tag IDs otherwise, unknown IDs are dropped) or the legacy single
  `categoryId`: `null` clears all tags; an ID already present in the word's
  tags leaves the tag set unchanged (idempotent echo); a new ID replaces the
  lowest-id primary tag once while keeping other tags (replays with the same
  ID are idempotent); an unknown or deleted-category ID leaves surviving tags
  unchanged. Malformed non-list `tagIds` or non-integer `categoryId` values
  skip the row instead of clearing tags. Omit both keys to leave tags
  unchanged. Map tag names/ids after upserting `tags`/`categories`.
- Tags: `tags` (or legacy `categories`) are upserted by name for the user;
  client IDs are mapped to canonical server tag IDs in `serverState`, and
  stale snapshots respect rename/delete tombstones. App never sends
  `deleteTags`/`deleteCategories` today.
- Story progress: translate `storyId/chapterId/sentenceId` mobile → DB and
  upsert `user_story_progress` by `(user_id, story_id)`; validate chapter/
  sentence belong to that story (skip invalid rows rather than failing).
- Listening misses: input is the **authoritative current set** only when
  `baseRevision` matches the current durable revision. Replace/delete rows not
  present in the incoming list and upsert the provided ones (each row requires
  `lastMissedAt`; invalid/unknown rows are skipped without deleting existing
  misses). An explicit empty array clears all misses only when authorized.
  Omitting `listeningMisses` or sending `null` is a no-op that preserves misses.
- Do not delete word/story progress rows absent from the payload (logout resets
  local state; absence is not a delete signal).
- Return `200`:
```json
{"revision": 13, "applied": 7, "serverState": { /* same shape as GET /sync */ }}
```
`applied` = count of upserted records. On malformed payload: `422` envelope or
ignore invalid rows; never 500 on unknown IDs. Sync must be transactional per
request to avoid partial state.

### 3.9 Custom/community story ID offsets and `PracticeResult`

- `PracticeResult` keys (from `Practice.result_for_attempt/2` after Jason
  encoding) include at least: `attempt_id`, `kind`, `sentence_id`, `text`,
  `assessable`/`assessable?`, `reason`, `message`, `scores`, `syllables`,
  `characters` (sentences), `sandhi_notes`, `notes`, `summary`, `chart`,
  `provider`, `engine_route`, `model_version`, `duration_ms`, `credits`,
  `latency_ms`, `test?`/`is_test`. Keep them exactly as the reference emits
  (the app's `practiceTypes.ts` is deliberately flexible; `kind`, `text`,
  `sentence_id` are validated for restoring attempts).

---

## 4. Content IDs — the critical cross-system detail

The mobile app ships a **bundled catalog and dictionary** generated from the
reference seed files by
`/Users/nathan/coding/language_device/scripts/build-content.mjs`. It resolves
tokens to dictionary entries by numeric ID, and sends those IDs back to the
API (sync, practice, listening misses, upvote). Phoenix DB IDs are assigned in
a different order (for example, mobile `你` = **271**, mobile `谢谢` = **410**,
whereas a sample Phoenix dev DB has `你` = 69 and `谢谢` = 432). **Do not expose
raw DB IDs for content to the mobile API.** Build a small translation module,
e.g. `LanguageApp.MobileAPI.ContentIds` (or `LanguageApp.MobileContentIds`).

### 4.1 Mobile ID algorithms (must match exactly)

Sources (in this repo): `priv/repo/seed_data/stories.json` (156 stories; the
first 123 legacy stories keep their original IDs), `priv/repo/seed_data/ru/stories.json` (19 stories),
`priv/repo/seed_data/es/stories.json` (37 stories), `priv/repo/seed_data/fr/stories.json` (19 stories),
`priv/data/hsk_words.json` (11,092 rows → 11,008 deduped entries),
`priv/data/ru/words.json` (317 entries), `priv/data/es/words.json` (549 entries),
and `priv/data/fr/words.json` (520 entries). Per-language dictionary story IDs use
that language's manifest order and its own audio key prefix (`seed/`, `ru/seed/`, `es/seed/`, `fr/seed/`).

1. **Dictionary mobile ID** — 1-based index of the first occurrence of
   `(simplified, pinyin || "")` when iterating `hsk_words.json` in file order
   and skipping duplicates (same key). Total 11,008. Examples: `你/nǐ` → 271,
   `谢谢/xièxie` → 410. `DictionaryEntry` fields: `id` (mobile), `simplified`,
   `traditional`, `pinyin`, `definitions` (array of strings from the dataset),
   `hskLevel`, `pos`, `frequencyRank`, `audioKey`.
   `audioKey` = `LanguageApp.Content.WordAudio.key(simplified, pinyin, "seed")`
   = `seed/audio/words/<first 24 lowercase hex of sha256(simplified <> <<0>> <>
   pinyin)>.mp3` (all 11,008 seed clips exist under `priv/static/uploads/`).
2. **Story mobile ID** — 1-based index of the story in the
   `priv/repo/seed_data/stories.json` `stories` array (manifest order). Story 1
   is `authored-hsk1-01` (“Hello!” / “你好！”).
3. **Chapter mobile ID** — `story_mobile_id * 100 + chapter_array_index + 1`
   where index is the chapter's 0-based position in that story's manifest
   `chapters` array (e.g., story 1 chapter 1 → 101; story 26 chapter 3 → 2603).
4. **Sentence mobile ID** — `chapter_mobile_id * 1000 + sentence_array_index + 1`
   (e.g., story 1 first sentence → 101001; max = 15,603,006). Use the index in
   the manifest's ordered `sentences` array.
5. **Token `dictionaryEntryId`** — map `token.dictionary_simplified` +
   `token.dictionary_pinyin` through the dictionary map (fallback: first entry
   with the simplified form). 15,349 tokens; 256 have no matching entry → null.

**Manifest order is an append-only contract.** Existing stories must never be
reordered, inserted before, or removed because that renumbers every following
story/chapter/sentence mobile ID (shipped apps and saved `referenceSentenceId`
values would then resolve to unrelated sentences). Add new stories only at the
end of the manifest: `SeedManifest.save!/2` preserves order and
`SeedManifest.upsert_story/3` replaces matching stories in place. The first 123
Chinese stories, first 9 Russian stories, all 37 Spanish seed stories, and all 19 French seed stories are pinned by
`test/fixtures/legacy_mobile_story_order.json` + `content_ids_test.exs`.

Ranges used by the bundled catalog (avoid collisions for custom stories):
stories `1..156`; chapters `101..15603`; sentences `101001..15603006`.

Per-language IDs use the same algorithms independently. For French, dictionary
IDs are the 1-based index of the first occurrence of `(simplified, pinyin || "")`
in `priv/data/fr/words.json` (520 entries; examples: `de/de` → 1,
`famille/famille` → 82, `école/école` → 83), and story IDs follow
`priv/repo/seed_data/fr/stories.json` manifest order (`fr1-1` = 1 ... `fr6-3` = 19).
French bundled ID ranges: stories `1..19`; chapters `101..1903`; sentences
`101001..1903005`.

### 4.2 Matching manifest/mobile content to DB rows

On the Phoenix side, build/cache (ETS/`:persistent_term` at boot or first use):

- **Dictionary:** map `(simplified, pinyin)` → mobile ID (index) and mobile ID →
  `(simplified, pinyin)`; DB `dictionary_entries` are looked up by
  `(simplified, pinyin)` (they already have unique index). For duplicate
  simplified forms use pinyin to disambiguate; fallback to the DB entry with
  minimum id like `Vocabulary.get_dictionary_entry_by_simplified/2`.
- **Stories:** match each manifest story to its DB `stories` row. Good keys:
  `cover_image_url` is the seed storage key `seed/covers/<slug>.svg` (or
  `coverKey`); fallback `(title_zh, hsk_level, source: "seed")`. Seed restore
  (`SeedManifest.restore_missing!/2`) matches stories by source + cover key, so
  this is reliable. Map chapters by `position` index and sentences by
  `position` index.
- Cache the reverse maps: DB story id ↔ mobile story id; DB chapter id ↔
  mobile chapter id; DB sentence id ↔ mobile sentence id.

### 4.3 Translation rules at the API boundary

| API area | Outbound (DB → mobile) | Inbound (mobile → DB) |
|---|---|---|
| `GET /dictionary` | use mobile dictionary IDs + audioKey | — |
| `GET /catalog` | stories/chapters/sentences mobile IDs; token dictionaryEntryId mobile | — |
| Community/custom story payloads | custom story IDs use offset namespace (§4.4); token dictionaryEntryId **mobile dictionary ID**; audioKeys raw storage keys; `coverUrl` absolute | — |
| `GET/POST /sync` | `wordProgress.dictionaryEntryId` mobile dict ID; `referenceSentenceId` mobile sentence ID; `storyProgress` mobile story/chapter/sentence IDs (seed or offset custom); `listeningMisses.sentenceId` mobile sentence ID | translate all corresponding IDs to DB rows for persistence (seed IDs via manifest maps; custom IDs decode offsets) |
| `POST /listening/grade` | — | `sentence_id` mobile → DB sentence (seed) |
| `GET /listening/misses` | `focus_sentence_ids` mobile IDs | — |
| `POST /practice/assess` | response `result.sentence_id` / `result.dictionary_entry_id` mobile IDs | `target_id` mobile dictionary entry ID or mobile sentence ID → DB row |
| `GET /practice/attempts/:id` | same result ID translation | — |
| `POST /community/stories/:id/upvote` | — | story `:id` mobile custom ID → DB story id (decode offset) |
| `GET /community/*` | story id custom offset + chapter/sentence offsets | — |

Unknown/invalid IDs: endpoints that take a single target (practice, listening,
upvote, custom request) should return `404`/`422` JSON envelopes; sync should
skip invalid rows and still return `serverState` (never crash). The mobile app's
offline word list only contains official bundled vocabulary; practice/listening
only target official catalog items (seed stories), so seed translation covers
those flows.

### 4.4 Custom/community story IDs (avoid collisions)

Custom stories are not in the bundled catalog, so the app stores/uses whatever
IDs the API returns. To avoid collisions with bundled IDs and between seed
stories and custom stories, expose offset IDs for custom stories:

- `story`: `1_000_000 + db_story.id`
- `chapter`: `10_000_000 + db_chapter.id`
- `sentence`: `100_000_000 + db_sentence.id`

Decode these on inbound routes/sync. Keep them stable across requests/polls.
(The mock uses 9001/9002 for two seed-derived demo stories; real custom stories
must use a non-colliding scheme like the above.) If you prefer not to offset,
you may expose DB IDs only if you guarantee they never fall inside the bundled
ranges above and never change; offsets are safer.

### 4.5 Story payload shape (`Story`)

Must be identical in `catalog`, `community/stories`, and `custom`-published
references (see Appendix A for a full example):

```json
{
  "id": 1, "slug": "authored-hsk1-01",
  "titleZh": "你好！", "titleEn": "Hello!",
  "description": "Two new students…", "hskLevel": 1,
  "source": "seed", "status": "published",
  "publishedAt": "2026-12-21T07:15:56Z",
  "cast": {"characters": ["思齐", "雪丽"], "genders": {"narrator": "female"},
           "voices": {"narrator": "zh-CN-XiaohanNeural"}},
  "coverKey": "seed/covers/authored-hsk1-01.svg",
  "coverUrl": "https://your.host/api/v1/media/seed/covers/authored-hsk1-01.svg",
  "chapters": [
    {"id": 101, "position": 0, "titleZh": "你好！", "titleEn": "Hello!",
     "audioKey": "seed/audio/authored-hsk1-01/chapter-1.mp3",
     "audioDurationMs": 36144,
     "sentences": [
       {"id": 101001, "position": 0, "zhText": "你好！", "pinyin": "Nǐ hǎo!",
        "enText": "Hello!", "speaker": "思齐",
        "audioKey": "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3",
        "englishAudioKey": "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3",
        "audioStartMs": 0, "audioEndMs": 1872,
        "tokens": [
          {"position": 0, "surface": "你", "pinyin": "nǐ", "hskLevel": 1,
           "charStart": 0, "charEnd": 1, "startMs": 50, "endMs": 450,
           "dictionaryEntryId": 271}
        ]}
     ]}
  ]
}
```
Notes:
- `audioKey`/`englishAudioKey` are raw storage keys (or null if absent);
  `audioStartMs`/`audioEndMs` are absolute offsets within the chapter MP3;
  token `startMs`/`endMs` are relative to the sentence clip (same semantics as
  the web reader's `reader_live.ex` media contract).
- `coverUrl` must be an **absolute URL** for community/custom stories (native
  WebViews resolve `/path` against `capacitor://localhost`, not the API host).
  Recommended: build an absolute URL from the configured endpoint URL plus
  `/api/v1/media/<coverKey>` (e.g.
  `Endpoint.url() <> "/api/v1/media/" <> cover_key`; `~p` verified routes may
  escape slashes — verify the output), and serve it publicly through media. For `/catalog` you may also return an absolute
  URL; the mobile app bundles official covers, so catalog `coverUrl` is only
  used if the app later refreshes from the API.
- `publishedAt` ISO or null. `source`: `"seed" | "generated" | "custom"`.
- `cast` can be null/omitted; if present keep the reference shape (map with
  `characters`, `genders`, `voices`).

---

## 5. Dev/test seed parity required by the contract suite

The contract tests (and the mobile app's dev/demo flows) assume a seeded
`demo` / `password1234` account with a known local-first state, plus at least
one published community story. Add this **only in dev/test** (e.g., extend
`LanguageApp.DevSeed` guarded by `Mix.env() != :prod`, or a dedicated
`mix mobile.seed` / seed block; do not create these accounts in production).

`demo` (password `password1234`, terms accepted, 150 credits initially—unless a
contract test creates requests and consumes credits; keep default settings):
- Settings: defaults (`pinyinMode "smart"`, `showEnglish false`, `toneColors
  true`, `theme "light"`, `fontSize "medium"`, `playbackSpeed 1.0`, `autoScroll
  true`, `continuousReading true`, `flashcardMode "read"`, `shadowReading
  false`, `shadowPauseSeconds 3.0`, `repeatSentence false`,
  `repeatPauseSeconds 3.0`).
- Word progress (look up by simplified in dictionary; store DB rows; mobile
  serializer returns mobile IDs):
  | word | status | due |
  |---|---|---|
  | 谢谢 | `known` | null |
  | 我们 | `learning` | in the past (immediately due) |
  | 今天 | `needs_practice` | in the past |
  | 学校 | `known` | null |
  | 朋友 | `learning` after a `:good` review (reps 1, ease 2.5, interval 1.0, due ~tomorrow, `lastReviewedAt` now) | future |
  | 老师 | `saved` | null |
- Story progress: story 1 (“Hello!” / manifest index 1) at 35 % in progress
  (chapter: `min(1, chapters_count-1)`, sentence: first sentence, `lastReadAt`
  a couple of hours ago, `completedAt` nil); story 2 at 100 % completed
  (last chapter, last sentence, `completedAt` set yesterday, `lastReadAt` set).
- `GET /sync` for `demo` must return non-empty `wordProgress` and
  `storyProgress` including storyId 1 (the contract test checks
  `wordProgress.length > 0` and `storyProgress` storyIds contains 1; settings
  and tags arrays present).
- At least **one published community story** (`source: "custom"`,
  `status: "published"`, linked custom request with `word_list`, author set) so
  `GET /community/stories` returns `stories.length > 0` with a non-empty
  `author_username`, `word_list` array, upvote toggle working. (The mock
  derives two demo stories from catalog stories; in Phoenix you can seed one
  published custom story/request in dev/test, or adjust the contract test's
  empty-community assumption if you deliberately run a clean community DB.
  Recommended: seed one in dev/test.)
- `learner_active` / `password1234` already exists in `DevSeed`; keep it.

Contract test cleanup expectations: `POST /auth/register` in the test creates a
unique `contract_<timestamp>` user then logs it out; it must not affect `demo`.
Tests toggle an upvote on and off (state ends unchanged), grade one wrong and
one correct listening answer for story 1's first sentence (records/clears a
miss), create one custom request (if enough credits; `demo` has credits) — keep
enough credits for the single create (`90` default tokens) and validation
tests don't create requests with invalid fields.

---

## 6. Suggested Phoenix implementation blueprint

### 6.1 Files/modules (suggested)

```
lib/language_app/mobile_ids.ex                 # ContentIds: manifest/dictionary mobile maps + translation
lib/language_app_web/plugs/mobile_cors.ex     # CORS headers + OPTIONS
lib/language_app_web/plugs/fetch_mobile_user.ex  # optional bearer auth
lib/language_app_web/plugs/require_mobile_user.ex
lib/language_app_web/controllers/mobile/      # or mobile_*_controller.ex
  auth_controller.ex
  me_controller.ex
  catalog_controller.ex
  media_controller.ex
  sync_controller.ex
  community_controller.ex
  custom_story_controller.ex
  listening_controller.ex
  practice_controller.ex
lib/language_app_web/mobile_json.ex           # serializers (user, settings, story, request, sync, errors)
test/language_app_web/controllers/mobile_*_test.exs
```

### 6.2 Accounts / mobile tokens

Add functions in `LanguageApp.Accounts` (and helpers in
`lib/language_app/accounts/user_token.ex`) without changing web session
behaviour. The existing `users_tokens` table stores `SHA-256(raw)` in `token`,
`context`, `user_id`, `inserted_at`; `UserToken.build_session_token/1` hard-codes
`context: "session"` and a 14-day validity cutoff in `verify_session_token_query/1`.
Add `"mobile_api"` context with a 30-day cutoff:

```elixir
# UserToken
def build_mobile_token(%{id: user_id}) do
  raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  token = %__MODULE__{token: :crypto.hash(:sha256, raw), context: "mobile_api", user_id: user_id}
  {raw, token}
end

def verify_mobile_token_query(raw) when is_binary(raw) do
  hashed = :crypto.hash(:sha256, raw)
  cutoff = DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)
  {:ok, from t in __MODULE__, where: t.token == ^hashed and t.context == "mobile_api" and t.inserted_at > ^cutoff, select: t.user_id}
end
```

(Adapt to the actual `UserToken` schema/insert helper; ensure `inserted_at` is
set by the repo schema/timestamps. No migration is needed if you reuse
`users_tokens`.) Add:

- `Accounts.generate_mobile_token(user)` → `{raw_token, token_struct}`
- `Accounts.get_user_by_mobile_token(raw)` → `%User{} | nil`
- `Accounts.delete_mobile_token(raw)` → delete matching context/token hash
- keep `delete_user_session_token/1` for web; do not delete all browser sessions
  on mobile logout.

### 6.3 Router and pipelines

```elixir
pipeline :mobile_api do
  plug :accepts, ["json"]
  plug LanguageAppWeb.Plugs.MobileCORS
  plug LanguageAppWeb.Plugs.FetchMobileUser   # optional: assigns current_user if valid Bearer, never halts
end

pipeline :mobile_api_auth do
  plug LanguageAppWeb.Plugs.MobileCORS
  plug LanguageAppWeb.Plugs.FetchMobileUser
  plug LanguageAppWeb.Plugs.RequireMobileUser # 401 JSON envelope if not signed in
end

scope "/api/v1", LanguageAppWeb.Mobile do
  pipe_through :mobile_api
  get "/catalog", CatalogController, :index
  get "/dictionary", CatalogController, :dictionary
  get "/media-manifest", CatalogController, :media_manifest
  get "/community/stories", CommunityController, :index
  get "/community/levels", CommunityController, :levels
  get "/practice/config", PracticeController, :config
  post "/auth/register", AuthController, :register
  post "/auth/login", AuthController, :login

  # Media needs raw file/range responses (no `accepts ["json"]` or JSON body
  # parsing); mount in a separate scope with only CORS (and optional bearer),
  # or exempt it from the json pipeline:
  get "/media/*key", MediaController, :show
  head "/media/*key", MediaController, :show
end

scope "/api/v1", LanguageAppWeb.Mobile do
  pipe_through :mobile_api_auth
  delete "/auth/session", AuthController, :logout
  get "/me", MeController, :show
  get "/sync", SyncController, :show
  post "/sync", SyncController, :update
  get "/community/liked", CommunityController, :liked
  post "/community/stories/:id/upvote", CommunityController, :upvote
  get "/custom/options", CustomStoryController, :options
  post "/custom/word-list/validate", CustomStoryController, :validate_word_list
  get "/custom/requests", CustomStoryController, :index
  post "/custom/requests", CustomStoryController, :create
  get "/custom/requests/:id", CustomStoryController, :show
  post "/listening/grade", ListeningController, :grade
  get "/listening/misses", ListeningController, :misses
  post "/practice/assess", PracticeController, :assess
  get "/practice/attempts/:id", PracticeController, :attempt
end
```

Important: do **not** pipe `/api/v1` through `:browser` (no session cookie,
no CSRF). Keep `/uploads/*` and the existing web `POST /practice/assess`
untouched. Ensure route ordering doesn't shadow existing `/health`/`/ping`.
CORS preflight `OPTIONS` must be handled for all `/api/v1` paths.

### 6.4 CORS plug

The mobile WebViews use these origins:
- Android Capacitor (current config `androidScheme: "http"`): `http://localhost`
- iOS Capacitor: `capacitor://localhost`
- Web dev/preview: `http://localhost:5173`, `http://localhost:4173`,
  `http://127.0.0.1:5173`, `http://127.0.0.1:4173`
- Physical-device test builds hit the API from the above local origins (their
  own Capacitor scheme/origin, not the Mac IP; the API host is the Mac IP).

Return headers on every response (including errors and media):
```
Access-Control-Allow-Origin: *        # acceptable: auth is Bearer, not cookies
Access-Control-Allow-Methods: GET, POST, PUT, DELETE, HEAD, OPTIONS
Access-Control-Allow-Headers: Authorization, Content-Type
Access-Control-Expose-Headers: Content-Range, ETag, Retry-After, Accept-Ranges
Access-Control-Max-Age: 86400
```
`OPTIONS` → `204` with these headers. (`*` is what the mock uses; if you prefer
echoing allowed origins, include all of the above.)

### 6.5 Media controller notes

- Local dev/test: files live under `priv/static/uploads/<key>` (same root used
  by `LanguageApp.Storage.Local`). Use `Plug.Conn.send_file/5` with `:offset`
  and `:length` for ranges; set `content-range`, `accept-ranges`,
  `content-length`, `content-type`, `cache-control`. Handle `HEAD` and `416`.
- Validate the key: reject `..`, leading `/`, null bytes, backslashes; normalize
  segments; return 404 envelope for missing files or invalid keys (traversal
  attempt can be 400/403/404 per contract `[400,403,404]`).
- Local dev doesn't require Bearer for `GET /media` as above. Production R2:
  stream from R2 with Range support or redirect (test with native players if
  redirecting; R2 presigned URLs support Range). Do not expose draft/failed
  custom media.
- `media-manifest`: scan `priv/static/uploads/seed` recursively (keys are
  `seed/<relative/path>` with forward slashes), compute `{key, bytes, sha256}`;
  cache in ETS/`:persistent_term`; version = digest/string. Do this lazily in a
  task or on first request so boot isn't blocked (14k files, ~225 MB); API
  contract test expects a fast response.

### 6.6 Account/registration notes

- Reuse `Accounts.register_user/1`, `Accounts.authenticate_user/2`,
  `Accounts.record_login/1`, `Accounts.accept_terms/2`, `Terms`.
- The mobile registration flow sends only `username`, `password`,
  `password_confirmation`; **do not call Turnstile verification** on
  `/api/v1/auth/register` unless a `turnstile_token` is provided. (Web
  registration remains Turnstile-protected; production mobile Turnstile would
  require an app release that sends a token. Document this as a product
  decision; the current app cannot pass Turnstile.) Keep rate limits active.
- New account credits: 150 (handled by `Accounts.register_user/1`).
- `GET /me` should not write settings rows; use `Settings.get_user_settings/1`
  and serialize defaults when no row exists.
- Terms acceptance for custom stories: `CustomStories.create_request/3`
  validates `terms_accepted` server-side; mobile has no explicit accept-terms
  endpoint, so the app's local terms gate + `user.termsAcceptedAt` from `/me`
  is used. If the user has not accepted terms server-side and create returns
  `fields.terms_accepted`, the app shows the reference message. Recommend
  auto-accepting current terms on mobile registration or adding
  `POST /api/v1/terms/accept` (app would need updating for the latter; current
  app does not call it) — simplest is to mark terms accepted on registration
  or accept the default flow for dev.

### 6.7 Story/community/custom serializers and queries

- Use `Library.get_story_with_content/1` / preloads for complete trees; avoid
  N+1 when serializing lists: preload `chapters -> sentences -> tokens ->
  dictionary_entry` ordered by `position` (`chapters` and `sentences` ordered).
  For community lists, `CustomStories.list_community_stories/2` preloads
  chapters ordered; add nested sentence/token preloads in the controller or a
  helper, or query story content per story with `get_story_with_content/1`.
- Serialize `cast` from `story.cast` (map) or nil; `publishedAt` from
  `story.published_at`; `source` from `story.source`; `status`.
- `coverUrl`: build absolute URL to `/api/v1/media/#{cover_key}` (or R2 signed
  URL) for community/custom stories; `coverKey` raw key. For `/catalog` you can
  use the same absolute media URL.
- Community entry: `author_username` from story.author or context entry;
  `word_list` from `CustomStories.get_request_by_story_id(story.id)`'s
  `word_list` (parse if stored raw) or context entry `word_list`;
  `upvotes_count`; `upvoted` from `upvoted?`; `created_at` from
  `story.published_at` (or request inserted_at).
- Custom request serializer: fields in §2.3/§3.5; map Ecto snake fields to
  camelCase; status strings as stored; `storyId`: store DB story id internally
  but emit **mobile story ID** (offset, §4.4) when present; `id` of request is
  DB id; `wordList` stored list; `error` stored error notes/message (truncate);
  timestamps ISO8601.

### 6.8 Sync persistence details

- `wordProgress`: incoming `dictionaryEntryId` is a mobile dictionary ID; use
  `ContentIds.mobile_dict_to_db_entry/1`; skip unknown; upsert
  `UserWordProgress` via `Vocabulary` changesets (do not use
  `mark_word/review_word` because they recompute SRS; write final fields
  directly). Map `tagIds` (exact set) or legacy `categoryId`: if tags/categories
  were provided in the same request, resolve after upserting; unknown IDs are
  dropped; omitted leaves tags unchanged; malformed values skip the row.
  Legacy `categoryId` preserves surviving tags when it echoes an existing tag,
  references an already-deleted tag, or replaces the primary as described in
  §3.8. `referenceSentenceId`: translate mobile sentence ID (seed or custom
  offset) or nil; if unknown skip/nil.
- Tags: local ids start at 1 for clients with no server tags; map by `name`
  per user: find existing `(user_id, name)` or create new; maintain a
  client-id → server-id map for the response and for word progress tag
  references in the same request. The app hydrates server tag IDs on the next
  GET sync. Return canonical tags with DB ids, `createdAt`, and `updatedAt`
  under both `tags` and the legacy `categories` key.
  (The mock simply reuses IDs; in Phoenix, name-based per-user mapping is
  ownership-safe. Document this to the app side if IDs change; the app
  refreshes/stores them.)
- Story progress: incoming `storyId` mobile → DB story; chapter/sentence IDs
  mobile → DB chapter/sentence (verify belong to story, else null); upsert
  `UserStoryProgress` via `Library.update_user_story_progress/3` or direct
  changeset; preserve `completedAt`, `percentComplete`, `lastReadAt`; skip
  invalid rows. LWW: only overwrite if incoming `updatedAt` newer than stored
  `updated_at` (or always; timestamps are supplied).
- Listening misses: translate mobile sentence ID → DB sentence; for ids that
  are not seed official sentences skip. Replacement/deletion requires a
  matching current `baseRevision`; each row requires `lastMissedAt`. Upsert
  counts/score/time via `ListeningMisses.record_result` or direct LWW handling,
  and return misses translated back to mobile IDs.
- Settings: validate/normalize with `Settings.change_user_settings/2` attrs
  (snake keys) and upsert one row; if invalid values, drop invalid fields and
  keep defaults.
- `votes` array in GET sync: the app doesn't use it; return `[]` or the user's
  upvote story IDs `{storyId: mobile}`; POST payload doesn't include votes.

### 6.9 Listening/practice details

- `Content.ListeningGrader.grade(sentence, answer)` expects a `%Sentence{}`
  with `zh_text`, `en_text`, etc.; fetch DB sentence after translating mobile
  ID; use `Library.get_sentence/1` or query. Pass `passing_score: 80` default;
  normalize/validate answer via grader (422 on blank/too long). Record with
  `ListeningMisses.record_result(user.id, db_sentence.id, score)` (it handles
  pass clear vs fail increment; pass threshold 80). Return `{score, passed}`.
- Practice: copy the validation helper logic from
  `LanguageAppWeb.PracticeController` (`validate_kind`, `validate_target_id`,
  `validate_audio`, allowed content types, `@max_audio_bytes`, extensions,
  `check_rate_limit`, error mapping). Use `Practice.assess_word(user, entry,
  audio_bytes, filename, content_type, [])` and
  `Practice.assess_sentence(...)`; wrap as `{attempt_id: attempt_id, result:
  result}`. `Practice.assess_*` returns the payload from `build_payload` (no
  `chart` or `characters` maybe? Actually `assess_*` returns `finalize_normalized`
  payload: `build_payload` + `attach_attempt_sentence_characters`; it lacks
  `chart`). For full parity with the reference `PracticeLive` and mobile chart,
  fetch the saved attempt and return `Practice.result_for_attempt(attempt)`
  (includes `chart`) as `result`. Find the attempt id from payload
  `attempt_id`; load via `Practice.get_attempt(user.id, attempt_id)` (or DB) and
  call `result_for_attempt(attempt)`. For words, attach mobile
  `dictionary_entry_id` to result if missing; for sentences translate
  `sentence_id` to the mobile ID. If `result_for_attempt` fails/returns no
  attempt, fall back to the payload with `attempt_id`.
- `GET /practice/attempts/:id`: `Practice.get_attempt(user.id, id)` → attempt;
  if nil 404; ensure ownership; return `{attempt_id: id, result:
  Practice.result_for_attempt(attempt)}` with translated IDs.
- Disabled assessment: return 503 `assessment_unavailable` (the app checks
  `code === 'assessment_unavailable' || status === 503`). For enabled provider
  errors, map as the web controller does (e.g. `:rate_limited`, `:busy` → 503
  with code, provider failures → 502/503 envelope with learner-friendly
  message). Do not leak provider details.

### 6.10 Custom story worker integration

Just call `CustomStories.create_request/3` (default enqueues via Oban
`GenerateStoryWorker`). The worker already updates request status and attaches
the story (`mark_processing`, `attach_story`, `mark_failed`,
`mark_published_for_story`). Ensure the mobile request serializer emits the
current status; the app polls `GET /custom/requests` every 2.5 s while
`queued`/`processing` and stops when all are terminal. Published custom stories
must show in community (`source: "custom", status: "published"`), with a linked
request carrying `word_list` — existing `list_community_stories/2` already
queries this. `storyId` in serialized request must match the mobile story ID
used in `/community/stories` (offset scheme, §4.4).

---

## 7. Environment / configuration

- No new required env vars for dev/test. Production keeps existing vars. If
  you need a public base URL for absolute cover URLs, derive from the request
  endpoint (`LanguageAppWeb.Endpoint.url()`) or add an optional
  `MOBILE_PUBLIC_BASE_URL` (fallback `Endpoint.url()`); document if added.
- CORS/CSP unaffected for web. Keep `:browser` pipeline and LiveView tests
  passing.
- Do not add new dependencies unless necessary; `Plug.Conn.send_file`, `Jason`
  are already available. A hand-written CORS plug avoids adding `cors_plug`.
- Database: ideally no migrations required if reusing `users_tokens`. Sync uses
  existing tables (`user_settings`, `user_word_progress`, `vocab_tags`,
  `vocab_word_tags`,
  `user_story_progress`, `user_listening_misses`). If your sync tag
  mapping needs a stable revision counter, you can compute revision from
  `updated_at` max or add a tiny table/column; optional.

---

## 8. Security / product decisions to flag

1. **Turnstile on mobile registration**: web registration requires Cloudflare
   Turnstile; mobile currently sends no token. Either bypass Turnstile on
   `/api/v1/auth/register` (rate limits remain) for now, or require a mobile
   Turnstile token and coordinate a mobile app update. Recommended: bypass for
   this iteration with IP+username rate limits.
2. **Private custom media vs public media route**: current mobile app cannot
   send Authorization headers for audio/img. Serve published media via
   `/api/v1/media/*key` publicly (or add signed URL support to the app later).
   Draft/failed custom media must remain inaccessible.
3. **Token storage**: mobile stores bearer token in WebView localStorage
   (Capacitor WebView sandbox, not a browser tab). Use opaque high-entropy
   tokens hashed in DB (reuse `users_tokens`), 30-day expiry, revoke on logout.
4. **CORS**: `Access-Control-Allow-Origin: *` is acceptable because auth is
   Bearer and no cookies/credentials are used; ensure no `Allow-Credentials`.
5. **Sync conflicts**: last-write-wins per record is accepted by the app;
   document/implement timestamps and don't delete progress absent from payloads
   (except listening misses snapshot).
6. **Production**: HTTPS for API/media; update mobile build with
   `VITE_API_BASE_URL=https://…` and Android `server.androidScheme: "https"`.
   Existing web `/practice/assess` route and `/uploads/*` remain untouched.
7. Never expose DeepSeek/TonePerfect/Azure keys or raw provider errors to the
   mobile client; use generic learner-facing messages.

---

## 9. Acceptance: contract tests & smoke checks

### 9.1 Run the mobile contract suite against Phoenix

The mobile contract test is at
`/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`. It
uses Node's fetch (no browser), logs in as `demo`/`password1234`, and exercises
every endpoint including media Range, sync, community upvote toggle, custom
options/validation/create-validation, listening grade pass/fail, practice
config/assess, 401 behaviour, register/login/logout.

```bash
# 1. Seed dev/test data (including demo account + community story; see §5)
cd /Users/nathan/Coding/language_app/language_app
# (e.g. mix dev.seed after extending DevSeed, or run your mobile seed task)

# 2. Start Phoenix on a free port (example 4010)
PORT=4010 mix phx.server

# 3. Run the mobile contract suite against it
cd /Users/nathan/coding/language_device/app
API_BASE_URL=http://localhost:4010 npm run test:contract
# → expect "11 passed" (or the updated count if tests are added)
```

Also test CORS manually:
```bash
curl -i -X OPTIONS http://localhost:4010/api/v1/auth/login \
  -H 'Origin: http://localhost' \
  -H 'Access-Control-Request-Method: POST' \
  -H 'Access-Control-Request-Headers: content-type,authorization'
# expect 204 with Access-Control-Allow-* headers
```

Contract assertions worth checking while implementing (from the test file):
- `GET /health` ok; `GET /ping` `{"status":"ok"}`
- login `demo` works; wrong password 401; register unique user + `/me` +
  logout invalidates that token; original token still works; validation error
  422 with `error` and `error.code`
- catalog non-empty, `stories[0].chapters` present, `version` present, ETag →
  304; dictionary >1000 entries, first `audioKey` matches `seed/audio/words/`
- media-manifest has keys with an `.mp3`; full fetch has `accept-ranges:
  bytes`; `Range: bytes=0-99` → 206, 100 bytes, `content-range`; out-of-range
  → 416; traversal → 400/403/404
- sync GET has non-empty `wordProgress` and `storyProgress` storyIds includes
  1; POST returns `{revision, applied, serverState}` with `revision` ≥ base
- community stories non-empty with nested `story` tree, `author_username`,
  `word_list`; upvote toggles count ±1 and returns `{upvoted, upvotes_count}`;
  liked array; levels array
- custom options voices non-empty; raw options has `max_story_tokens` and
  `credit_cost_per_token`; word-list validate recognizes words; requests list
  `{requests, credits}`; invalid create → 422 envelope
- listening grade wrong answer `<80`, `passed:false`; exact `zh_text` → ≥80,
  `passed:true`; misses `{missed_counts, focus_sentence_ids}`
- practice config `{enabled: boolean}`; multipart assess with catalog word token
  ID + tiny audio → `200` (if enabled) or `503` with
  `error.code == "assessment_unavailable"`; 401 when unauthenticated
- unauthenticated `/sync`, `/me`, `/community/liked` → 401 envelope

### 9.2 ExUnit tests to add

Add tests under `test/language_app_web/controllers/` (or `mobile/`) mirroring
the above plus:
- auth: register/login/me/logout, token hashing, expired/revoked token,
  rate-limit 429 + Retry-After, validation fields
- token isolation: mobile logout does not delete web session tokens and vice
  versa
- CORS preflight and headers on success/error/media
- media: full/Range/416/HEAD/traversal/missing; local storage fixture; manifest
  shape (use a small temp seed or the committed seed; keep tests fast)
- ID translation: `ContentIds` unit tests (dictionary `你`=271, `谢谢`=410;
  seed story 1 chapter 101 sentence 101001; custom offset round-trips)
- sync: upsert + ID translation + listening-miss replace + invalid rows skipped
- community: list/liked/levels/upvote toggle/auth gating; serialized story
  complete tree; custom story IDs don't collide
- custom: options, validate, create (credits/terms/fields/enqueue fake),
  list/show, polling statuses
- listening: grader fake provider, pass/fail persistence/clearing, mobile ID
  translation
- practice: disabled config/assess 503 code, validation errors (kind,
  target_id, content type, >8 MB), assess with fake adapter returns
  `{attempt_id, result}` with full result + chart, attempts get + ownership;
  target ID translation. Use `LanguageApp.Practice.Assessment.Fake` /
  existing test helpers.
- regression: existing web test suite (`mix test`), format
  (`mix format --check-formatted`), `mix compile --warnings-as-errors`,
  `mix precommit` if configured.

### 9.3 Manual/native smoke checks

Once running against the real API (with `VITE_API_BASE_URL` pointing at
Phoenix):
- Web mobile/Playwright or phone: login, Library shows Continue reading from
  `/sync` (if seeded), open story, mark a word, reload → saved; community list
  shows published custom story, open it in Reader, tap a word (definitions
  correct → ID translation works), upvote toggles; custom wizard validate +
  submit; listening game answer grades; practice shows disabled/enabled
  behavior; media plays.

---

## 10. Appendix — references & examples

### A. Complete Story example (mobile shape)
See the Example in §4.5 and the bundled mobile data:
`/Users/nathan/coding/language_device/app/public/content/catalog.json`
(current bundled snapshot has 123 stories; the backend manifest has 156 in
append-only order, story 1 = `authored-hsk1-01`) and
`/Users/nathan/coding/language_device/app/public/content/dictionary.json`
(11,008 entries). The mock builds its `/catalog` and `/dictionary` responses
from those exact files; the real API should produce the same shape via DB +
`ContentIds`.

### B. Mobile settings mapping (camelCase ↔ Ecto field)

| JSON key | Ecto field | Default | Allowed / range |
|---|---|---|---|
| `pinyinMode` | `pinyin_mode` | `"smart"` | `off` \| `smart` \| `full` |
| `showEnglish` | `show_english` | `false` | boolean |
| `toneColors` | `tone_colors` | `true` | boolean |
| `theme` | `theme` | `"light"` | `dark` \| `light` \| `warm` |
| `fontSize` | `font_size` | `"medium"` | `small` \| `medium` \| `large` \| `xlarge` |
| `playbackSpeed` | `playback_speed` | `1.0` | `0.25 < x <= 3.0` (app presets 0.5..2.0) |
| `autoScroll` | `auto_scroll` | `true` | boolean |
| `continuousReading` | `continuous_reading` | `true` | boolean |
| `flashcardMode` | `flashcard_mode` | `"read"` | `read` \| `listen` \| `both` |
| `shadowReading` | `shadow_reading` | `false` | boolean |
| `shadowPauseSeconds` | `shadow_pause_seconds` | `3.0` | `1..30` |
| `repeatSentence` | `repeat_sentence` | `false` | boolean |
| `repeatPauseSeconds` | `repeat_pause_seconds` | `3.0` | `1..30` |

### C. Example Sync GET response (demo seed shape)

```json
{
  "revision": 0,
  "settings": {"pinyinMode":"smart","showEnglish":false,"toneColors":true,"theme":"light","fontSize":"medium","playbackSpeed":1,"autoScroll":true,"continuousReading":true,"flashcardMode":"read","shadowReading":false,"shadowPauseSeconds":3,"repeatSentence":false,"repeatPauseSeconds":3},
  "wordProgress": [
    {"dictionaryEntryId":410,"status":"known","dueAt":null,"intervalDays":0,"easeFactor":2.5,"reps":0,"lapses":0,"knownStreak":0,"lastReviewedAt":null,"categoryId":null,"referenceSentenceId":null},
    {"dictionaryEntryId":381,"status":"learning","dueAt":"2026-12-23T23:00:00Z","intervalDays":0,"easeFactor":2.5,"reps":0,"lapses":0,"knownStreak":0,"lastReviewedAt":null,"categoryId":null,"referenceSentenceId":null},
    {"dictionaryEntryId":181,"status":"needs_practice","dueAt":"2026-12-23T23:00:00Z","intervalDays":0,"easeFactor":2.5,"reps":0,"lapses":0,"knownStreak":0,"lastReviewedAt":null,"categoryId":null,"referenceSentenceId":null},
    {"dictionaryEntryId":421,"status":"known","dueAt":null,"intervalDays":0,"easeFactor":2.5,"reps":0,"lapses":0,"knownStreak":0,"lastReviewedAt":null,"categoryId":null,"referenceSentenceId":null},
    {"dictionaryEntryId":284,"status":"learning","dueAt":"2027-01-01T00:00:00Z","intervalDays":1.0,"easeFactor":2.5,"reps":1,"lapses":0,"knownStreak":1,"lastReviewedAt":"2026-12-23T23:00:00Z","categoryId":null,"referenceSentenceId":null},
    {"dictionaryEntryId":209,"status":"saved","dueAt":null,"intervalDays":0,"easeFactor":2.5,"reps":0,"lapses":0,"knownStreak":0,"lastReviewedAt":null,"categoryId":null,"referenceSentenceId":null}
  ],
  "categories": [],
  "storyProgress": [
    {"storyId":1,"chapterId":101,"sentenceId":101001,"percentComplete":35,"completedAt":null,"lastReadAt":"2026-12-23T21:00:00Z"},
    {"storyId":2,"chapterId":201,"sentenceId":201011,"percentComplete":100,"completedAt":"2026-12-23T00:00:00Z","lastReadAt":"2026-12-23T00:00:00Z"}
  ],
  "listeningMisses": [],
  "votes": []
}
```
(IDs above are mobile IDs verified from `priv/data/hsk_words.json` using §4.1:
谢谢=410, 我们=381, 今天=181, 学校=421, 朋友=284, 老师=209, 你=271, 好=138. Always
compute via the translation module rather than hard-coding a list.)

### D. Reference context functions (existing in this repo)

- Accounts/tokens: `lib/language_app/accounts.ex`,
  `lib/language_app/accounts/user_token.ex`
- Accounts: `Accounts.register_user/1`, `authenticate_user/2`,
  `record_login/1`, `accept_terms/2`, `generate_user_session_token/1`,
  `get_user_by_session_token/1`
- Settings: `lib/language_app/settings.ex`, `settings/user_settings.ex`
- Library: `lib/language_app/library.ex`,
  `library/listening_misses.ex`, `library/listening_rounds.ex`
- Vocabulary: `lib/language_app/vocabulary.ex`,
  `vocabulary/srs.ex`, `vocabulary/dictionary_entry.ex`
- Custom stories: `lib/language_app/custom_stories.ex`,
  `custom_stories/request.ex`, `custom_stories/vote.ex`, `custom_stories/word_pool.ex`
- Listening grader: `lib/language_app/content/listening_grader.ex`
- Practice: `lib/language_app/practice.ex`,
  `lib/language_app_web/controllers/practice_controller.ex`
- Media/storage: `lib/language_app/storage.ex`, `storage/local.ex`,
  `storage/r2.ex`, `content/seed_assets.ex`, `content/word_audio.ex`,
  `lib/language_app_web/controllers/upload_controller.ex` (Range/signature
  reference)
- Rate limits: `lib/language_app/rate_limiter.ex`
- Seed data: `priv/repo/seed_data/stories.json`, `priv/data/hsk_words.json`,
  `priv/static/uploads/seed/` (covers/audio, 14k files),
  `lib/language_app/content/seed_manifest.ex`, `lib/language_app/dev_seed.ex`
- Reference LiveView/services for behaviour parity:
  `live/reader_live.ex`, `live/library_live.ex`, `live/vocab_live.ex`,
  `live/flashcards_live.ex`, `live/tone_guess_live.ex`,
  `live/listening_game_live.ex`, `live/practice_live.ex`, `live/car_mode_live.ex`,
  `live/community_live.ex`, `live/custom_story_live.ex`, `live/settings_live.ex`,
  `live/account_live.ex`.

### E. Mobile client files to consult

- `app/src/lib/api.ts` — exact routes, headers, request/response handling.
- `app/src/lib/store.tsx` — sync payload, hydration merge, settings adoption,
  offline behavior, auth persistence.
- `app/src/pages/*.tsx` and `app/src/components/**` — exact fields rendered.
- `app/src/lib/api.contract.test.ts` — executable acceptance suite.
- `app/src/test/fixtures.ts` — small catalog/dictionary fixture used by mobile
  unit tests (do not use as Phoenix seed).
- `/Users/nathan/coding/language_device/api-mock/src/app.mjs` — executable
  reference implementation of every wire response/status (remember mock seed
  data is dev-only).
- `/Users/nathan/coding/language_device/docs/MOBILE_API_PLAN.md` — earlier
  high-level contract (consistent with this document except where this document
  is more specific, e.g. media public access, IDs, Turnstile).

---

**Definition of done:** mobile contract suite passes against Phoenix; ExUnit
mobile controller + ContentIds + sync/community/custom/listening/practice tests
pass; existing web `mix test` + compile/format checks pass; manual smoke on a
mobile build (login, sync, media, community story reading with correct word
definitions, upvote, custom request, listening grade, practice disabled or
configured) works.
