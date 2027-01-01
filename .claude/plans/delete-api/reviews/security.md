# Security Review: delete-api (uncommitted changes)

## Verdict: PASS (no Critical/High vulnerabilities)

Reviewed uncommitted diff against `docs/STORE_PUBLISH_BACKEND.md` and `AGENTS.md`:
account deletion (`DELETE /api/v1/me`), reporting/blocking endpoints, blocked-author
feed filtering, migrations/schemas, legal pages, router, LiveView feed call sites,
and tests. Targeted tests pass: `34 tests, 0 failures`
(`me_controller_test.exs`, `community_controller_test.exs`,
`legal_controller_test.exs`).

Checked and clean:

- **Authentication**: all new mutating routes are under `:mobile_api_auth`
  (`router.ex:303-313`), Bearer token required; `401` envelope verified with tests.
- **Authorization / IDOR**: reporter/blocker IDs come from `conn.assigns.current_user`
  (never request params); deletion acts only on `current_user`; report target is
  resolved with `status: "published", source: "custom", language_code: current`
  (`community_controller.ex:173-179`), and all miss cases return the same generic
  `404 story_not_found` (no existence/enumeration leak).
- **Confirm validation**: `{"confirm": "DELETE"}` is compared exact-match and only
  from the parsed body (never query string) before deletion; wrong/missing returns
  `422` with `fields.confirm` and leaves the user intact (`me_controller.ex:27-56`).
- **Transactional deletion**: single `Repo.transaction` deletes authored stories
  (cascading chapters/sentences/tokens/votes/progress/reports), then the user
  (cascading tokens, settings, progress, tags, listening, sync, requests, practice,
  votes, reports, blocks) — `accounts.ex:185-204`. SQLite runs with
  `foreign_keys: :on` (`config/config.exs:39`); all FKs referencing users/stories
  are `delete_all`/`nilify_all` as expected. Transaction failure rolls back and is
  mapped to a generic 500 envelope with no internal details (`me_controller.ex:35-42`).
  Old mobile and session tokens fail after deletion (tested).
- **Input validation**: report attrs are allow-listed via `Map.take` +
  changeset cast `[:reason, :details]`; reason enum enforced; details trimmed,
  blank -> nil, max 1000 chars; `reporter_id`/`story_id`/`status` are not cast
  (`user_story_report.ex:42-56`, `community_controller.ex:94`).
- **Injection / XSS / atoms**: no string interpolation in Ecto queries (`^` used
  throughout, including blocklist `where: u.username in ^names`), no `raw/1`,
  no `String.to_atom/1`, no `binary_to_term/1` on input; HEEx auto-escapes all
  legal content.
- **Blocked-author filtering consistency**: `exclude_blocked_authors/2` applied to
  `list_community_stories`, `list_liked_community_stories`, `list_community_hsk_levels`,
  and `community_level_counts` (`custom_stories.ex:494,520,559,578`); mobile
  `stories`/`liked`/`levels`, `CommunityLive` mount/filter/pubsub refresh,
  `LibraryLive` cards + level list, and `CarModeLive` all pass `viewer_id`.
  Guests (`viewer_id: nil`) unaffected; blocking case-insensitive via normalized
  (lowercased) usernames matching `User` storage.
- **Public legal pages**: `/support` and `/data-deletion` are in the plain
  `:browser` root scope (`router.ex:103-104`), no onboarding/auth redirect;
  tests confirm `200` for cookieless guests. Sitemap/robots allow both.

## Findings

1. **Medium — No rate limiting / quota on UGC report and block endpoints (abuse/DoS)**
   - Location: `lib/language_app_web/router.ex:310-313`,
     `lib/language_app_web/controllers/mobile/community_controller.ex:90-166`,
     `lib/language_app/moderation.ex:94-156`,
     `lib/language_app/custom_stories.ex:584-603`
   - Evidence: authenticated users can POST unlimited reports (duplicates are stored
     by design) and unlimited distinct block usernames. `exclude_blocked_authors`
     loads the entire blocklist per request (`Moderation.blocked_usernames/1`) and
     builds an `IN` subquery on every community feed, liked feed, HSK levels, and
     library mount. Unlike auth endpoints, no `MobileJSON.rate_limited/3` guard is
     applied.
   - Impact: report-table flooding (up to 1000-char details per row) and an
     arbitrarily large blocklist that slows every subsequent feed query for the
     attacker and grows DB storage. Low-privilege authenticated DoS/abuse.
   - Fix: add per-user rate limiting on both endpoints; cap the number of blocked
     authors (e.g., reject/evict beyond N) or throttle unique blocks; optionally
     dedupe/upsert reports per (reporter, story) while keeping an audit count.

2. **Low — Destructive account deletion relies on a replayable Bearer token alone**
   - Location: `lib/language_app_web/controllers/mobile/me_controller.ex:27-57`,
     `lib/language_app/accounts.ex:185-204`
   - Evidence: any party holding a valid token (leaked/logged device token) can
     permanently delete the account by sending body `{"confirm":"DELETE"}`. No
     password/re-auth/step-up check, no rate limit, and no audit log are recorded.
     This matches the documented contract, so not a spec failure.
   - Fix: consider requiring the current password (or a recent-auth marker) on
     `DELETE /api/v1/me`, and log an account-deletion audit event (user id,
     timestamp, request id) without PII.

3. **Low — Block username validation looser than account username format**
   - Location: `lib/language_app/moderation.ex:69-84`,
     `lib/language_app/moderation/user_blocked_author.ex:30-63`,
     `lib/language_app_web/controllers/mobile/community_controller.ex:124-138`,
     compare `lib/language_app/accounts/user.ex:142-148`
   - Evidence: real usernames are restricted to `^[a-z0-9_]+$` length 3–30, but
     block/unblock accept any valid UTF-8 string of 1–30 chars after trim
     (whitespace inside, punctuation, control characters/NUL). Such rows can never
     match an account, they are echoed back in the JSON response, and a NUL byte
     may trigger a DB error -> 500. Also, the check-then-insert in `block_author`
     can race with the unique index and return `422` instead of idempotent `200`
     for concurrent duplicate POSTs.
   - Fix: validate the same username format as `User` (or at least reject control
     characters), and treat `unique_constraint` on insert as success by re-fetching
     the existing row.

4. **Low — Privacy page misstates clearing of device-local data on account deletion**
   - Location: `lib/language_app_web/controllers/legal_html/privacy.html.heex:64`
   - Evidence: added bullet says local-only analytics/streaks/reminders "can be
     cleared by deleting your account or clearing app data." Server-side account
     deletion does not clear on-device local-only data; only clearing app data /
     uninstalling does. Other statements (backups purged within 30 days, support
     mailbox monitoring, moderation retention) are owner-side commitments that
     must be verified before store submission.
   - Fix: reword to "cleared by clearing app data or uninstalling" (or have the
     mobile client clear local data on account deletion); verify backing storage
     retention matches the 30-day claim.

5. **Info — Deleting an authored story erases reports filed by other users**
   - Location: `lib/language_app/accounts.ex:186-190`,
     `priv/repo/migrations/20270101013625_create_user_story_reports.exs:7`
   - Evidence: `user_story_reports.story_id` is `on_delete: :delete_all`, and
     account deletion removes authored stories, so reports submitted by *other*
     users about those stories are removed too. This matches the spec's FK design,
     but a reported author can erase moderation evidence by deleting their account.
   - Fix (if retention required): snapshot report rows (story id, reason, details)
     into a non-cascading moderation audit table before deletion, or retain
     anonymized reports without the FK.

6. **Info — Blocking hides stories from feeds only; direct URL/upvote still work**
   - Location: `lib/language_app_web/live/reader_live.ex` (public `/stories/:id`),
     `lib/language_app_web/controllers/mobile/community_controller.ex:181-200`
   - Evidence: `upvote` resolves any custom story ID without checking the viewer's
     blocklist, and `/stories/:id` renders a blocked author's story for a signed-in
     viewer. The spec only required feed filtering ("never return blocked stories
     in entries"), so this is within contract, but worth noting for consistency.

## Recommendations (priority order)

1. Rate-limit and quota report/block endpoints; cap per-user blocklist size.
2. Tighten block username validation to match `User` username rules and handle
   concurrent duplicate inserts idempotently.
3. Add step-up auth/audit logging for account deletion.
4. Fix the local-data wording on `/privacy`; confirm backup retention and mailbox
   monitoring before submission.

## Tools to Recommend
The user should run these manually:
- `mix sobelow --exit medium`
- `mix deps.audit`
- `mix hex.audit`
