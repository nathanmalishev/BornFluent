# Credit System Review Fixes — Implementation Plan

Source: PR #22 review findings (5 unresolved inline threads + 4 architecture findings)
Depth: deep (multi-domain: config/docs, Ecto transactions, Oban workers, LiveView, admin auth)
Split decision: single plan (shared credit/handoff flow; keep behavior consistent across phases)
Deferred findings: **none** — every review finding is mapped below.

## Traceability

| Finding | Source | Covered by |
|---|---|---|
| Turnstile keys missing from production provisioning docs | `PRRT_kwDOWW0Hzs7F3-DF` (Major) | Phase 1 |
| LiveView balance stale after failed credit check | `PRRT_kwDOWW0Hzs7F3-DH` (Minor) | Phase 3 |
| Keyword attrs crash `update_credits/2` | `PRRT_kwDOWW0Hzs7F3-DL` (Minor) | Phase 2 |
| Explicit balance not persisted / stale cached user | `PRRT_kwDOWW0Hzs7F3-DO` (Minor) + architecture | Phase 2 |
| Failed enqueue keeps credit; debit/job handoff gap | `PRRT_kwDOWW0Hzs7F3-DR` (Minor) + architecture | Phase 3 |
| `GenerateStoryWorker` swallows audio/verification enqueue errors | Architecture finding | Phase 4 |
| `VerifyStoryWorker` swallows regeneration enqueue errors | Architecture finding | Phase 4 |
| Admin portal allows any signed-in user when `ADMIN_USERNAMES` empty in prod | Architecture finding | Phase 5 |

---

## Phase 1 — Deployment docs and config contract `[docs]`

- [x] **1.1 Update production secret provisioning commands** `[docs]` — added TURNSTILE_SITE_KEY/SECRET_KEY and ADMIN_USERNAME/PASSWORD/USERNAMES to DEPLOYMENT.md and README.md secret commands; documented fail-closed production requirements.
  - Files: `docs/DEPLOYMENT.md`, `README.md`
  - Add `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY` to the `flyctl secrets set` / `fly secrets set` commands and bullet list.
  - Document that the app fails closed at boot if either Turnstile key is missing, so they must be provisioned **before** deploying this release.
  - Add `ADMIN_USERNAME`, `ADMIN_PASSWORD`, and `ADMIN_USERNAMES` to `docs/DEPLOYMENT.md` secret provisioning and document that `ADMIN_USERNAMES` is required in production (see Phase 5).
  - Keep the runtime startup guard in `config/runtime.exs` unchanged.

- [x] **1.2 Align env documentation** `[docs]` — updated .env.example and README config notes to distinguish local dev defaults from required production values.
  - Files: `.env.example`, `README.md`
  - Update admin/Turnstile comments to distinguish local development defaults from required production values.
  - Ensure example commands do not contain real secrets.

---

## Phase 2 — Accounts credit writes `[ecto][test]`

- [x] **2.1 Accept keyword attributes without raising** `[ecto]` — split `update_credits/2` integer/list/map clauses; keyword lists converted with `Map.new/1`.
  - File: `lib/language_app/accounts.ex`
  - Split `update_credits/2` clauses so integer → map, list/keyword → `Map.new(attrs)`, then map handling.
  - Keep casts/validations in `User.credits_changeset/2`; no `cast` on keyword lists.

- [x] **2.2 Force-persist the validated absolute balance** `[ecto]` — validate then `force_change(:credits, value)` before `Repo.update/1`; invalid changesets return error without update.
  - File: `lib/language_app/accounts.ex`
  - After validating with `User.credits_changeset/2`, read the validated value with `Ecto.Changeset.get_field(changeset, :credits)`.
  - Apply `Ecto.Changeset.force_change(changeset, :credits, value)` before `Repo.update/1` so equal-to-cached-struct submissions still write the absolute value and refresh `updated_at`.
  - Return `{:error, changeset}` without calling `Repo.update/1` when invalid.
  - Pattern:
    ```elixir
    def update_credits(%User{} = user, attrs) when is_map(attrs) do
      changeset = User.credits_changeset(user, attrs)

      if changeset.valid? do
        changeset
        |> Ecto.Changeset.force_change(:credits, Ecto.Changeset.get_field(changeset, :credits))
        |> Repo.update()
      else
        {:error, changeset}
      end
    end
    ```

- [x] **2.3 Tests** `[test]` — added keyword-input and stale-struct tests in `accounts_test.exs` and stale-detail regression in `admin_live_test.exs`; 49 focused tests pass.
  - File: `test/language_app/accounts_test.exs`
  - Cover `Accounts.update_credits(user, credits: 25)` keyword input.
  - Cover stale struct: load user at 150, update DB directly to 149, call `update_credits(stale_user, 150)`, assert DB is 150 and returned user is 150.
  - Keep negative / non-integer validation tests.
  - File: `test/language_app_web/live/admin_live_test.exs`
  - Add a stale-detail regression: page shows 150, DB balance becomes 149 behind the LiveView, submit 150, assert DB becomes 150 (not just UI text).

---

## Phase 3 — Atomic custom-story handoff and live balance refresh `[ecto][oban][liveview][test]`

- [x] **3.1 Make debit + request + generation job atomic** `[ecto][oban]` — `create_request/2` (plus test seam `/3`) now inserts request and `GenerateStoryWorker` job inside the same transaction as the credit debit; enqueue errors roll back and return `{:error, {:enqueue_failed, reason}}`; moduledoc updated.
  - File: `lib/language_app/custom_stories.ex`
  - Update `create_request/2` (optionally `/3` with a test-only `:enqueue_fun` seam) so the transaction performs:
    1. conditional credit decrement (`credits >= cost`);
    2. request insert;
    3. `GenerateStoryWorker` insert with `%{"request_id" => request.id}`.
  - On any failure, `Repo.rollback/1`: no request row, no debit, no job.
  - Return `{:error, changeset}` for validation/credit failures and `{:error, {:enqueue_failed, reason}}` for job insert failures.
  - Update `CustomStories` moduledoc: callers no longer enqueue separately.
  - Verify Oban Lite transaction participation on SQLite with a test that asserts rollback behavior.

- [x] **3.2 Simplify LiveView submission path** `[liveview]` — removed local `enqueue_generation/1` and `mark_failed` path; LiveView refreshes user/scope from DB and handles `{:error, {:enqueue_failed, _}}` with flash and no failed request.
  - File: `lib/language_app_web/live/custom_story_live.ex`
  - Remove local `enqueue_generation/1`.
  - Call `CustomStories.create_request/2` once; remove `mark_failed` on enqueue failure because the transaction already rolled back.
  - On success: refresh `current_user` (and `current_scope`) from DB, keep existing flash/step/stream updates.
  - On `{:error, {:enqueue_failed, _reason}}`: flash queue error, refresh user, assign requests; no failed request row.

- [x] **3.3 Refresh balance on credit failure** `[liveview]` — credit-error branch reloads current user and refreshes both `current_user` and `current_scope` via shared helper (`#custom-credits-balance` and notice update).
  - File: `lib/language_app_web/live/custom_story_live.ex`
  - In the `{:error, changeset}` branch, when `changeset.errors` has `:credits`, reload the user from DB before returning socket so `#custom-credits-balance` and `#custom-credits-notice` reflect latest balance.
  - Update both `:current_user` and `:current_scope` from the reloaded user (or use shared helper for all refresh paths).

- [x] **3.4 Tests** `[test]` — added atomic job insert + enqueue-failure rollback tests in `custom_stories_test.exs` and DB-drift balance-refresh test in `custom_story_live_test.exs`; existing live submit assertions cover single job + deducted balance. Focused run: 46 tests, 0 failures.

---

## Phase 4 — Durable worker prerequisite and regeneration handoffs `[oban][test]`

- [x] **4.1 Propagate `GenerateStoryWorker` prerequisite enqueue errors** `[oban]` — added `JobEnqueuer` wrapper returning `:ok | {:error, reason}`; `Pipeline.persist_draft/3` now accepts transactional `:after_persist`, rolling back story tree on error; standard and custom paths propagate `{:error, {:prerequisite_enqueue_failed, reason}}`.
  - Files: `lib/language_app/content/workers/generate_story_worker.ex`, `lib/language_app/content/pipeline.ex`
  - Change `insert_job/2` to return `:ok | {:error, reason}`; treat `{:ok, %Oban.Job{conflict?: true}}` as success, propagate real errors.
  - Extend `Pipeline.persist_draft/3` with an optional `:after_persist` callback executed inside its existing `Repo.transaction`; rollback the draft tree if callback returns `{:error, reason}`.
  - Standard path: enqueue audio + verification in `:after_persist`; on failure return an Oban-retryable `{:error, {:prerequisite_enqueue_failed, reason}}` instead of reporting success/cancelling.
  - Custom path: enqueue audio + verification with request args in `:after_persist`; attach request story only after transaction success (ensure request attachment and broadcast are not emitted for rolled-back drafts).
  - Do not create duplicate drafts on Oban retry: rollback removes the draft tree; retry regenerates cleanly.

- [x] **4.2 Propagate `VerifyStoryWorker` regeneration enqueue errors** `[oban]` — `enqueue_regeneration/1` returns `:ok | {:error, reason}`; failure returns retryable `{:error, {:regeneration_enqueue_failed, reason}}` and does not report `regenerated: true` or mark request failed.
  - File: `lib/language_app/content/workers/verify_story_worker.ex`
  - `enqueue_regeneration/1` returns `:ok | {:error, reason}`.
  - In `handle_verification_failure/6`, only return `{:ok, %{regenerated: true, ...}}` after a durable `:ok`.
  - On enqueue error, return `{:error, {:regeneration_enqueue_failed, reason}}` so Oban retries; do not fall through to terminal failure or claim success.

- [x] **4.3 Tests** `[test]` — added transactional rollback test in `pipeline_test.exs`, standard worker audio/verification enqueue-failure rollback tests and regeneration enqueue-failure test in `workers_test.exs`, plus custom worker rollback/regeneration enqueue-failure tests. Focused run: 46 tests, 0 failures.
  - Files: `test/language_app/content/workers_test.exs`, `test/language_app/content/custom_story_workers_test.exs`, `test/language_app/content/pipeline_test.exs`
  - Add an enqueue-failure seam (e.g. optional enqueue function option/config) used only by tests.
  - Assert `Pipeline.persist_draft` rolls back story/tree when `:after_persist` fails.
  - Assert GenerateStoryWorker returns retryable error and leaves no persisted draft/jobs when audio or verification enqueue fails (standard + custom request).
  - Assert VerifyStoryWorker returns retryable error, does not return `regenerated: true`, and does not mark custom request failed when regeneration enqueue fails.
  - Keep existing happy-path tests asserting both prerequisite jobs are enqueued.

---

## Phase 5 — Admin production authorization boundary `[config][auth][docs][test]`

- [x] **5.1 Fail closed when no admin allowlist is configured** `[config][auth]` — added `:admin_allow_unlisted` (default false; true in dev/test); `runtime.exs` raises in prod when `ADMIN_USERNAMES` is empty and sets allow-unlisted false; `AdminAuth.admin?/1` fails closed when allowlist empty unless opt-in true; docs/comments updated.
  - Files: `config/config.exs`, `config/dev.exs`, `config/test.exs`, `config/runtime.exs`, `lib/language_app_web/admin_auth.ex`
  - Add explicit `:admin_allow_unlisted` config key (default `false` = fail closed).
  - Set `true` only in dev/test to preserve local fallback `ADMIN_USERNAMES` behavior.
  - `config/runtime.exs` for prod: set `admin_allow_unlisted: false` and raise at boot when `admin_usernames == []` with a clear message naming `ADMIN_USERNAMES`.
  - `AdminAuth.admin?/1`: when allowlist is empty, return `Application.get_env(:language_app, :admin_allow_unlisted, false)` instead of unconditionally `true`.
  - Update moduledocs for `AdminAuth` and `.env.example` / README notes.

- [x] **5.2 Tests** `[test]` — kept local fallback test and added test denying access with empty allowlist + `admin_allow_unlisted: false` (404). Verification: mix compile --warnings-as-errors; admin/shell tests 32 tests, 0 failures.

---

## Phase 6 — Verification `[verify]`

- [x] **6.1 Focused tests** — ran specified focused suite: 142 tests, 0 failures.
  - `mix test test/language_app/accounts_test.exs test/language_app/custom_stories_test.exs test/language_app/content/custom_story_workers_test.exs test/language_app/content/workers_test.exs test/language_app/content/pipeline_test.exs test/language_app_web/live/custom_story_live_test.exs test/language_app_web/live/admin_live_test.exs`
- [x] **6.2 Full precommit** — `mix format && mix precommit` passed: 595 tests, 0 failures (1 excluded).
  - `mix format`
  - `mix precommit` (compile warnings-as-errors, deps.unlock --unused, format, full test suite)
- [x] **6.3 Doc/config review** — grepped DEPLOYMENT.md, README.md, .env.example; all production commands include ADMIN_USERNAME, ADMIN_PASSWORD, ADMIN_USERNAMES, TURNSTILE_SITE_KEY, TURNSTILE_SECRET_KEY; examples contain only placeholders/test keys.
  - Grep `docs/DEPLOYMENT.md`, `README.md`, `.env.example` for `TURNSTILE_SITE_KEY`, `TURNSTILE_SECRET_KEY`, `ADMIN_USERNAMES` and verify commands include all required production values.
  - Confirm no secrets committed.

---

## Risks / Deep self-check

1. **What breaks if Oban insert participates in the SQLite transaction differently than assumed?**
   - Mitigate with an explicit rollback test asserting no request row, no debit, and no job. If nested transaction behavior is unsuitable, fall back to `Oban.insert_all`/`Ecto.Multi` within the same checked-out transaction and keep rollback semantics.
2. **What if a paid request's worker permanently exhausts retries after enqueue failure?**
   - The fix prevents silent success and duplicate drafts; document retry behavior. If terminal failure still leaves a charged request, treat refund/recovery as a separate explicit policy decision rather than silently adding partial refunds here.
3. **What if requiring `ADMIN_USERNAMES` in prod breaks existing deployments?**
   - This is intentional fail-closed behavior and matches the Turnstile guard; Phase 1 docs will tell operators to provision it before upgrading. Local dev/test fallback remains available via `admin_allow_unlisted: true`.

## Deferred findings

None. All 5 inline review threads and all 4 review-summary architecture findings are covered by the phases above.
