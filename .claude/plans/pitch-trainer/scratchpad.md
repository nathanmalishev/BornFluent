# Scratchpad — pitch-trainer

**Feature:** TonePerfect-backed pitch trainer — word practice, sentence practice, expected-vs-actual tone visualization, sandhi-aware grading.
**Depth:** deep (multi-domain: Ecto, LiveView, JS audio/F0, Oban, external API, privacy).
**Source docs:** `docs/PITCH_TRAINER_RESEARCH.md`, `docs/PITCH_TRAINER_PLAN.md`.

## Concern tracks (selected)

- [x] T1 — TonePerfect API contract, test key behaviour, limits, credits, errors, sandhi support, **no F0/pitch data** → `research/01-toneperfect-api.md`
- [x] T2 — Sandhi / pinyin / grading policy requirements (T3+T3, 3+ chains, 一/不, half-third, neutral, accept sets) → `research/02-sandhi-grading.md`
- [x] T3 — Repo surface: contexts, schemas, router/auth, live layouts/nav, hooks/JS build, storage, Oban, rate limiter, Ecto.JSON, Docker/Python availability, Req multipart → `research/03-repo-surface.md`
- [x] T4 — Tone visualization/F0 feasibility: client-side extraction, normalization, chart sync/accessibility, browser/audio constraints → `research/04-visualization-f0.md`
- [x] T5 — Testing & verification conventions: `mix precommit` alias, ConnCase auth helpers, Fake adapter pattern, LiveView/manual verification docs → `research/05-testing-verification.md`

## Decisions & dead-ends

- Provider: **TonePerfect** as primary, behind `Practice.Assessment` behaviour. SpeechSuper/iFlytek remain future fallbacks (not in this plan).
- Test key (`tp_test_…`) returns a **fixed fixture** (`"test": true`, null expected/heard in phone rows), never scores audio. Use it for request-path wiring + `TonePerfect-Test-Outcome` error rehearsal only. Live-key validation is a separate gated phase.
- **TonePerfect returns no pitch/F0 contour** (verified via OpenAPI: zero pitch/contour/f0 fields). Visualization = our own client-side F0 extraction + canonical target bands (v1); precomputed reference-model contours are optional Phase 3.
- **Sandhi layer stays ours** even though TonePerfect accepts T3+T3 and 不+4: TonePerfect deliberately does not apply 一; 3+ T3 chains undocumented; policy feedback/copy and pre-call targets need our rules.
- **Scoring server-side, key server-side.** Browser POSTs multipart audio + item kind/id to `POST /practice/assess`; server fetches reference text from DB (never trusts client text), calls TonePerfect via `Req`, applies sandhi/policy, persists derived result, returns normalized JSON.
- **Audio is not stored server-side** in v1; browser keeps a Blob URL for replay/charting. TonePerfect vendor docs: audio deleted after scoring, results kept 24h for idempotency.
- **SQLite** DB; JSON columns use `LanguageApp.Ecto.JSON` (existing pattern from `dictionary_entries.definitions`). Use `mix ecto.gen.migration`.
- **Production runner image has no Python.** Do not rely on Python at request time. Word model audio generated via **Azure TTS REST from Elixir (`Req`)** and cached in object storage; offline reference-contour script is dev-only (`librosa`), not a runtime dependency.
- **JS tooling:** no `assets/package.json`; esbuild bundles `assets/js/app.js` with `NODE_PATH` from deps; vendor JS under `assets/vendor/` imported by relative path. Use **external hooks** in `assets/js/` (registered in `LiveSocket` `hooks: {...colocatedHooks, ...}`) for recorder/chart because of vendored pitch module + complex lifecycle; colocated hooks remain the default for simple markup (existing `.ReaderAudio` pattern).
- **F0 approach (v1):** browser `AudioContext.decodeAudioData` on recorded Blob + vendored **pitchy 4.1.0 (MIT)** or a compact YIN/autocorrelation module → normalized semitones relative to median F0. Target bands from our surface tones; chart hook draws SVG and animates a clip/playhead synced to `audio.currentTime`.
- **Req 0.7.5** multipart form option is `form_multipart: [audio: {binary, filename: "x.webm", content_type: "audio/webm"}, text: "...", language: "zh-CN", task: "isolated_word"]` (verified in Req docs/source). Use `Idempotency-Key` UUID; retry same key only.
- **Mic permission:** `router.ex` currently sets `permissions-policy: camera=(), microphone=(), geolocation=()` → must become `microphone=(self)` (or remove the microphone restriction) before `getUserMedia` can work in supported browsers.
- **Rate limiting:** reuse `LanguageApp.RateLimiter` (ETS fixed-window, single-node) with per-user key; add a small global concurrency gate (TonePerfect limit = 2 concurrent per account).
- **TonePerfect `zh-CN` status is `experimental`** in `/v1/capabilities`; plan keeps provider behind a behaviour and includes a live-key validation phase.
- Dead ends: (a) grading with Azure PA alone — no heard tone/separate tone score; (b) own trained classifier — rejected for MVP per research; (c) storing raw recordings server-side — deferred/privacy; (d) Python F0 sidecar at runtime — rejected for v1 (client-side, no new infra); (e) `TonePerfect-Test-Outcome` fixture as real UI data — test fixture lacks expected/heard, use `Fake` adapter with realistic fixture for UI dev.

## Open questions (carry into plan)

1. Live-key behaviour on hard cases (你好 accepted? 一 flagged? 3+ T3 chains? neutral? half-third? task effect?).
2. Client F0 quality on phone mics; Pitchy vs own YIN; fallback if unusable.
3. iOS Safari MediaRecorder MIME (`audio/mp4`) and AudioContext decode; browser matrix.
4. Privacy/DPA details of TonePerfect and whether we need a data-processing reference in our policy.
5. Word audio generation cost/voice choice + whether to pre-generate HSK 1–3 via Oban or lazy.
6. Whether `explain_tone_error` (free MCP tool) is useful vs our templated tips (optional).

## Evidence files

- `research/01-toneperfect-api.md`
- `research/02-sandhi-grading.md`
- `research/03-repo-surface.md`
- `research/04-visualization-f0.md`
- `research/05-testing-verification.md`


### [22:09] HANDOFF: mini-plan 09 (live-key validation)

Status: 0/6 tasks completed; BLOCKED at P9-T1. Mini-plans 01–08 are implemented; last verification `mix precommit` passed with 740 tests (1 excluded).

Blocker: live TonePerfect key (`TONEPERFECT_API_KEY=tp_live_…`) is not present in the environment or untracked `.env` (there is no `.env`). Test keys (`tp_test_…`) return a fixed fixture and cannot validate real scoring/sandhi/latency/false alarms. Also needs owner-recorded validation clips (native/learner, hard cases, formats), browser real-mic checks, and owner privacy/terms sign-off.

Next: P9-T1 — owner obtains live key (50 free credits, no card), sets it in untracked `.env` (and Fly secret for prod), confirms `GET /v1/capabilities` lists `zh-CN` (status/limits). Then:
- P9-T2 `mix practice.validate` (or `scripts/practice_validate.exs`) harness + `docs/PITCH_TRAINER_VALIDATION.md` report (hard cases, 一/不, 3+ T3 chains, neutral, task/pinyin effects, alignment, latency p50/p95, credits, different_content/incomplete_reading, model_version/engine_route).
- P9-T3 tune `Practice.Sandhi`/`Policy` from real fixtures + unit tests; document limitations.
- P9-T4 F0/chart validation across Chrome desktop/Android/iOS Safari vs offline librosa.pyin on 5 clips (MAE/voiced agreement), sync ±100 ms, seek, empty-pitch fallback.
- P9-T5 record provider/launch/cost decisions.
- P9-T6 release checklist + rollback flag (`PRACTICE_ENABLED=false`/missing key disables), docs update.

Key decisions carried from prior sessions:
- Assessment boundary `Practice.Assessment` with `TonePerfect` + `Fake`; concurrency gate max 2 fast-fail, rate limit 30/10 min; word audio Azure REST; inline YIN F0; optional reference contours dev-only.
- If `--skip-blockers` is used before the live key arrives, P9-T2 validation harness and P9-T6 release/rollback tooling can be implemented with injected stub plug tests, but no live report can be produced until P9-T1 is unblocked.

### [22:10] UPDATE: mini-plan 09 test-key smoke (still blocked for live scoring)

Test key (`tp_test_…`) is now in untracked `.env` (git-ignored; value never logged/committed). Runtime config loads it (`Assessment.config()[:api_key]` present). Test-key smoke results are in `.claude/plans/pitch-trainer/validation-report.md`:
- `GET /v1/capabilities`: zh-CN available/experimental; dimensions pronunciation, initial, final, tone, fluency; tasks general, connected_speech, isolated_word; limits 120 s / 8 MB / 60 req/min / 2 concurrent / 15 s per credit; service model `oob-serving-rc8`; engines eu/jkz up.
- `/v1/assess` with test key + synthetic WAV/`你好`/`isolated_word`: `test?: true`, `credits: 0`, latency 833 ms, `model_version: "test-fixture-v1+scoremap-5"`, fixture scores overall 74/tone 76, 2 syllables with null pinyin/expected/heard (warning says fixed fixture, no audio scored).
- `TonePerfect-Test-Outcome: insufficient_credits` → `{:error, {:toneperfect, :insufficient_credits, %{status: 402, ...}}}`.
Remaining blocker: a **live key** (`tp_live_…`) + validation recordings + browser/privacy sign-off for real scoring/sandhi/latency/false-alarm/F0 validation, policy tuning, launch decision, and release checklist/rollback flag. Test-key smoke does not satisfy the live-key quality gate.

### [22:15] UPDATE: mini-plan 09 live validation executed (T4 manual/device blocked)

Live key (`tp_live_…`) is in untracked `.env` (never logged/committed). Full live matrix run via new `mix practice.validate` and recorded in `docs/PITCH_TRAINER_VALIDATION.md` (+ `validation-results.json`, `validation-postfix-results.json`): 46 entries, 44 ok, 2 errors, 2 unassessable, **42 credits** (plus 4 post-tuning spot checks = 46 of 50 free credits used, 4 remain); p50 2004ms, p95 5539ms, max 12615ms; false alarms 0/38 on TTS/seed correct audio; wrong-tone controls 3 wrong/1 unclear/1 missed T1→T2; all sentence token alignments ok; `zh-CN` experimental, model `mandarin-human-v2-85741cdf3967-fbf73d85ee88(+scoremap-5)`, engine route primary.
Live-driven fixes applied: skip pinyin override when numeric syllables ≠ Hanzi count (fixed 422 on 一点儿), punctuation phrase breaks + content citation tones for sentence surface/notes (`Sandhi.phrase_segments`, Policy `sandhi_group`), erhua 儿 accepts [2,5], Policy exact/style-note refinement; unit tests added; `PRACTICE_ENABLED=false` rollback flag implemented/tested.
Remaining blocker: P9-T4 real-device/browser F0/chart matrix + native/learner human recordings + offline librosa.pyin comparison + owner privacy/terms/launch sign-off. 4 free live credits remain.
