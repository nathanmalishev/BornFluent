# Production Backend Work for App Store / Google Play Submission

Companion document to the mobile app's `docs/APP_STORE_LISTING.md` and
`docs/BACKEND_LISTING_ENDPOINTS.md` (in `/Users/nathan/coding/language_device`).

The mobile app already ships UI and API calls for account deletion, community
reporting/blocking, and public support/deletion pages. This Phoenix app must
implement the matching production endpoints and public pages before submission.
Everything below is required for Apple Guideline 5.1.1(v) (in-app account
deletion), Apple Guideline 1.2 / Google Play UGC policies, and the public
support/privacy URLs referenced by both store listings.

## Current production audit

Checked against `https://bornfluent.fly.dev`:

| URL / endpoint | Current | Required |
|---|---|---|
| `DELETE /api/v1/me` | 404 | 204 deletion / 422 confirm validation / 401 unauth |
| `POST /api/v1/community/stories/:id/report` | 404 | 201 `{reported: true}` + moderation record |
| `POST /api/v1/community/users/:username/block` | 404 | 200 `{blocked: true, username}` |
| `DELETE /api/v1/community/users/:username/block` | 404 | 200 `{blocked: false, username}` |
| `GET /support` | 404 | Public support page (no login/onboarding) |
| `GET /data-deletion` | 404 | Public data-deletion instructions page |
| `GET /privacy` | 200 | Update with deletion/moderation/contact/providers text |
| `GET /terms` | 200 | Update with UGC/moderation/deletion text |

Do not change the existing web LiveView behavior or the mobile media/fallback
routes. Use the existing `:mobile_api_auth` pipeline and JSON error envelope.

---

## 1. Account deletion: `DELETE /api/v1/me`

### Route
Add under the existing authenticated mobile scope in
`lib/language_app_web/router.ex` (alongside `get "/me", MeController, :show`):

```elixir
delete "/me", MeController, :delete
```

### Contract
- Auth: Bearer token required (`:mobile_api_auth`); missing/invalid token →
  existing `401 {"error":{"code":"unauthorized", ...}}` envelope.
- Request body: `{"confirm": "DELETE"}`.
- Missing or wrong `confirm` → `422`:
  ```json
  {"error":{"code":"validation_error","message":"...","fields":{"confirm":["type DELETE to confirm account deletion"]}}}
  ```
- Success → `204 No Content` with empty body.
- After deletion, all existing mobile and session tokens for that user are
  invalid; subsequent `/api/v1/me` or login must fail (`401` / invalid
  credentials).

### Data deletion behavior
Implement in a context function (e.g. `LanguageApp.Accounts.delete_account/1`),
inside a single `Repo.transaction/1`, then delete the user. Verify every
`references(:users, ...)` FK; most are already `on_delete: :delete_all`, but
`stories.author_id` is `on_delete: :nilify_all` and must be handled explicitly.

Recommended order inside the transaction:

1. Delete stories authored by the user:
   `Repo.delete_all(from s in Story, where: s.author_id == ^user.id)`.
   This cascades chapters, sentences, tokens, story votes, and any
   `user_story_progress` rows for those stories.
2. Delete the user:
   `Repo.delete!(user)`.
   This cascades:
   - `users_tokens`
   - `user_settings`
   - `user_word_progress`
   - `user_story_progress` (remaining rows)
   - `vocab_categories` and `vocab_category_tombstones`
   - `user_listening_misses`, `user_listening_history`,
     `user_listening_miss_tombstones`, `user_listening_clear_watermarks`
   - `user_sync_revisions`
   - `custom_story_requests`
   - `practice_attempts` (and `practice_syllable_results` via cascade)
   - `story_votes`
   - new moderation rows below (design FKs with `on_delete: :delete_all`)
3. Do not delete shared dictionary entries, seed stories, media files, or
   practice reference contours.

If the transaction fails, roll back and return the standard JSON 500 envelope
without leaking internals. Do not return a 204 before the transaction commits.

### Tests
Extend `test/language_app_web/controllers/mobile/me_controller_test.exs` (or a
new `delete_account_test.exs`):

- Unauthenticated `DELETE /api/v1/me` → 401.
- Wrong/missing `confirm` → 422 with `fields.confirm`, user still exists.
- Valid deletion → 204; user row, tokens, settings, progress, categories,
  listening rows, practice attempts, votes, custom requests, and authored
  stories/children are gone.
- Authored community story is gone and no longer appears in
  `/api/v1/community/stories`.
- Old token → 401 on `GET /api/v1/me`; login with old credentials fails.
- Deletion is transactional/does not delete another user's data.

---

## 2. UGC moderation

### 2.1 Report a community story

Route under `:mobile_api_auth`:

```elixir
post "/community/stories/:id/report", CommunityController, :report
```

Contract:

- Auth required.
- `:id` is the mobile community story id (same namespace as
  `/community/stories/:id/upvote`). Decode with
  `LanguageApp.MobileAPI.ContentIds.decode_custom_story_id/1`.
- Resolve the story and require: exists, `status == "published"`,
  `source == "custom"`, and `language_code == ContentIds.current_language()`.
  Otherwise return `404` with code `story_not_found`
  (`MobileJSON.not_found(conn, "Community story not found.")`).
- Body:
  ```json
  {"reason": "offensive", "details": "optional text or null"}
  ```
- Allowed reasons: `spam`, `offensive`, `inaccurate`, `harmful`, `other`.
- Validate:
  - `reason` required and in the allowed list → else `fields.reason: ["is invalid"]`.
  - `details` optional; trim whitespace; if present, max 1000 characters →
    else `fields.details: ["should be at most 1000 character(s)"]`.
  - Any validation error → existing `422 validation_error` envelope.
- Persist a moderation report with reporter id, story id, reason, details,
  submitted timestamp, and status (e.g. `"open"`/`"pending"`). Multiple reports
  by the same user/story may be stored (or deduplicated/updated) as long as
  moderation can see them.
- Success → `201 {"reported": true}`.

### 2.2 Block / unblock an author

Routes under `:mobile_api_auth`:

```elixir
post "/community/users/:username/block", CommunityController, :block
delete "/community/users/:username/block", CommunityController, :block
```

(`block/2` can branch on `conn.method`, or use separate `block`/`unblock`
actions.)

Contract:

- Auth required.
- `:username` is URL-decoded by Phoenix; trim it. Validate non-empty and
  `String.length(username) <= 30`; otherwise `422` with
  `fields.username: ["is invalid"]`.
- Store per-viewer blocked usernames normalized consistently with
  `LanguageApp.Accounts.User` (usernames are stored lowercased; compare
  case-insensitively). Do not allow blocking a non-existent user requirement
  is not needed — blocking a username that later signs up should still hide
  their stories.
- `POST` → insert if not already blocked (idempotent) and return
  `200 {"blocked": true, "username": "<username>"}`.
- `DELETE` → remove if present (idempotent) and return
  `200 {"blocked": false, "username": "<username>"}`.

### 2.3 Filter blocked authors from community feeds

Modify `LanguageApp.CustomStories.list_community_stories/2` and
`list_liked_community_stories/3` so when `opts[:viewer_id]` is present, stories
whose `author_username` is blocked by that viewer are excluded. Anonymous
requests (`viewer_id: nil`) remain unaffected. Both the `stories` and `liked`
arrays returned by `GET /api/v1/community/stories` and
`GET /api/v1/community/liked` must filter; community level counts should count
only visible stories if feasible or remain consistent with a viewer's visible
community list (at minimum, never return blocked stories in entries).

Also ensure a blocked author's stories are hidden immediately after blocking
(refetch) and reappear after unblocking.

### 2.4 Migrations / schemas

Add migrations and contexts (names are suggestions; keep the existing
`timestamps(type: :utc_datetime)` convention):

`user_story_reports`:

```elixir
create table(:user_story_reports) do
  add :reporter_id, references(:users, on_delete: :delete_all), null: false
  add :story_id, references(:stories, on_delete: :delete_all), null: false
  add :reason, :string, null: false
  add :details, :text
  add :status, :string, null: false, default: "open"
  add :reviewed_at, :utc_datetime
  timestamps(type: :utc_datetime)
end
create index(:user_story_reports, [:story_id, :inserted_at])
create index(:user_story_reports, [:reporter_id])
create index(:user_story_reports, [:status])
```

`user_blocked_authors`:

```elixir
create table(:user_blocked_authors) do
  add :blocker_id, references(:users, on_delete: :delete_all), null: false
  add :blocked_username, :string, null: false
  timestamps(type: :utc_datetime)
end
create unique_index(:user_blocked_authors, [:blocker_id, :blocked_username])
create index(:user_blocked_authors, [:blocker_id])
```

Add Ecto schemas/changesets and context functions (e.g. under
`LanguageApp.CustomStories` or a new `LanguageApp.Moderation` context) with
validation for reasons/details and idempotent block/unblock upserts.

### 2.5 Tests
Extend `test/language_app_web/controllers/mobile/community_controller_test.exs`:

- Report requires auth; invalid id/non-community/wrong-language story → 404
  `story_not_found`; invalid reason/details → 422 with exact field keys; valid
  report → 201 `{reported: true}` and row stored.
- Block/unblock require auth; invalid username (empty/over 30/encoded) → 422;
  POST returns blocked true and is idempotent; DELETE returns blocked false and
  is idempotent.
- Blocked author's story disappears from `/community/stories` and
  `/community/liked` for that viewer, but remains visible to guests/other
  users; unblocking restores it.
- Account deletion removes the user's reports and block rows (and authored
  stories).
- OPTIONS preflight continues to return 204 + CORS headers for the new routes.

---

## 3. Public legal/support pages

Routes in the public root scope (`pipe_through :browser`, alongside
`/privacy` and `/terms`), and publicly accessible without login or the
language-onboarding gate:

```elixir
get "/support", LegalController, :support
get "/data-deletion", LegalController, :data_deletion
```

Add actions in `lib/language_app_web/controllers/legal_controller.ex` and
templates in `lib/language_app_web/controllers/legal_html/` (`support.html.heex`,
`data_deletion.html.heex`) matching the existing `Layouts.app` legal styling.

### `/support`
- Support contact: `support@bornfluent.app` (mailto link; use this address
  everywhere: this page, privacy/terms, mobile app `app/src/lib/support.ts`, and
  store listings; monitor the mailbox).
- How to report community content and block authors (in-app Report/Block
  controls; email fallback).
- How to request account/data deletion (in-app Account → Delete account; email
  fallback).
- Links to `/privacy`, `/terms`, `/data-deletion`, `/attribution`.

### `/data-deletion`
- In-app steps: Account → Delete account → type `DELETE` to confirm; what is
  deleted (account, tokens, settings, progress, categories, listening data,
  practice attempts, votes, custom requests, authored stories) and that
  deletion invalidates login.
- Email deletion requests to `support@bornfluent.app` for users who cannot sign
  in, and identity verification expectations.
- Retention statement: backups are purged within 30 days; moderation records
  may be kept only where required for abuse handling/legal compliance.

### Update existing legal pages
- `privacy.html.heex`: add contact email, account deletion instructions,
  backup retention, moderation/report/block data, and third-party providers
  (TonePerfect pronunciation scoring, DeepSeek generation/verification, Azure
  Speech TTS, Fly.io/R2 hosting). Continue to state local-only analytics/
  streaks/reminders are not uploaded, and that practice recordings are not
  stored by the operator.
- `terms.html.heex`: add UGC/AI content prohibitions, moderation/removal/
  reporting/blocking, account termination, and account deletion reference.

### SEO / routing
- Add `/support` and `/data-deletion` to `SitemapController.sitemap/2` urls
  (low priority, yearly). Ensure `robots.txt` allows them.
- Confirm the legal pages render for cookieless/guest requests and do not
  redirect to `/welcome`.

### Tests
Add `test/language_app_web/controllers/legal_controller_test.exs` coverage (or
extend existing legal tests) for `/support` and `/data-deletion`: 200 without
auth, no redirect to `/welcome`, includes `support@bornfluent.app`, deletion
steps, and links; sitemap includes the new URLs.

---

## 4. Owner-side items (not code)

- Monitor the `support@bornfluent.app` mailbox (already chosen as the support
  contact everywhere) before submission.
- Decide/document a moderation review process for reports (who reviews, SLA,
  removal criteria) for Apple/Google review notes.
- Deploy the updated Phoenix app to `https://bornfluent.fly.dev` and any
  production migrations (`mix release`/Fly release command).
- Verify production backups/retention actually meet the ≤30-day statement.

---

## 5. Verification checklist

### Automated
```bash
cd /Users/nathan/coding/language_app/language_app
mix format --check-formatted
mix test test/language_app_web/controllers/mobile/me_controller_test.exs \
  test/language_app_web/controllers/mobile/community_controller_test.exs \
  test/language_app_web/controllers/legal_controller_test.exs
mix precommit
```

Also run the mobile app's contract test if the mobile app is pointed at this
backend:
```bash
cd /Users/nathan/coding/language_device/app
RUN_API_CONTRACT=1 npx vitest run src/lib/api.contract.test.ts
```

### Production smoke checks after deploy
```bash
# Public pages: expect 200 HTML, no login redirect
curl -sI https://bornfluent.fly.dev/support | head -1
curl -sI https://bornfluent.fly.dev/data-deletion | head -1

# Unauthenticated API calls: expect 401 JSON envelope (not 404)
curl -s -o /tmp/out -w "%{http_code}\n" -X DELETE https://bornfluent.fly.dev/api/v1/me
curl -s -o /tmp/out -w "%{http_code}\n" -X POST https://bornfluent.fly.dev/api/v1/community/users/test/block
curl -s -o /tmp/out -w "%{http_code}\n" -X POST https://bornfluent.fly.dev/api/v1/community/stories/1/report
```

With a disposable test account on production (do not use a real user):
1. Sign in on mobile; report a community story and confirm `201` + moderation
   row; block/unblock an author and confirm disappearance/reappearance.
2. Create a custom story (or use an existing account with one), then delete the
   account from Account → Delete account and verify 204, login failure, and
   removal of authored story/progress rows.
3. Confirm `/support` and `/data-deletion` load in a logged-out browser and
   that the support mailbox receives mail.

---

## 6. Acceptance criteria

- [ ] All new mobile endpoints return the documented status codes and JSON
      error envelopes with Bearer auth and CORS preflight support.
- [ ] Account deletion removes all user-owned data including authored custom
      stories and invalidates all tokens, inside a transaction.
- [ ] Reporting and blocking work from the mobile app; blocked authors are
      filtered from community/liked feeds for the viewer only.
- [ ] `/support`, `/data-deletion`, `/privacy`, `/terms` are public and contain
      support email, deletion, retention, moderation, and provider disclosures.
- [ ] ExUnit tests and `mix precommit` pass; production smoke checks show no
      404s for the required URLs/endpoints.
