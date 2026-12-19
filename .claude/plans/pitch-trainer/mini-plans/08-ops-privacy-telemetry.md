# Mini-plan 08 — Ops, privacy, telemetry, error/rate-limit polish

**Goal:** make the feature safe and operable: cost/rate controls, privacy copy, config/deployment, logging/telemetry, graceful errors; no new runtime infra.
**Depends on:** 04/05 (flows), 01 (adapter). **Blocks:** 09 (validation), release.
**Status:** COMPLETED. **Evidence:** `research/01-toneperfect-api.md`, `research/03-repo-surface.md`.

## Tasks

- [x] `[elixir]` Concurrency + limits:
  - `LanguageApp.Practice.Concurrency` (small GenServer/Agent gate; configurable max concurrent TonePerfect calls, default 2 matching vendor account limit; queue or fast-fail with `:busy` after short wait; release in `after`/monitor) — used inside `Practice.assess`/adapter wrapper; tests with injectable clock/monitor or simple unit;
  - Per-user rate limit in controller/context using `RateLimiter.hit({:practice_assess, user_id}, config.limit, config.window_ms)` (defaults e.g. 30 per 10 min; configurable in `config/config.exs` / runtime env); return 429 JSON `{error: %{code: "rate_limited", retry_after_ms}}`; add daily attempt cap config if desired.
  - Cost/credit guard: log/persist `billing.credits` per attempt; optional monthly budget check/alert (telemetry + admin note; no hard stop required v1). — `Practice.Concurrency` max 2 fast-fail/monitor/release gate with unit tests (limits/release/idempotent/down-release/multi-slot/reset); per-user `RateLimiter` 30/10min configurable returns 429 `rate_limited` + `retry_after_ms` + retry-after header; credits persisted on attempts and telemetry metrics/ops budget-alert docs added (daily cap deferred).
- [x] `[elixir]` Feature availability/config:
  - `Practice.assessment_enabled?/0` true when adapter is `Fake` (test) or `TONEPERFECT_API_KEY` present; if disabled, PracticeLive shows an informative disabled state (items browsable, record disabled) and controller returns 503 `{error: %{code: "practice_unavailable"}}`; no crash at boot.
  - Support `TONEPERFECT_BASE_URL` override and timeouts/limits via `config :language_app, LanguageApp.Practice...`; add `TONEPERFECT_API_KEY=` to `.env.example` with comment (test vs live); document Fly secret in `docs/DEPLOYMENT.md` or `docs/OWNER_TASKS.md` (owner task: set `TONEPERFECT_API_KEY`).
  - Ensure API key never logged/inspected: `Phoenix` filter_parameters already includes "key"; add `"authorization"`, `"tonperfect_api_key"`/`"tonperfect"` if needed; inspect test. — `assessment_enabled?` + disabled LiveView notice/controller 503 tested; `TONEPERFECT_BASE_URL`/timeout/limit config + `.env.example` comments in place; filter_parameters extended with authorization/toneperfect aliases and config test asserts redaction; Fly secret documented in DEPLOYMENT/OWNER_TASKS.
- [x] `[elixir]` Telemetry/logging:
  - `:telemetry.execute([:language_app, :practice, :assess], %{duration_ms, credits, status, test?}, %{provider, kind, engine_route, attempt_id})`; no audio, no key, no raw provider payload in logs; log warn/error on 402/429/5xx with request id/attempt id;
  - optional `Practice.status/0` (calls `/v1/status`/capabilities? no—avoid extra network; admin/ops doc only). — existing assess event plus error telemetry; `Logger` warn/error on 402/429/5xx/timeouts/network errors with provider/kind/reason/status/code/attempt_id/request_id only (no key/audio/raw payload; tested with CaptureLog); added `language_app.practice.assess.*` telemetry metrics (duration_ms/credits/count); ops docs state no runtime status polling.
- [x] `[legal]` Privacy/terms/consent:
  - Add short consent/disclosure near recorder and in `docs`/privacy: recording is sent to our processor (TonePerfect) for scoring; we don't store the audio; TonePerfect deletes audio after scoring and keeps result up to 24h for retries; we store scores/pitch contour/attempt metadata for progress;
  - Update `lib/language_app_web/controllers/legal_html/privacy.html.heex` (third-party processor, data processed, retention/deletion; check vendor privacy/terms links); update terms if needed; ensure account deletion cascades attempts (FKs `on_delete: :delete_all`) and document deletion.
  - Confirm no audio stored in logs/temp files: controller reads upload bytes to memory and forwards; ensure Plug temp upload file cleaned by Plug (or `File.rm` if needed); don't persist `audio` binary. — recorder disclosure expanded (TonePerfect scoring, no audio storage, 24h result retry retention, stored scores/metadata); `/privacy` adds practice data + processor links (`toneperfect.app/privacy`, `/terms`) + practice recordings/retention/deletion sections; `/terms` adds Pronunciation practice section; controller deletes Plug upload temp file explicitly and test asserts removal; FK cascade user→attempts→syllable results tested; legal page tests added.
- [x] `[liveview]` Error/UX polish across browsers:
  - friendly messages for permission denied / no mic / insecure context / too short / too long / unsupported format / unassessable reasons (`no_speech`, `no_audio`, `too_short`, `different_content`, `incomplete_reading`, `unsupported_phonetic_symbols`), 429/503/timeouts, `assessment_enabled?` false;
  - disabled states/loading spinner/retry; prevent double-submit; revoke Blob URLs; show test-mode banner if `is_test` (dev only). — error copy covers permission/insecure/no-mic/too-short/unsupported formats/429/503/timeouts/unassessable incl. `unsupported_phonetic_symbols`; loading/disabled states + double-submit guard + blob cleanup already in hooks; test-mode banner gated to dev/test; `TONEPERFECT_TEST_OUTCOME` dev/test env pass-through documented for UX rehearsal.
- [x] `[docs]` Update `docs/MANUAL_VERIFICATION.md` (practice flows: mic, recording, word/sentence, chart, errors, reduced motion, mobile), `docs/DEPLOYMENT.md`/`docs/OWNER_TASKS.md` (secret; live key vs test key), maybe `README.md` section pointer. Keep `docs/PITCH_TRAINER_PLAN.md` as reference; note deviations. — added forced-error rehearsal, privacy/consent, test-mode, ops/telemetry/rate-limit checks to MANUAL_VERIFICATION; DEPLOYMENT + OWNER_TASKS document TonePerfect secret/plans/privacy review/word audio/dev contours; PITCH_TRAINER_PLAN as-built deviations note added.

## Acceptance / verification
- `mix compile --warnings-as-errors`; `mix format --check-formatted`; `mix test` (rate-limit, gate, disabled, privacy/log assertions).
- Inspect: no `TONEPERFECT_API_KEY` in repo/log output; `.env` gitignored.
- Manual: forced 402/429/503 via `TonePerfect-Test-Outcome` in dev shows correct UI messages.

## Notes / risks
- RateLimiter is single-node ETS (same as auth); fine for current single-node Fly SQLite MVP; note for horizontal scaling later.
- Vendor terms/privacy must be checked by owner; keep processor link in privacy policy; if legal review blocks TonePerfect, provider behaviour allows switching later.
