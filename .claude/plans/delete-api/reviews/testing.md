# Test Review: DELETE API / UGC moderation / public legal pages

**Scope:** uncommitted `delete_api` worktree changes, with focus on
`test/language_app_web/controllers/mobile/me_controller_test.exs`,
`test/language_app_web/controllers/mobile/community_controller_test.exs`,
`test/language_app_web/controllers/legal_controller_test.exs`
against `docs/STORE_PUBLISH_BACKEND.md` (§1, §2.5, §3) and `AGENTS.md`.

## Verdict

**REQUIRES CHANGES** — 1 Critical, 7 Warnings, 9 Suggestions.

The three controller test files are strong: every explicit test bullet in
spec §1 and §3 is represented, §2.5 is almost fully covered (report 401/404/422/201,
block/unblock 401/422/idempotency/case-insensitivity/guest+other viewer, account
deletion removing reports and block rows), assertions check exact JSON envelopes
and persisted DB state, and the tests avoid `Process.sleep`, Mox, and private
function testing. The blocking finding is that a shipped behavior change in
`CommunityLive` / `LibraryLive` + `CustomStories.list_community_hsk_levels/1`
(`viewer_id` filtering) has **zero** test coverage anywhere in the suite.

**Verification run:** `mix test` on the three reviewed files (MIX_ENV=test,
seed 968959) → **34 tests, 0 failures** in 2.2s.

## Iron Law Violations

None for mock/sandbox/sleep/verify-on-exit: no Mox, sandbox is enabled via
`ConnCase`, no `Process.sleep`, no `verify_on_exit!` needed.

- **ASYNC BY DEFAULT / SINGLE_PROCESS tests** — `async: false` on all three files is
  **justified**, not a violation: `test/support/conn_case.ex:8-11` and
  `test/support/data_case.ex:8-11` document that the SQLite3 adapter cannot run
  sandboxed tests asynchronously, and `ConnCase` resets shared ETS/`persistent_term`
  state (`RateLimiter`, `ContentIds`, `CatalogCache`, `MediaManifest`) and
  `MOBILE_PUBLIC_BASE_URL` in `setup`. `LegalControllerTest` also uses `async: false`,
  consistent with `SeoTest`.
- **Every behavior change must ship with tests (AGENTS.md)** — violated by the
  untested LiveView / `list_community_hsk_levels/1` change. See Finding 1.

## Issues Found

### Critical

1. **Untested behavior change: viewer-filtered community HSK levels in web LiveViews**
   - Files/lines:
     - `lib/language_app_web/live/community_live.ex:24-31` and `:86-90` now pass
       `viewer_id: viewer_id` into `CustomStories.list_community_hsk_levels/1`.
     - `lib/language_app_web/live/library_live.ex:92-96` now passes `viewer_id` to the
       same function.
     - `lib/language_app/custom_stories.ex:551-564` adds `exclude_blocked_authors/2`
       using the new `viewer_id` option.
   - Evidence: `grep "block" test/language_app_web/live/community_live_test.exs`
     returns no matches; `test/language_app_web/live/library_live_test.exs` has no
     blocked-author coverage; the only `list_community_hsk_levels` test is
     `test/language_app/custom_stories_test.exs:552` which calls it with no options.
     `test/language_app/custom_stories_test.exs` is unmodified by this change, so none
     of the new `exclude_blocked_authors/2` branches (`viewer_id` integer with/without
     blocks, non-integer/nil fallback at `custom_stories.ex:584-605`) are covered
     directly for `list_community_hsk_levels/1` or the two LiveViews.
   - Impact: blocked authors' stories disappear from the LiveView cards
     (`list_community_stories/2` already covered via controller), but the level filter
     chips/counts could still show levels sourced only from blocked authors unnoticed.
     This is a new code path in a public context function with zero test coverage.
   - Fix: add (a) context tests in `custom_stories_test.exs` for
     `list_community_hsk_levels(viewer_id: blocked_viewer.id)` vs
     `viewer_id: nil`/other user, and (b) LiveView tests in `community_live_test.exs`
     and `library_live_test.exs` that block an author, reload `/community` (and the
     library page), and assert the level chip/count is gone and returns after unblock.

### Warnings

2. **Spec §2.5 explicit item missing: no OPTIONS preflight test for the new routes**
   - File: `test/language_app_web/controllers/mobile/community_controller_test.exs`
     (new `describe` blocks at lines 384-668).
   - Evidence: no `options(`/`OPTIONS` calls in the new tests. The existing
     `test/language_app_web/controllers/mobile/plumbing_test.exs:33-54` only checks
     `/api/v1/auth/login`, `/api/v1/anything/deep/path`, and `/api/v1`. Spec §2.5 asks
     that "OPTIONS preflight continues to return 204 + CORS headers for the new
     routes". `MobileCORS.call/2` halts all `OPTIONS` before routing, so this currently
     works, but the spec-requested regression test is absent.
   - Fix: in the report/block describes, add `options(build_conn(),
     "/api/v1/community/users/alice/block")`, `.../stories/1000001/report`, and
     `.../api/v1/me`, asserting `status == 204`, empty body, and
     `access-control-allow-origin == ["*"]`.

3. **Spec §1: account deletion's error branch / rollback path and tombstones untested**
   - Files/lines: `test/language_app_web/controllers/mobile/me_controller_test.exs:152-426`;
     `lib/language_app_web/controllers/mobile/me_controller.ex:31-39`;
     `lib/language_app/accounts.ex:185-204`.
   - Evidence:
     - No test exercises the `{:error, _reason}` branch returning the 500
       `internal_server_error` envelope, nor proves rollback on failure ("If the
       transaction fails, roll back and return the standard JSON 500 envelope without
       leaking internals", spec §1). The test docstring says "account and all
       user-owned data" but only asserts the happy path and preservation of the other
       user.
     - `Vocabulary.TagTombstone` (`vocab_tag_tombstones`) and
       `UserListeningMissTombstone` (`user_listening_miss_tombstones`) are named in
       spec §1's deletion list but are neither created nor asserted in the deletion
       test (aggregates at lines 291-390 cover tokens, settings, word progress, tags,
       word tags, story progress, listening miss/history, sync revisions, clear
       watermark, custom requests, attempts, syllable results, reports, blocks).
     - `Accounts.delete_account(_user)` fallback (`accounts.ex:204`) is never called.
   - Fix: create a tag tombstone + listening-miss tombstone for `user` (e.g. via
     `Vocabulary.rename_tag/3`/`Vocabulary.delete_tag/2` and
     `ListeningMisses.put_tombstone/3`) and assert both tables are empty after
     deletion. Add a direct `Accounts.delete_account(:not_a_user)` assertion for the
     `{:error, :invalid_user}` clause, and cover the controller's 500 envelope if a
     non-invasive failure injection point exists (without mocking `Repo`, per the
     mock-only-at-boundaries law).

4. **Spec §2.2/§2.5: blocking a username before it exists (later signup) is untested**
   - File: `test/language_app_web/controllers/mobile/community_controller_test.exs:559-667`.
   - Evidence: the block test only blocks an existing author's username (lines 569-589).
     Spec §2.2 says "blocking a username that later signs up should still hide their
     stories". The filter is implemented by resolving `blocked_usernames` to user ids
     (`custom_stories.ex:584-603`), so the delayed-signup path is a distinct code path
     worth locking in.
   - Fix: add a test that POSTs `/community/users/future_writer/block` (200), then
     creates the user `future_writer` + published community story, and asserts the
     viewer's `/community/stories` and `/community/liked` exclude it while a guest
     still sees it.

5. **robots assertion is ineffective for the new allow rules; sitemap priority/changefreq unasserted**
   - File: `test/language_app_web/controllers/legal_controller_test.exs:95-98`.
   - Evidence: `assert robots =~ "Allow: /"` would pass even if the new
     `Allow: /support` and `Allow: /data-deletion` lines added in
     `lib/language_app_web/controllers/sitemap_controller.ex:20-21` were deleted, and
     `refute robots =~ "Disallow: /support"` only proves absence of one line (a future
     `Disallow: /*` would not be caught). The test name claims "robots allows them"
     but never asserts the Allow lines.
   - Fix: assert `robots =~ "Allow: /support"` and
     `robots =~ "Allow: /data-deletion"`. Also assert the sitemap entries have
     `<changefreq>yearly</changefreq>` and `<priority>0.3</priority>` (spec §3:
     "low priority, yearly") — currently lines 91-93 only check `<loc>`.

6. **Spec §3: `/data-deletion` content assertions omit email-request/identity-verification and moderation-retention text**
   - File: `test/language_app_web/controllers/legal_controller_test.exs:24-45`.
   - Evidence: spec §3 requires `/data-deletion` to cover "Email deletion requests to
     `support@bornfluent.app` for users who cannot sign in, and identity verification
     expectations" and "moderation records may be kept only where required for abuse
     handling/legal compliance". The template contains both
     (`lib/language_app_web/controllers/legal_html/data_deletion.html.heex`: "If you
     cannot access the app or sign in, email", "We may ask you to verify account
     ownership before deleting", "Moderation records may be kept only where required
     for abuse handling or legal compliance") but the test only asserts
     `"support@bornfluent.app"`, `"30 days"` and the deletion-step/links strings
     (lines 30-42). Removing the identity-verification or moderation-retention
     sentences would not fail any test.
   - Fix: assert those phrases (or element ids `#data-deletion-email`) in the
     `/data-deletion` test. Similarly, `/support` (lines 5-21) never asserts an email
     fallback for deletion, only the email address itself; add a phrase check for the
     email-fallback wording.

7. **Username validation boundaries under-tested (spec §2.5 "empty/over 30/encoded")**
   - File: `test/language_app_web/controllers/mobile/community_controller_test.exs:534-557`.
   - Evidence: cases are `URI.encode("   ")` (encoded blank) and 31 `"a"`s. Missing:
     *exactly 30* characters must be accepted (boundary), and a percent-encoded value
     whose decoded length is 31 (e.g. `String.duplicate("%61", 31)`) must be 422;
     also `POST`/`DELETE` responses for a whitespace-padded username (e.g.
     `%20alice%20`) — the controller trims for normalization and matching, and the
     test currently asserts the response echoes the raw uppercase input at line 577,
     which does not pin trimming or normalized storage.
   - Fix: add the 30-char accepted case, the percent-encoded 31-char rejection, and
     assert the stored row is `String.downcase(author.username)`.

8. **`"blocks idempotently..."` ends with an unrelated assertion on `UserStoryReport`**
   - File: `test/language_app_web/controllers/mobile/community_controller_test.exs:666`.
   - Evidence: `assert Repo.aggregate(UserStoryReport, :count, :id) == 0` is in the
     block/unblock test, which never creates a report; it is coupling that adds no
     signal and would mask accidental report creation by some other fixture in the
     future. The report-deletion assertion already lives in
     `me_controller_test.exs:369-373`.
   - Fix: delete line 666 (or move report checks to the report describe).

### Suggestions

9. **Legal page tests assert raw copy substrings rather than DOM structure.**
   `test/language_app_web/controllers/legal_controller_test.exs:10-20, 30-43, 51-68, 76-85`
   asserts long exact copy fragments; `AGENTS.md` prefers `LazyHTML`/`element`/`has_element?`
   selectors. The templates already expose stable ids (`#support-page`,
   `#support-email-link`, `#data-deletion-page`, `#data-deletion-email`). Use
   `LazyHTML.from_document(html) |> LazyHTML.query(...)` for links/ids and keep only a
   few wording checks for spec-mandated phrases. Also `refute html =~ "/welcome"`
   (lines 20, 43) is a weak negative assertion — redirects already fail
   `html_response(conn, 200)`; if kept, assert on `get_resp_header(conn, "location") == []`
   instead.

10. **Sitemap/robots tests are duplicated in a legal-page file.**
    `test/language_app_web/controllers/legal_controller_test.exs:89-100` overlaps with
    `test/language_app_web/seo_test.exs:28-83` (`robots.txt and sitemap.xml` describe).
    Move the new `/support` + `/data-deletion` sitemap/robots assertions next to the
    existing ones in `seo_test.exs` (and add `/support` + `/data-deletion` canonical
    link assertions there if desired — the controller passes `canonical_url`, but
    `legal_controller_test` never checks `link[rel=canonical]` for the new pages).

11. **`Moderation` context has no unit test file.** The new module
    `lib/language_app/moderation.ex` is only exercised indirectly through controller
    tests. The fallback clauses (`report_story/3` non-map at `moderation.ex:44-49`,
    `block_author/2` non-binary at `:106-110`, `unblock_author/2` non-binary at
    `:148-150`, `normalize_username/1` non-binary at `:84`, `blocked/2` fallback at
    `:175`, `blocked_usernames/1` non-integer at `:162`) and the report `details`
    boundary (exactly 1000 chars accepted, per `UserStoryReport` changeset) have zero
    direct coverage. Add `test/language_app/moderation_test.exs` for changeset
    validation, normalization, and idempotent block/unblock, including the 1000/1001
    boundary.

12. **Context-level blocking filter coverage is only indirect.**
    `test/language_app/custom_stories_test.exs` was not updated; blocking exclusion for
    `list_community_stories/2`, `list_liked_community_stories/3`,
    `community_level_counts/1`, and `list_community_hsk_levels/1` (see Finding 1) is
    tested only through HTTP/JSON. Add context tests for `viewer_id: nil` (unchanged),
    blocked viewer, non-blocked other viewer, and case-insensitive username matching
    (`String.upcase`).

13. **Account-deletion test is one ~235-line test (me_controller_test.exs:190-426).**
    Consider splitting into focused tests sharing a private setup helper (`setup
    account_with_owned_data/0` or a named `setup` block) — e.g. "deletes owned rows",
    "deletes authored stories and children", "invalidates tokens and login", "preserves
    other users' data", "removes moderation rows" — so a failure identifies which
    invariant broke. Also add an assertion that reports *targeting* the user's authored
    story (created by `other`) are removed by the story FK cascade, and that shared
    dictionary entries/seed stories remain (`Repo.get(DictionaryEntry, entry.id)` not nil).

14. **Missing test for report route positive path with 1000-char details and for
    `details` non-string types.** `community_controller_test.exs:469-479` only checks
    1001 chars rejected; add the exact 1000-char accepted case.

15. **Fixture data in `community_controller_test.exs:15-17` uses fixed dictionary
    values (`"学校"`, `"老师"`, `"你"`).** Safe today because the SQLite sandbox rolls
    each test back, but `dictionary_entry_fixture` defaults are sequence-based for a
    reason (`test/support/fixtures.ex:49-61`); using the unique defaults (and passing
    the expected simplified word into the story/token helper) avoids surprise unique
    constraint failures if the suite ever moves to `async: true` or a seeded DB.

16. **`community_controller_test.exs:386` uses magic ID `1000001`** in the report 401
    test. It is functionally harmless (auth halts first), but derive it via
    `ContentIds.custom_story_id(123)` or an explicit variable so it doesn't look like
    a real fixture row.

17. **Deletion test does not assert the 422 response has no side effects on other
    users.** The confirm test (lines 166-188) verifies the user still exists and can
    log in, which is good; that is sufficient — no change required. (Noted as
    verified.)

### Reload / URL-param concerns (AGENTS.md Iron Law 1)

- **Not applicable** to these changes: no new LiveView interactive state was added, and
  the legal pages are plain controller-rendered HTML. The guest/reload behavior that
  matters is covered: `LegalControllerTest` uses `build_conn_without_language()`
  (fresh cookieless connection mirroring a first visit/reload) and asserts 200, no
  `/welcome` redirect, and required content.
- The one stateful behavior from spec §2.3 — "hidden immediately after blocking
  (refetch) and reappear after unblocking" — is covered by new GET requests in the
  block test (`community_controller_test.exs:599-664`), which is the API equivalent
  of a refetch/reload. The web LiveView equivalents (Finding 1) need their own
  `live(conn, ~p"/community")` reload/mount coverage.

## Spec §1 / §2.5 / §3 test checklist

| Spec test bullet | Coverage | Status |
|---|---|---|
| §1 unauth DELETE /me → 401 | me_controller_test.exs:153-164 | OK |
| §1 missing/wrong confirm → 422 fields.confirm, user exists | :166-188 | OK |
| §1 valid deletion 204; all owned rows + authored story/children gone | :190-390 | Mostly OK (tombstones missing — #3) |
| §1 authored community story gone from community stories | :418-426 | OK |
| §1 old token → 401; old credentials login fails | :404-416 | OK |
| §1 transactional / other user's data preserved | :392-401 | Partial (no rollback/500 path — #3) |
| §2.5 report auth / 404 story_not_found / 422 exact fields / 201 + row | community_controller_test.exs:384-521 | OK |
| §2.5 block/unblock auth, 422 invalid username, idempotency | :523-597, 641-655 | OK (boundaries — #7) |
| §2.5 blocked author hidden from stories/liked for viewer, visible to guests/others, restored on unblock | :599-664 | OK |
| §2.5 account deletion removes reports/block rows/authored stories | me_controller_test.exs:369-390 | OK |
| §2.5 OPTIONS preflight 204 + CORS for new routes | none | Missing — #2 |
| §3 /support, /data-deletion 200 guest, no /welcome redirect, email, steps, links | legal_controller_test.exs:4-45 | OK (some §3 copy — #6) |
| §3 privacy/terms updated content | :47-87 | OK |
| §3 sitemap includes new URLs | :89-93 | OK (priority/changefreq — #5) |
| §3 robots allows new URLs | :95-98 | Ineffective assertion — #5 |
