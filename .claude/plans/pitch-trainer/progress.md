# Progress: Pitch Trainer — Mini-plan 01 (TonePerfect assessment foundation)

**Plan**: .claude/plans/pitch-trainer/plan.md
**Mini-plan**: .claude/plans/pitch-trainer/mini-plans/01-toneperfect-foundation.md
**Started**: 2026-12-18
**Status**: COMPLETED (mini-plan 01; master plan overall still IN_PROGRESS)

## Session Log

### 2026-12-18 (mini-plan 01)

**Task**: P1-T1 config — `LanguageApp.Practice.Assessment` config, runtime env injection, `.env.example`
**Result**: PASS
**Files**: `config/config.exs`, `config/runtime.exs`, `.env.example`, `config/test.exs`
**Started**: 2026-12-18
**Notes**: Defaults base_url/10s/30s/retry_count 1/retry_delay 250ms/user-agent; runtime injects non-blank `TONEPERFECT_API_KEY` and optional `TONEPERFECT_BASE_URL`; test env uses Fake.

---

**Task**: P1-T2 Assessment behaviour + adapter resolution + result types
**Result**: PASS
**Files**: `lib/language_app/practice/assessment.ex`
**Notes**: `adapter/1` resolves opts → config → `TonePerfect`; result includes provider/request_id/model_version/engine_route/assessable?/reason/warnings/duration_ms/credits/latency_ms/test?/scores/syllables/raw/status.

---

**Task**: P1-T3 TonePerfect adapter (request, errors, retries, normalization)
**Result**: PASS
**Files**: `lib/language_app/practice/assessment/tone_perfect.ex`
**Notes**: Req multipart with `decode_body: false` + Jason; injectable `req_options`/`plug`; retries only on 429/503/504 with same Idempotency-Key; dev/test-only `TonePerfect-Test-Outcome`; error.code → reason taxonomy with status/code/message details; null-tolerant words[]+syllables[] merge and span_ms fallback.

---

**Task**: P1-T4 Assessment.Fake (Agent, fixtures, errors)
**Result**: PASS
**Files**: `lib/language_app/practice/assessment/fake.ex`
**Notes**: Scripted responses (list/2-arity/3-arity/single), calls/reset/set/child_spec; realistic 你好/不是 fixtures with expected/heard tones, span_ms, alternatives, decision bands + `:uncertain`, `:review`, `:unassessable`, generic fallback, `error_fixture/1`.

---

**Task**: P1-T5 Free TonePerfect helpers (capabilities/lint)
**Result**: PASS
**Files**: `lib/language_app/practice/assessment/tone_perfect.ex`
**Notes**: No authorization header; supports base_url/req_options overrides; tagged errors on failure.

---

**Task**: P1-T6 Unit tests
**Result**: PASS
**Files**: `test/language_app/practice/assessment_test.exs`, `test/language_app/practice/assessment/tone_perfect_test.exs`
**Notes**: `mix test test/language_app/practice/assessment_test.exs test/language_app/practice/assessment/tone_perfect_test.exs` → 25 tests, 0 failures. Plug/Req.Test stubs only (no network).

---

**Task**: P1-T7 Test config selects Fake; absent-key safe behavior
**Result**: PASS
**Files**: `config/test.exs`, `lib/language_app/practice/assessment/tone_perfect.ex`
**Notes**: No key → `{:error, {:toneperfect, :not_configured}}` before any request; boot never crashes without key.


---

### 2026-12-18 (mini-plan 02)

**Task**: P2-T1 `Practice.Pinyin`
**Result**: PASS
**Files**: `lib/language_app/practice/pinyin.ex`, `test/language_app/practice/pinyin_test.exs`
**Notes**: Tone-mark ↔ numeric (ü/v/u:, neutral unmarked → 5, mark placement), DP segmentation against Mandarin syllable inventory with erhua (`diǎnr`), `split_syllables/2`, `syllables_from_text_and_pinyin/2` and `citation_tones_from_tokens/1` with strict mismatch/pinyin/offset errors.

---

**Task**: P2-T2 `Practice.Sandhi`
**Result**: PASS
**Files**: `lib/language_app/practice/sandhi.ex`, `test/language_app/practice/sandhi_test.exs`
**Notes**: `surface/3` → `%{syllables, notes}` with accept sets + labels; T3+T3, 3+ chain (left-to-right surface + both groupings accepted), segment boundaries, 不/A-not-A, 一 (T4/non-T4/ordinal/number/final/redup), optional neutral, T2 raising, T4 lowering, variety/context opts.

---

**Task**: P2-T3 `Practice.Policy`
**Result**: PASS
**Files**: `lib/language_app/practice/policy.ex`, `test/language_app/practice/policy_test.exs`
**Notes**: `evaluate/3` → `%{syllables, notes, sandhi_notes, summary}`; fair outcomes (never red for accepted_variant/unclear), overrides, style notes/coach hints, pinyin notes (e.g. `Third-tone sandhi: nǐ hǎo → ní hǎo`), dimension mapping/colour helpers (80/65), worst-dimension tip, null/unassessable tolerance.

---

**Task**: P2-T4 Unit tests
**Result**: PASS
**Files**: `test/language_app/practice/{pinyin_test.exs,sandhi_test.exs,policy_test.exs}`
**Notes**: `mix test test/language_app/practice/pinyin_test.exs test/language_app/practice/sandhi_test.exs test/language_app/practice/policy_test.exs` → 59 tests, 0 failures.


---

### 2026-12-18 (mini-plan 03)

**Task**: P3-T1 Migration `create_practice_tables`
**Result**: PASS
**Files**: `priv/repo/migrations/20261218060047_create_practice_tables.exs`
**Notes**: Created `practice_attempts`, `practice_syllable_results`, `practice_reference_contours` with FKs, JSON text columns, indexes and unique constraints per plan.

---

**Task**: P3-T2 Schemas and changesets
**Result**: PASS
**Files**: `lib/language_app/practice/{attempt,syllable_result,reference_contour}.ex`
**Notes**: `Ecto.JSON` fields; `Attempt.create_changeset`/`finish_changeset`; `SyllableResult.changeset` validates index/outcome/unique constraint; `ReferenceContour.changeset`; ids not cast from external params.

---

**Task**: P3-T3 `LanguageApp.Practice` context
**Result**: PASS
**Files**: `lib/language_app/practice.ex` (+ `Policy` now exposes `citation_pinyin`/`surface_pinyin`)
**Notes**: Words/sentences queries (published non-custom only, HSK filter, limits, preloads), contours get/upsert, `ensure_target_syllables` cached-or-computed via Pinyin/Sandhi, `start_attempt`, transactional `finish_attempt`, user-scoped attempts, `resolve_item_audio` via Storage, `assessment_enabled?`.

---

**Task**: P3-T4 Tests
**Result**: PASS
**Files**: `test/language_app/practice_test.exs`
**Notes**: `mix test test/language_app/practice_test.exs` → 15 tests, 0 failures.


---

### 2026-12-18 (mini-plan 04)

**Task**: P4-T1 Router + microphone permissions policy
**Result**: PASS
**Files**: `lib/language_app_web/router.ex`, `test/language_app_web/seo_test.exs`
**Notes**: `microphone=(self)`, authenticated `POST /practice/assess` + `live /practice` in require_authenticated_user live_session.

---

**Task**: P4-T2 Navigation
**Result**: PASS
**Files**: `lib/language_app_web/components/layouts.ex`
**Notes**: Added `#nav-practice` (`hero-microphone`, `/practice`), active state supported for `:practice`.

---

**Task**: P4-T3 PracticeController
**Result**: PASS
**Files**: `lib/language_app_web/controllers/practice_controller.ex`
**Notes**: Validates upload/content type/size/kind/target; per-user RateLimiter; safe error mapping; returns payload with dev/test-only `test_mode`; no key/internals/audio leaked.

---

**Task**: P4-T4 Practice.assess_word + Concurrency gate
**Result**: PASS
**Files**: `lib/language_app/practice.ex`, `lib/language_app/practice/concurrency.ex`, `lib/language_app/application.ex`, `config/config.exs`
**Notes**: Shared `assess_target/7`, concurrency gate (max 2, fast-fail, monitors), Sandhi+Policy, transactional persistence, telemetry, `result_for_attempt/1` + `chart_payload_for/2`; added practice rate/concurrency config.

---

**Task**: P4-T5 PracticeLive + PracticeComponents
**Result**: PASS
**Files**: `lib/language_app_web/live/practice_live.ex`, `lib/language_app_web/components/practice_components.ex`
**Notes**: Word mode UI with mode tabs, level filters, word card, recorder/context/chart hooks, results (score cards, syllable chips, notes, tip), assessment_ready reload + pitch_chart push, retry/clear.

---

**Task**: P4-T6 JS hooks
**Result**: PASS
**Files**: `assets/js/practice.js`, `assets/js/app.js`
**Notes**: PitchRecorder (mic/mime/upload/errors/blob cleanup/events), minimal PitchChart; registered in LiveSocket. `mix assets.build` passes.

---

**Task**: P4-T7 Tests + manual docs
**Result**: PASS
**Files**: `test/language_app_web/controllers/practice_controller_test.exs`, `test/language_app_web/live/practice_live_test.exs`, `docs/MANUAL_VERIFICATION.md`
**Notes**: 24 targeted tests pass; `mix precommit` → 698 tests, 0 failures (1 excluded); `mix assets.build` passes. Manual Chrome mic/mic-permission steps documented (manual smoke pending human).


---

### 2026-12-18 (mini-plan 05)

**Task**: P5-T1 Sentence context queries + character map/targets
**Result**: PASS
**Files**: `lib/language_app/practice.ex`
**Notes**: `:story_id` filter on `list_practice_sentences/2`; `sentence_character_map/2` (grapheme + token mapping, mismatch error), `sentence_target_syllables/1`; sentence `characters` attachment in payloads with mismatch telemetry warning.

---

**Task**: P5-T2 Sentence controller/context flow
**Result**: PASS
**Files**: `lib/language_app_web/controllers/practice_controller.ex`, `lib/language_app/practice.ex`, `lib/language_app/practice/assessment/fake.ex`
**Notes**: `kind=sentence` accepted; published non-custom sentence validation; `assess_sentence/6` (`connected_speech`, punctuation preserved, no sentence pinyin override); `different_content`/`incomplete_reading` persisted as unassessable with friendly copy; Fake `:sentence_nihao` fixture added.

---

**Task**: P5-T3 LiveView sentence mode + result rendering
**Result**: PASS
**Files**: `lib/language_app_web/live/practice_live.ex`, `lib/language_app_web/components/practice_components.ex`, `assets/js/practice.js`
**Notes**: Sentence card, model audio, 30s recorder context, sentence result score cards (incl. Fluency), token-grouped per-char chips with punctuation plain text, next/prev/item switching, settings-respecting pinyin/English; JS plays sentence model audio.

---

**Task**: P5-T4 Tests + docs
**Result**: PASS
**Files**: `test/language_app/practice_test.exs`, `test/language_app_web/controllers/practice_controller_test.exs`, `test/language_app_web/live/practice_live_test.exs`, `docs/MANUAL_VERIFICATION.md`
**Notes**: Targeted tests (context/controller/liveview) pass; manual sentence-mode check + live-key punctuation/task verification note added.


---

### 2026-12-18 (mini-plan 06)

**Task**: P6-T1 `Practice.ToneTargets`
**Result**: PASS
**Files**: `lib/language_app/practice/tone_targets.ex`, `test/language_app/practice/tone_targets_test.exs`
**Notes**: Surface-tone driven canonical shapes (T1/T2/sandhi-T2/T3 half-third/final rise band/T4/T5), accept-set band widening, y_range [-8,8]; tests cover shapes/fractions/bands/sandhi/accept sets.

---

**Task**: P6-T2 `Practice.ChartPayload` + Practice/LiveView wiring
**Result**: PASS
**Files**: `lib/language_app/practice/chart_payload.ex`, `lib/language_app/practice.ex`, `lib/language_app_web/live/practice_live.ex`, `test/language_app/practice/chart_payload_test.exs`
**Notes**: Spans preserve provider timings, approximate fallback over duration, ToneTargets expected/y_range, reference contour lookup, tone_colors option; LiveView pushes chart payload with settings and clears on navigation/retry.

---

**Task**: P6-T3 Client F0 extractor + recorder integration
**Result**: PASS
**Files**: `assets/js/practice/f0.js`, `assets/js/practice.js`, `scripts/check_f0.mjs`
**Notes**: AudioContext decode/downmix/resample, compact YIN with RMS gate/clarity/octave guard/median smoothing, median-relative semitones clamped ±12, ≤200 points; chunked extraction wired into PitchRecorder with `practice:recording` bridge and fallback status; Node self-check passes.

---

**Task**: P6-T4 PitchChart full SVG + playback sync/seek/a11y/CSS
**Result**: PASS
**Files**: `assets/js/practice.js`, `assets/js/app.js`
**Notes**: Expected bands/lines, actual curve clip-reveal, playhead, active span, end markers/labels, Play recording/model controls, chart/chip seek, play-slice, reduced-motion, fallback message, sr-only table/aria, cleanup; literal Tailwind chart classes verified in built CSS; `mix assets.build` passes.

---

**Task**: P6-T5 Manual verification docs
**Result**: PASS
**Files**: `docs/MANUAL_VERIFICATION.md`
**Notes**: Chart/playback/reduced-motion/fallback/device matrix/serverless self-check steps documented.


---

### 2026-12-18 (mini-plan 07)

**Task**: P7-T1 `Practice.WordAudio`
**Result**: PASS
**Files**: `lib/language_app/practice/word_audio.ex`, `test/language_app/practice/word_audio_test.exs`
**Notes**: Azure TTS REST via Req with SSML/XML escaping, cache-first signed URLs, storage + reference contour upsert, duration estimate/override, safe errors and missing-credential handling; config/env/opts resolution.

---

**Task**: P7-T2 `Practice.ensure_word_audio` + LiveView async loading
**Result**: PASS
**Files**: `lib/language_app/practice.ex`, `lib/language_app_web/live/practice_live.ex`, `assets/js/practice.js`, `config/test.exs`
**Notes**: `Practice.ensure_word_audio/2`, timeout-safe async `handle_async` loading state, hides Listen on failure, cached immediate URL, playback speed support; auto-generation disabled in test config.

---

**Task**: P7-T3 Oban worker + mix task
**Result**: PASS
**Files**: `lib/language_app/practice/workers/prepare_word_audio.ex`, `lib/mix/tasks/practice.prepare_words.ex`, `test/mix/tasks/practice_tasks_test.exs`
**Notes**: `:audio` queue worker with uniqueness/cancel semantics and `mix practice.prepare_words` enqueue/sync modes.

---

**Task**: P7-T4 Optional reference contour tooling + chart line
**Result**: PASS
**Files**: `scripts/pitch_reference.py`, `lib/mix/tasks/practice.contours.ex`, `scripts/README_PITCH_REFERENCE.md`, `assets/js/practice.js`
**Notes**: Dev-only librosa.pyin script (py_compile verified), dev-only `mix practice.contours`, reference path drawn dotted violet in chart when present; docs updated.

---

**Task**: P7-T5 Manual verification docs
**Result**: PASS
**Files**: `docs/MANUAL_VERIFICATION.md`, `scripts/README_AZURE_TTS.md`
**Notes**: Word Listen async/cache/failure, Azure env and reference contour steps documented.


---

### 2026-12-18 (mini-plan 08)

**Task**: P8-T1 Concurrency + limits
**Result**: PASS
**Files**: `lib/language_app/practice/concurrency.ex`, `test/language_app/practice/concurrency_test.exs`, controller/context tests
**Notes**: Verified gate unit behavior/monitors; rate limit 429/retry info; persisted credits + metrics/budget docs.

---

**Task**: P8-T2 Feature availability/config + secret filtering
**Result**: PASS
**Files**: `config/config.exs`, `lib/language_app/practice.ex`, `config/runtime.exs`, `.env.example`, `test/language_app/config_test.exs`
**Notes**: Filtered authorization/TonePerfect key names; disabled/absent-key behavior retained and tested; docs for Fly secret.

---

**Task**: P8-T3 Telemetry/logging
**Result**: PASS
**Files**: `lib/language_app/practice.ex`, `lib/language_app_web/telemetry.ex`, `test/language_app/practice_test.exs`, `test/language_app_web/controllers/practice_controller_test.exs`
**Notes**: Error logs warn/error 402/429/5xx/timeouts with attempt/request ids only; error telemetry event; practice metrics; tests assert no key/audio/raw payload.

---

**Task**: P8-T4 Privacy/terms/consent + audio cleanup
**Result**: PASS
**Files**: `lib/language_app_web/components/practice_components.ex`, `lib/language_app_web/controllers/practice_controller.ex`, `lib/language_app_web/controllers/legal_html/{privacy,terms}.html.heex`, `test/language_app/practice_test.exs`, `test/language_app_web/controllers/terms_controller_test.exs`, `test/language_app_web/controllers/practice_controller_test.exs`
**Notes**: Recorder disclosure, legal processor/retention/deletion copy + links, temp upload delete assertion, user-delete cascade test.

---

**Task**: P8-T5 Error/UX polish + docs
**Result**: PASS
**Files**: `lib/language_app/practice/policy.ex`, `lib/language_app_web/components/practice_components.ex`, `docs/{DEPLOYMENT,OWNER_TASKS,MANUAL_VERIFICATION,PITCH_TRAINER_PLAN}.md`
**Notes**: `unsupported_phonetic_symbols` copy; dev/test-only test banner; TONEPERFECT_TEST_OUTCOME rehearsal env; deployment/owner/manual/ops docs updated.


---

### 2026-12-18 22:09 (mini-plan 09)

**Task**: P9-T1 Obtain owner live key + confirm capabilities
**Result**: BLOCKED
**Files**: `.claude/plans/pitch-trainer/mini-plans/09-live-key-validation.md`, `.claude/plans/pitch-trainer/progress.md`, `.claude/plans/pitch-trainer/scratchpad.md`
**Started**: 2026-12-18 22:09
**Notes**: Checked environment and repo: no `TONEPERFECT_API_KEY` (and no `.env` file) is available; only `tp_test_…` keys return a fixed fixture and cannot validate real scoring/sandhi/latency/false alarms. Mini-plan 09 is the live-key quality gate and remains blocked at P9-T1. No application code changed in this session; all prior mini-plans 01–08 are implemented and the suite was last green at 740 tests, 0 failures (1 excluded). Once unblocked: P9-T2 `mix practice.validate` harness/report, P9-T3 policy tuning from real fixtures, P9-T4 F0/chart device validation (incl. offline librosa comparison), P9-T5 launch/provider/cost decision, P9-T6 release checklist + rollback flag (`PRACTICE_ENABLED=false`/missing key). P9-T2/P9-T6 tooling can be built first with `--skip-blockers` if desired.


### 2026-12-18 (mini-plan 09 — test-key smoke)

**Task**: P9-T1 capabilities + request-path smoke with test key
**Result**: PARTIAL (live-key validation still BLOCKED)
**Files**: `.env` (untracked, key configured), `.claude/plans/pitch-trainer/validation-report.md`, `.claude/plans/pitch-trainer/mini-plans/09-live-key-validation.md`, `.claude/plans/pitch-trainer/progress.md`, `.claude/plans/pitch-trainer/scratchpad.md`
**Notes**: Verified `.env` is git-ignored and runtime loads `TONEPERFECT_API_KEY` (test key; value not logged/committed). `GET /v1/capabilities`: zh-CN available/experimental, dimensions pronunciation/initial/final/tone/fluency, tasks general/connected_speech/isolated_word, 120s/8MB/60 per min/2 concurrent/15s per credit, service model `oob-serving-rc8`, engines eu/jkz up. Test-key `/v1/assess` smoke on synthetic WAV + `你好`/`isolated_word`: `{:ok, test?: true, credits: 0, latency_ms: 833, model_version: "test-fixture-v1+scoremap-5", scores: %{overall: 74, tone: 76, ...}, warning: fixed fixture}`, 2 syllables with null pinyin/expected/heard; `TonePerfect-Test-Outcome: insufficient_credits` → 402 `:insufficient_credits`. Test key does not score audio; live-key validation remains blocked.


### 2026-12-18 (mini-plan 09 — live validation run)

**Task**: P9-T1 live key + capabilities
**Result**: PASS
**Files**: `.env` (untracked live key), `.claude/plans/pitch-trainer/mini-plans/09-live-key-validation.md`, `.claude/plans/pitch-trainer/progress.md`
**Notes**: Live key configured in untracked `.env` (value never written to docs/logs; git-ignored). Capabilities confirmed zh-CN experimental/limits/service model oob-serving-rc8/engines up.

---

**Task**: P9-T2 validation harness + live matrix/report
**Result**: PASS (TTS/seed audio; native/learner human clips pending)
**Files**: `lib/mix/tasks/practice.validate.ex`, `test/mix/tasks/practice_validate_test.exs`, `docs/PITCH_TRAINER_VALIDATION.md`, `.claude/plans/pitch-trainer/validation-results.json`, `validation-postfix-results.json`
**Notes**: 46 live entries: 44 ok, 2 errors, 2 unassessable, 42 credits; latency p50 2004ms/p95 5539ms/max 12615ms; false alarms 0/38 correct TTS clips; wrong-tone controls 3 wrong/1 unclear/1 missed; alignment all sentences 100%; formats mp3/webm/m4a accepted; short/silent/different_content handled (free credits). Report includes findings/decisions/limitations.

---

**Task**: P9-T3 policy tuning from live findings
**Result**: PASS
**Files**: `lib/language_app/practice/{pinyin,sandhi,policy,practice}.ex`, `lib/mix/tasks/practice.validate.ex`, tests
**Notes**: Erhua pinyin guard fixed 422 on 一点儿; punctuation phrase segments + content citation tones fixed T3 cross-comma and 一/不 notes; erhua 儿 accepts [2,5]; exact/style-note refinement; unit tests added. Post-fix live spot checks: word_yidianr, sentence_nihao_yiqi, word_nihao_wav (3 credits) + erhua rerun (1 credit) all green. Total live spend 46 credits (4 free credits remain).

---

**Task**: P9-T4 F0/chart real-device validation
**Result**: BLOCKED
**Files**: docs/MANUAL_VERIFICATION.md, scripts/check_f0.mjs
**Notes**: Synthetic f0 self-check passes; real browser/mic/devices (Chrome desktop, Android Chrome, iOS Safari), playback sync ±100ms, click-to-seek, reduced-motion, missing-pitch fallback, Bluetooth/phone mic, and offline librosa.pyin comparison (librosa install unavailable/timed out in this env) require owner/manual session.

---

**Task**: P9-T5 decisions + P9-T6 config/docs/release checklist
**Result**: PASS
**Files**: `config/config.exs`, `config/runtime.exs`, `.env.example`, `docs/{PITCH_TRAINER_VALIDATION,DEPLOYMENT,OWNER_TASKS,MANUAL_VERIFICATION}.md`, tests
**Notes**: Decisions recorded (keep TonePerfect primary, lazy word audio + optional Oban, Starter $10/2,500 credits, 46 credits used); `PRACTICE_ENABLED=false` rollback flag implemented/tested; privacy links verified 200; launch checklist added; owner sign-off/manual matrix still pending.
