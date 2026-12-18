# Scratchpad — Credit System Review Fixes

Status: COMPLETE (planning from PR review; review findings are treated as research)

Source: PR #22 review triage
- Unresolved inline threads: `PRRT_kwDOWW0Hzs7F3-DF`, `PRRT_kwDOWW0Hzs7F3-DH`, `PRRT_kwDOWW0Hzs7F3-DL`, `PRRT_kwDOWW0Hzs7F3-DO`, `PRRT_kwDOWW0Hzs7F3-DR`
- Review summary `PRR_kwDOWW0Hzs8AAAABfZxBcA` (COMMENTED, 4 architecture findings)
- No research agents spawned: findings were already concrete and the relevant source files were inspected directly.

## Concern-track checklist

- [x] Deployment/config contract: Turnstile keys in production provisioning docs (DF)
- [x] LiveView credit failure refresh (DH)
- [x] Accounts `update_credits/2` keyword handling (DL)
- [x] Accounts absolute-balance persistence and stale admin form (DO + architecture)
- [x] Atomic paid custom-story handoff and enqueue failure behavior (DR + architecture)
- [x] `GenerateStoryWorker` prerequisite job enqueue failure handling (architecture)
- [x] `VerifyStoryWorker` regeneration enqueue failure handling (architecture)
- [x] Admin production authorization boundary (architecture)
- [x] Verification/test plan

## Evidence captured

- `config/runtime.exs` already raises in prod when `TURNSTILE_SITE_KEY` / `TURNSTILE_SECRET_KEY` are missing.
- `docs/DEPLOYMENT.md` step 2 and `README.md` deployment secret command omit both Turnstile keys; `docs/DEPLOYMENT.md` also omits admin environment variables.
- `CustomStories.create_request/2` commits debit + request, while `CustomStoryLive.enqueue_generation/1` inserts the Oban job afterwards.
- `CustomStoryLive` credit-error branch returns without reloading `current_user`.
- `Accounts.update_credits/2` accepts `is_list/1` but passes keyword attrs directly to `cast/4`; it also relies on `Repo.update/1` change detection against a cached struct.
- `GenerateStoryWorker.insert_job/2` logs and returns `:ok` on `Oban.insert` errors.
- `VerifyStoryWorker.enqueue_regeneration/1` logs and returns `:ok` on `Oban.insert` errors, and `handle_verification_failure/6` always reports `regenerated: true`.
- `AdminAuth.admin?/1` allows any signed-in user when `admin_usernames` is `[]`; `config/runtime.exs` does not require the allowlist in prod.

## Decisions

- **Chosen handoff fix:** debit, request insert, and initial `GenerateStoryWorker` job insert run in one `Repo.transaction`; Oban insert failures roll back the debit and request.
- **Chosen stale admin fix:** validate with `credits_changeset/2`, then `force_change(:credits, value)` before `Repo.update/1` so an explicit absolute balance is always written.
- **Chosen worker fix:** propagate prerequisite job insert failures; make draft persistence + prerequisite job inserts atomic (rollback on enqueue failure) so Oban retries do not leave duplicated drafts or stalled paid requests.
- **Chosen regeneration fix:** `enqueue_regeneration/1` returns `:ok | {:error, reason}`; failure returns an Oban-retryable error instead of `regenerated: true`.
- **Chosen admin boundary:** fail closed by default (`admin_allow_unlisted: false`); dev/test opt in to local fallback; prod requires non-empty `ADMIN_USERNAMES` at boot.
- **Split decision:** single plan. All findings touch the same credit/handoff flow and should be verified together.

## Dead ends / rejected approaches

- Refund-only fix for failed enqueue: does not close the crash gap between debit commit and Oban insert; rejected in favor of a single transaction.
- Relying on `Repo.update/1` change detection for admin credit sets: fails when the submitted value equals the cached struct; rejected in favor of `force_change/3`.
- Swallowing Oban errors as "unique conflict already exists": Oban returns `{:ok, %Job{conflict?: true}}` for uniqueness handles; `{:error, _}` is a real failure and must not be reported as success.

## Verification notes

- Project has no Credo dependency; use `mix precommit` (`compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`) plus focused test files.
- No GitHub mutations, commits, or pushes during planning.
