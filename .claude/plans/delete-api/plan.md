# Plan — delete-api

Spec: `docs/STORE_PUBLISH_BACKEND.md` §1–§3.

## Phase 1: Account deletion [DONE]
- [x] [P1-T1][ecto] Add migration + schema/context for `user_story_reports` and `user_blocked_authors`
- [x] [P1-T2][direct] Add `Accounts.delete_account/1` transactional deletion (authored stories first, then user/cascades)
- [x] [P1-T3][direct] Add `DELETE /api/v1/me` route/action with body-only `confirm: DELETE` validation, 204/422/500 envelopes

## Phase 2: UGC moderation [DONE]
- [x] [P2-T1][direct] Add `LanguageApp.Moderation` context (`report_story/3`, idempotent block/unblock, blocked queries)
- [x] [P2-T2][direct] Add report/block routes + `CommunityController` actions (auth, 404/422/201/200 contracts)
- [x] [P2-T3][direct] Filter blocked authors from community/liked lists and level counts for the viewer only

## Phase 3: Public legal/support pages [DONE]
- [x] [P3-T1][direct] Add `/support` and `/data-deletion` public actions/templates with email, reporting/blocking, deletion steps, retention
- [x] [P3-T2][direct] Update privacy/terms with moderation, deletion, backups, contact, and provider disclosures
- [x] [P3-T3][direct] Add both URLs to sitemap and allow explicitly in robots.txt

## Phase 4: Tests and verification [DONE]
- [x] [P4-T1][test] Extend `me_controller_test.exs` for DELETE validation, full data cascade, token/login invalidation, other-user preservation
- [x] [P4-T2][test] Extend `community_controller_test.exs` for report/block contracts, filtering/restoration, idempotency, invalid usernames
- [x] [P4-T3][test] Add `legal_controller_test.exs` for public pages, content, sitemap, robots
- [x] [P4-T4][verify] `mix compile --warnings-as-errors` + `mix precommit` (1649 tests, 0 failures)

## Phase 5: Review → PR → AI review loop [IN PROGRESS]
- [x] [P5-T1][review] Specialist review of diff (elixir, testing, security) + addressed findings
- [ ] [P5-T2][direct] Commit, push, open PR, apply `ai-review-now` label
- [ ] [P5-T3][direct] Watch/collect/triage/fix PR review rounds, reply/resolve, write ship-report
