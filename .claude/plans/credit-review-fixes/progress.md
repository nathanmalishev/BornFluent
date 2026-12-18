# Progress — Credit System Review Fixes

- [Phase 1] Started: deployment docs and config contract

- [Phase 1] Completed 1.1/1.2 — updated docs/DEPLOYMENT.md, README.md, .env.example with Turnstile keys, admin production allowlist requirement, and fail-closed notes. Verification: doc review; no code changed.

- [Phase 2] Started/completed 2.1-2.3 — updated Accounts.update_credits for keyword attrs and forced absolute persistence; added unit + LiveView stale-balance tests. Verification: mix compile --warnings-as-errors; mix test test/language_app/accounts_test.exs test/language_app_web/live/admin_live_test.exs (49 tests, 0 failures).

- [Phase 3] Started/completed 3.1-3.4 — made CustomStories debit/request/job atomic; removed LiveView separate enqueue; added refresh_current_user on credit/enqueue failures; added tests. Verification: mix compile --warnings-as-errors; mix test test/language_app/custom_stories_test.exs test/language_app_web/live/custom_story_live_test.exs (46 tests, 0 failures).

- [Phase 4] Started/completed 4.1-4.3 — added JobEnqueuer, transactional after_persist hook in Pipeline.persist_draft, propagated worker enqueue errors, added rollback/error tests. Verification: mix compile --warnings-as-errors; mix test test/language_app/content/pipeline_test.exs test/language_app/content/workers_test.exs test/language_app/content/custom_story_workers_test.exs (46 tests, 0 failures).

- [Phase 5] Started/completed 5.1-5.2 — added admin_allow_unlisted fail-closed config, prod runtime ADMIN_USERNAMES guard, AdminAuth fallback change, tests. Verification: mix compile --warnings-as-errors; mix test test/language_app_web/live/admin_live_test.exs test/language_app_web/live_shell_test.exs (32 tests, 0 failures).
- [Phase 6] Started: focused tests + full precommit + doc/config review

- [Phase 6] Completed 6.1-6.3 — focused tests 142/0; mix format && mix precommit 595 tests/0 failures (1 excluded); verified production env docs include Turnstile + admin vars with placeholders only.
