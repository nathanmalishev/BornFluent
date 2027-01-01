# Code Review: delete-api (account deletion, UGC moderation, legal pages)

Verdict: **PASS WITH WARNINGS**

Scope reviewed: `lib/language_app/accounts.ex` (`delete_account/1`),
`lib/language_app/moderation.ex`, `lib/language_app/moderation/*`,
`lib/language_app/custom_stories.ex` (blocked-author filtering),
`lib/language_app_web/router.ex`, `lib/language_app_web/controllers/mobile/me_controller.ex`,
`lib/language_app_web/controllers/mobile/community_controller.ex`,
`lib/language_app_web/controllers/legal_controller.ex`,
`lib/language_app_web/controllers/legal_html/{support,data_deletion,privacy,terms}.html.heex`,
`lib/language_app_web/controllers/sitemap_controller.ex`, the two new migrations,
and the new/updated tests (`legal_controller_test.exs`, `me_controller_test.exs`,
`community_controller_test.exs`).

Spec §1–§3 contract checks that pass:
- `DELETE /api/v1/me` is under `:mobile_api_auth` (router.ex:306), validates `confirm == "DELETE"`
  (me_controller.ex:30), returns 422 with `fields.confirm` (me_controller.ex:42-49), 204 with empty
  body *after* the transaction commits (me_controller.ex:31-33), and 500 `internal_server_error`
  on failure matching the codebase convention (`sync_controller.ex:24`).
- Deletion order is story-then-user inside one `Repo.transaction/1` (accounts.ex:187-196), which
  correctly handles `stories.author_id on_delete: :nilify_all`; every `references(:users)` FK in
  `priv/repo/migrations` is `on_delete: :delete_all`, and both new tables use `:delete_all`
  (20270101013625 lines 6-7, 20270101013626 line 6). No uncascaded `user_id` columns exist.
- Report route decodes mobile story IDs and resolves `published`/`custom`/current-language stories
  (community_controller.ex:90-114, 162-169); reasons/details validation matches the spec
  (user_story_report.ex:13-64); 422 field keys match.
- Block/unblock routes are on the authenticated scope (router.ex:312-313), trim + case-fold
  usernames consistently with `User` (user_blocked_author.ex:45-70, user.ex:126-140), are
  idempotent, and return `blocked: true/false` + `username`.
- `list_community_stories/2`, `list_liked_community_stories/3`, `list_community_hsk_levels/1`,
  `community_level_counts/1` all filter blocked authors when `viewer_id`/`user_id` is present and
  are unaffected for guests (custom_stories.ex:584-605).
- `/support` and `/data-deletion` are in the public `:browser` scope (router.ex:103-104), render for
  cookieless guests, include the support email, deletion steps, retention, and all required links;
  sitemap and robots include them (sitemap_controller.ex:20-21, 44-45).
- Tests cover the spec cases, including cascade checks, other-user preservation, token
  invalidation, login failure, wrong-language/draft/seed 404s, idempotent block/unblock, and
  viewer-only filtering. `URI.encode("   ", ...)` path test is valid because
  `Plug.Router.Utils.decode_path_info!/1` URI-decodes segments.

## Warnings

1. **`lib/language_app/accounts.ex:200-201` — broad, silent `rescue` around the deletion
   transaction.**
   ```elixir
   rescue
     error -> {:error, error}
   ```
   This catches every exception (including `Ecto.StaleEntryError`, `DBConnection.ConnectionError`,
   and programmer bugs) and returns it without logging. Combined with `me_controller.ex:34`
   (`{:error, _reason} ->` discards the reason), any production deletion failure produces a 500
   with zero trace. It also turns a concurrent double `DELETE /me` (`Repo.delete/1` on an already
   deleted row raises `Ecto.StaleEntryError`) into a 500 instead of a harmless 401/204. The
   codebase already has the right pattern to copy — `listening_misses.ex:84-96` rescues only
   known persistence exceptions:
   ```elixir
   rescue
     error in [Ecto.ConstraintError, DBConnection.ConnectionError, Exqlite.Error] ->
       Logger.error("account deletion failed: #{Exception.message(error)}")
       {:error, :persistence_failed}
   ```

2. **`lib/language_app/moderation.ex:98-112` — `block_author/2` is a TOCTOU read-then-insert, so
   idempotency breaks under concurrent requests.**
   `Repo.get_by/2` followed by `Repo.insert/1` means two simultaneous `POST .../block` calls both
   miss the lookup; the second `Repo.insert/1` hits
   `user_blocked_authors_blocker_id_blocked_username_index` and returns `{:error, changeset}`
   (`user_blocked_author.ex:37-39`). `CommunityController.apply_block_action/3`
   (community_controller.ex:152-161) then maps that to `422 {"fields":{"username":["is invalid"]}}`
   for a username that is perfectly valid. Use a conflict-free insert:
   ```elixir
   %UserBlockedAuthor{blocker_id: blocker_id, blocked_username: normalized}
   |> UserBlockedAuthor.changeset(%{blocked_username: normalized})
   |> ... # or:
   Repo.insert_all(UserBlockedAuthor, [%{blocker_id: blocker_id, blocked_username: normalized,
     inserted_at: now, updated_at: now}], on_conflict: :nothing, conflict_target: [:blocker_id, :blocked_username])
   ```
   (or `Repo.insert` with `on_conflict: :nothing` / re-fetch on unique violation) and return
   `{:ok, row}` in both races.

3. **`lib/language_app/accounts.ex:188` — deleting an authored story cascades into *other* users'
   rows (verify this is intended and documented).**
   `Repo.delete_all(from s in Story, where: s.author_id == ^user_id)` cascades
   `stories -> chapters -> sentences`, and three migrations tie other learners' rows to sentences
   with `on_delete: :delete_all`:
   - `20261223084534_create_user_listening_history.exs:7` (`user_listening_history.sentence_id`)
   - `20261223071223_create_user_listening_misses.exs:7` (`user_listening_misses.sentence_id`)
   - `20261224023448_create_user_listening_miss_tombstones.exs:7`

   So when user A deletes their account, other users lose listening history/misses (and their
   `story_votes`, `user_story_progress`, `user_story_reports` on A's stories — the latter expected
   per spec §1). This matches the schema and spec wording, but `data_deletion.html.heex` and
   `privacy.html.heex` only describe *the requester's* data; consider a one-line code comment
   noting the cross-user cascade so a future migration author doesn't get surprised, and confirm
   product accepts it.

4. **`lib/language_app/moderation/user_story_report.ex:46` — `reason` is trimmed, which the spec
   does not ask for and which loosens the allowed-list validation.**
   `" spam "` is silently normalized to `"spam"` and accepted while `"Spam"` is rejected
   (covered by the new test at community_controller_test.exs:454). The spec only says to trim
   `details` ("`reason` required and in the allowed list"). If strictness is desired, drop
   `|> trim_string(:reason)`; if leniency is desired, add a test assert that documents it as
   intentional.

## Suggestions

1. **`lib/language_app_web/controllers/mobile/community_controller.ex:108,113` — centralize the
   `story_not_found` envelope.** The spec's prose names `MobileJSON.not_found(conn, "Community
   story not found.")`, which emits code `not_found` (and `docs/MOBILE_API.md:133` also documents
   404 code `not_found`), while the contract bullet and tests require `story_not_found`. The
   implementation's choice of `story_not_found` is right per the explicit contract, but the raw
   `MobileJSON.error(conn, 404, "story_not_found", ...)` is duplicated. Add
   `MobileJSON.story_not_found/1` (or extend `not_found/3` with a code) and call it from both
   clauses, mirroring `attempt_not_found/1` in `practice_controller.ex:376-378`.

2. **`lib/language_app_web/controllers/mobile/me_controller.ex:42-49` — use
   `MobileJSON.validation_error/3` instead of raw `MobileJSON.error/5` with atom-keyed fields.**
   `MobileJSON.error` does not run `normalize_fields/1` (mobile_json.ex:61-63); the atom key works
   only because JSON encoding stringifies it, and it bypasses the helper every other controller
   uses for 422s (e.g. `listening_controller.ex:51,120`):
   ```elixir
   MobileJSON.validation_error(conn, %{confirm: ["type DELETE to confirm account deletion"]})
   ```

3. **`me_controller.ex:54-60` and `community_controller.ex:116-122` — duplicated `body_params/1`.**
   Identical private helpers guarding `%Plug.Conn.Unfetched{}` / non-map bodies. Move once into
   `LanguageAppWeb.Mobile.Params` (or a small helper imported by both).

4. **`lib/language_app/moderation.ex:119-123` — awkward invalid-changeset construction in the
   fallback `block_author/2` clause.**
   ```elixir
   %UserBlockedAuthor{blocker_id: blocker_id}
   |> UserBlockedAuthor.changeset(%{blocked_username: nil})
   |> Repo.insert()
   ```
   `Repo.insert/1` on an invalid changeset is dead work; `unblock_author/2` (moderation.ex:147-148)
   already uses `invalid_username_changeset/1` (moderation.ex:177-180). Use the same helper for
   symmetry.

5. **`community_controller.ex:124-134` — redundant normalization and an assignment inside `with`.**
   `String.trim/1` runs in the controller, then `Moderation.normalize_username/1` trims and
   validates again, then `UserBlockedAuthor.changeset/2` normalizes a third time. The `with`
   clause `trimmed = String.trim(username)` is an assignment masquerading as a match. A cleaner
   shape:
   ```elixir
   def block(conn, %{"username" => username}) when is_binary(username) do
     user = conn.assigns.current_user

     case Moderation.normalize_username(username) do
       {:ok, normalized} -> apply_block_action(conn, user, normalized)
       :error -> MobileJSON.validation_error(conn, %{username: ["is invalid"]})
     end
   end
   ```
   (`normalize_username/1` already checks `String.valid?/1` and trims, so this is equivalent.)
   Note the response currently echoes the trimmed input verbatim (e.g. uppercased username in
   community_controller_test.exs:577) while `unblock_author/2` returns `{:ok, normalized}` and that
   value is discarded; pick one contract and make it explicit (`@doc` on `block/2`).

6. **`lib/language_app_web/controllers/legal_html/support.html.heex` / `legal_controller.ex:41-48`.**
   `support/2` passes `effective_date` but the support template never renders a "Last updated" line
   (unlike privacy/terms/data-deletion) — either render it or drop the unused assign. Also only
   `support-email-link` has a DOM id; add ids to the key legal links/actions per AGENTS.md
   ("Always add unique DOM IDs to key elements") so tests can use element assertions instead of
   raw HTML substring matching (currently `legal_controller_test.exs:16-19,35-37`).

7. **Docs staleness: `docs/MOBILE_API.md`.** The endpoint table (lines 194-205) and sample router
   (lines 996-1021) still omit `DELETE /api/v1/me`, `POST /api/v1/community/stories/:id/report`,
   and `POST/DELETE /api/v1/community/users/:username/block`, and the 404 error table (line 133)
   doesn't mention `story_not_found`. Non-blocking, but the next mobile client integration will
   read that doc.

## Test coverage notes

- No OPTIONS preflight test was added for the new routes, but `mobile/plumbing_test.exs:46-52`
  already asserts arbitrary nested paths return 204 + CORS headers, and the CORS plug allow-methods
  list includes `DELETE` (`plugs/mobile_cors.ex:14-16`). Acceptable.
- No test exercises `Accounts.delete_account/1` rollback/500 behavior, nor the concurrent
  block/double-delete warning paths above.
