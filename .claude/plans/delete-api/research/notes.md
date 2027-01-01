# Research notes — delete-api / store publish backend

Spec: `docs/STORE_PUBLISH_BACKEND.md` (and `/Users/nathan/coding/language_device/docs/BACKEND_LISTING_ENDPOINTS.md`,
`api-mock` handlers/tests, mobile app `api.ts`/`LegalPage.tsx`).

## Findings

- Production audit shows `DELETE /api/v1/me`, report/block routes, `/support`, and
  `/data-deletion` all return 404 in prod because the repo had no implementation yet
  (only `GET /api/v1/me`, community list/levels/upvote, and privacy/terms/attribution).
- Mobile API uses Bearer tokens in `users_tokens` (`context: "mobile_api"`), with
  `:mobile_api` / `:mobile_api_auth` pipelines in `router.ex` and a JSON 404 catch-all.
- Every `references(:users)` FK is already `on_delete: :delete_all`; only
  `stories.author_id` is `on_delete: :nilify_all`, so account deletion must delete
  authored stories explicitly inside the transaction.
- Community lists live in `LanguageApp.CustomStories`; both `list_community_stories/2`
  and `list_liked_community_stories/3` need viewer block filtering (SQL subquery on
  author id avoids N+1 and keeps guest/other viewers unaffected). Level counts are
  exposed by `/community/levels` and web LiveViews, so they also accept `:viewer_id`.
- Public legal pages render through `LegalController` + `legal_html/*.html.heex` in the
  public `:browser` scope (no onboarding language gate). Existing tests assert specific
  privacy/terms strings; preserve them while adding moderation/deletion/provider sections.

## Decisions

- New `LanguageApp.Moderation` context with `UserStoryReport` and `UserBlockedAuthor`
  schemas/changesets; reports allow duplicates with status `"open"`; blocked usernames
  are trimmed + lowercased (matching `Accounts.User`) and block/unblock are idempotent.
- `Accounts.delete_account/1` runs authored story deletion + user deletion in one
  transaction and returns `:ok | {:error, reason}`; controller maps failure to a generic
  500 JSON envelope and success to 204 empty body.
- Mobile JSON body validation for `DELETE /me` reads `conn.body_params` only, so a query
  string cannot satisfy the destructive `confirm: DELETE` contract.
- Report/block validation order matches the mock: story resolution (404
  `story_not_found`) before body validation; reason/details trimmed; exact 422 field
  messages.
