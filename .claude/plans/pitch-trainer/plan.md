# Master Plan — Pitch Trainer (TonePerfect, word + sentence practice, tone visualization)

**Status:** planned (not started) · **Date:** 2026-12-18
**Source design docs:** `docs/PITCH_TRAINER_RESEARCH.md`, `docs/PITCH_TRAINER_PLAN.md`
**Plan workspace:** `.claude/plans/pitch-trainer/` (scratchpad + `research/` + `mini-plans/`)

## 1. Goal & success criteria

Add an authenticated **Practice** feature to BornFluent:

1. **Word practice** — learner sees an HSK word, hears model audio, records themselves, gets segmental + tone feedback per syllable.
2. **Sentence practice** — learner reads a sentence from our stories, records, gets per-character feedback + fluency.
3. **Tone visualization** — expected tone target band/line per syllable overlaid with the learner's actual F0 curve, animated in sync with playback of their recording, with per-syllable "expected tone → heard tone" end markers.
4. **Sandhi-aware grading** — correct realizations of 你好 → ní hǎo, 不是 → bú shì, 一/不 sandhi, 3+ third-tone chains, half-third, neutral tone are never shown as errors.
5. **TonePerfect API** as the scoring provider (test key now; live-key validation phase before launch), with no model training, no audio stored server-side, and no Python at request time.

**Definition of done for v1:**
- Word + sentence practice work end-to-end with a clean server-rendered result (started by recording; assessment via backend proxy; persisted attempt/syllables).
- Tone chart shows expected vs actual contour, playback-synced, with syllable highlight + endpoint markers; graceful text-only fallback when pitch cannot be detected.
- Sandhi/policy tests cover documented hard cases; no red marks on accepted sandhi variants/uncertain; unassessable never shown as 0.
- Rate limits/concurrency/cost/privacy handled; test-key and error-rehearsal flows verified; live-key validation report completed before launch.
- `mix precommit` passes; manual verification updated.

**Non-goals for this plan (deferred):**
- Real-time live pitch while speaking (AudioWorklet) — phase 2. Live phase 2. Own trained tone model. SpeechSuper/iFlytek provider integration. Native-recording library. Precomputed reference-model contours are optional (mini-plan 07), not required for v1. Taiwanese/erhua/child-specific policy beyond tolerant acceptance. Unscripted/conversation grading. Account-level vocab progress integration/drill queue (later).

## 2. Key decisions (from research)

| Decision | Choice | Rationale / evidence |
|---|---|---|
| Scoring provider | **TonePerfect** behind `Practice.Assessment` behaviour; `Fake` for tests | Per-syllable initial/final/tone, expected/heard, span_ms, sandhi for 3+3 and 不; $10/mo 2,500 credits; 50 free credits |
| Pitch/F0 source | **Our own client-side F0** (vendored pitchy 4.1.0 MIT or YIN) + canonical expected bands (v1); optional precomputed reference contours | TonePerfect has **no** F0/pitch/contour/SVG fields (verified OpenAPI) |
| Sandhi | **Our Elixir layer** (Pinyin + Sandhi + Policy) | TonePerfect deliberately doesn't apply 一; 3+ chains undocumented; we need surface targets, accept-sets, fair copy |
| Assessment location | **Server-side** `POST /practice/assess`, key never in browser; reference text fetched from DB by `kind`+`target_id` | Security/cost control; `TonePerfect` CORS/test-key rules |
| Audio handling | Not stored server-side v1; browser Blob URL for replay/chart; TonePerfect deletes audio after scoring | Privacy; vendor docs; no new storage flow |
| DB | SQLite tables `practice_attempts`, `practice_syllable_results`, `practice_reference_contours`; JSON via `LanguageApp.Ecto.JSON`; `mix ecto.gen.migration` | Existing patterns |
| JS hooks | **External hooks** in `assets/js/practice.js` registered in `LiveSocket` (recorder + chart), vendored pitchy in `assets/vendor/pitchy.js`; isolated SVG chart | No package.json; existing esbuild/vendor conventions; complex lifecycle; `.ReaderAudio` colocated hook pattern as reference |
| Microphone | Change router `permissions-policy` to `microphone=(self)` | Currently `microphone=()` blocks `getUserMedia` |
| Word model audio | `WordAudio` via **Azure TTS REST with `Req`** cached in Storage (no Python runtime); lazy + optional Oban pre-generation | Production runner image has no Python (verified Dockerfile); existing Speech.Azure/Python is dev-only |
| Rate/concurrency | `RateLimiter` per user + new small concurrency gate (max 2 TonePerfect concurrent) | Vendor: 60 req/min, 2 concurrent/account |
| Test key | Use `tp_test_…` for wiring + `TonePerfect-Test-Outcome` errors; never commit; live key for validation | Test key returns fixed fixture, null expected/heard, no scoring |

## 3. Mini-plans (index)

Each mini-plan is independently executable in order (parallel where noted). Detailed checkboxes live in the linked files.

| # | Mini-plan | Scope | Depends on | Est. |
|---|---|---|---|---|
| 01 | [`mini-plans/01-toneperfect-foundation.md`](mini-plans/01-toneperfect-foundation.md) `[config][elixir]` | TonePerfect adapter/behaviour/Fake, config, retries/errors, normalisation, tests | — | 2–3 d |
| 02 | [`mini-plans/02-sandhi-policy.md`](mini-plans/02-sandhi-policy.md) `[elixir]` | `Practice.Pinyin`, `Practice.Sandhi`, `Practice.Policy` + unit tests | 01 (result shape) | 3–4 d |
| 03 | [`mini-plans/03-data-model-context.md`](mini-plans/03-data-model-context.md) `[ecto][elixir]` | Migration/schemas, `Practice` context (words/sentences/attempts/contours), tests | 01, 02 | 2–3 d |
| 04 | [`mini-plans/04-word-practice-flow.md`](mini-plans/04-word-practice-flow.md) `[liveview][js][config]` | Router/nav/mic policy, controller endpoint, word LiveView, recorder hook, result components, tests | 01–03 | 4–6 d |
| 05 | [`mini-plans/05-sentence-practice-flow.md`](mini-plans/05-sentence-practice-flow.md) `[liveview][elixir]` | Sentence selection/audio, `connected_speech`, char/token mapping, sentence result UI, tests | 04 | 2–3 d |
| 06 | [`mini-plans/06-tone-visualization.md`](mini-plans/06-tone-visualization.md) `[elixir][js]` | `ToneTargets`/`ChartPayload`, client F0 module, SVG chart hook, playback sync, accessibility, manual checks | 04, 05 (optional) | 4–6 d |
| 07 | [`mini-plans/07-word-audio-reference-contours.md`](mini-plans/07-word-audio-reference-contours.md) `[elixir][oban][python]` | Word audio via Azure REST/cache + optional Oban pre-gen; optional dev-only reference contour script | 03, 04 | 2–3 d |
| 08 | [`mini-plans/08-ops-privacy-telemetry.md`](mini-plans/08-ops-privacy-telemetry.md) `[elixir][liveview][docs]` | Concurrency/rate limits/config/feature flag, telemetry, privacy/terms/consent, deployment docs, error polish | 04, 05 | 2–3 d |
| 09 | [`mini-plans/09-live-key-validation.md`](mini-plans/09-live-key-validation.md) `[elixir][config]` | Live-key validation matrix (sandhi/一/3+T3/neutral/format/latency/false alarms), F0/device validation, tuning, launch checklist | 01–08 + live key | 2–3 d |

**Split decision:** one master plan + 9 mini-plans (rather than 9 separate plans) because they share one provider behaviour, one result shape, one LiveView page, and one delivery goal. Mini-plans 07 can run in parallel with 05/06 after 03/04; 01/02 can overlap once the result shape is agreed.

## 4. Breadboard (from evidence)

```
User (LiveView /practice)
  ├─ mode Words | Sentences, level filter
  ├─ item card: hanzi/pinyin/definitions(or English) + model audio
  │    model audio: sentences = Storage.signed_get_url(sentence.audio_url)
  │                 words = Practice.WordAudio.ensure_audio (Azure REST → Storage cache)
  ├─ PracticeRecorder (external hook, id="practice-recorder", phx-update="ignore")
  │    getUserMedia → MediaRecorder(webm|ogg|mp4) → FormData(audio, kind, target_id)
  │    POST /practice/assess (x-csrf-token)
  │    ← JSON {attempt_id, assessable, scores, syllables, sandhi_notes, ...}
  │    Blob URL kept in hook; F0 extracted client-side (pitchy/YIN) → CustomEvent "practice:recording"
  │    pushEvent("assessment_ready", {attempt_id})
  └─ PracticeChart (external hook, id="practice-chart", phx-update="ignore")
       receives LiveView push_event("pitch_chart", {spans, expected, reference?})
       receives actual contour + blobUrl; SVG expected band vs actual curve
       Play button → audio.currentTime + rAF → reveal curve, playhead, syllable highlight, end markers
       click syllable chip/chart → seek to span

POST /practice/assess (PracticeController, auth browser pipeline)
  validate params/audio/target (DB fetch: word=DictionaryEntry, sentence=published Sentence)
  RateLimiter.hit({:practice_assess, user_id}) → 429
  Practice.Concurrency gate (max 2) → busy
  Practice.assess(user, kind, target, audio, filename, content_type):
    start_attempt (idempotency UUID) → Assessment.TonePerfect.assess (Req form_multipart, timeout, retry same key)
    → normalized result (syllables, scores, spans, decisions)
    → Policy.evaluate (Sandhi surface/accept_sets + TonePerfect expected/heard/decision)
    → finish_attempt (attempt + syllable_results in transaction)
    → JSON payload

PracticeLive
  mount: auth scope, settings (ReaderLive pattern), items (Practice.list_practice_words/sentences),
         current_item, model_audio_url, result nil, chart_payload nil
  events: select_mode/select_level/select_item/prev_item/next_item/assessment_ready/retry
  assessment_ready → load attempt + syllables → assign result →
     push_event("pitch_chart", Practice.ChartPayload.build(attempt, syllables, reference_contour))
  template: <Layouts.app flash current_scope> (AGENTS); result components with stable IDs
            (#practice-result, #practice-syllable-N); nav link #nav-practice

DB: practice_attempts (user, kind, target ids, text, provider, model_version, engine_route,
      idempotency_key, is_test, assessable, reason, scores JSON, raw_result JSON, actual_contour JSON,
      duration_ms, credits, latency_ms)
    practice_syllable_results (attempt_id, index, hanzi, citation/surface pinyin, expected/heard tone,
      accept_set JSON, rule_fired, tone/initial/final scores+decisions, alternatives JSON,
      policy_outcome, start_ms, end_ms)
    practice_reference_contours (target_kind, target_key, text, pinyin_numeric, voice,
      audio_storage_key, duration_ms, syllables JSON, contour JSON)
```

Environment/side dependencies: `TONEPERFECT_API_KEY` (runtime env/Fly secret; absent-safe), `AZURE_SPEECH_KEY`/`AZURE_SPEECH_REGION` (word audio), Storage local/R2, Oban `:audio` queue (optional pre-gen), existing `RateLimiter`, existing `Layouts`/`Settings`/`ReaderHelpers`.

## 5. Master task list (phases)

Tags: `[config] [elixir] [ecto] [liveview] [js] [oban] [python] [docs] [legal]`. Follow the detailed checkboxes in each mini-plan; the phase gates below are the delivery checkpoints.

### Phase 0 — Foundations
- [ ] Complete **mini-plan 01** (TonePerfect behaviour/adapter/Fake/config/tests).
- [ ] Complete **mini-plan 02** (Pinyin/Sandhi/Policy + unit tests).
- [ ] Confirm `TONEPERFECT_API_KEY` placeholder added to `.env.example`; test key kept only in local `.env` (never committed).

### Phase 1 — Persistence & API surface
- [ ] Complete **mini-plan 03** (migration + schemas + `Practice` context + tests).
- [ ] `[config]` Router changes: `permissions-policy` microphone=(self); authenticated `POST /practice/assess` route; `/practice` live route (see 04).
- [ ] `[elixir]` `POST /practice/assess` controller + word/sentence target validation + rate-limit/concurrency hooks (mini-plan 04; sentence branch in 05).

### Phase 2 — Word practice (first vertical slice)
- [ ] Complete **mini-plan 04** (LiveView, recorder hook, result components, nav link, tests, manual mic smoke).
- [ ] `[js]` Ensure `mix assets.build` succeeds with hooks registered in `app.js`; test in Chrome desktop.
- [ ] `[liveview]` Verify no red for accepted sandhi / uncertain; unassessable never 0; all key DOM ids present for tests.

### Phase 3 — Sentence practice
- [ ] Complete **mini-plan 05** (sentence context/queries, sentence mode UI, char/token mapping, different_content/incomplete_reading handling, tests).

### Phase 4 — Tone visualization
- [ ] Complete **mini-plan 06** (`ToneTargets`, `ChartPayload`, `assets/js/practice/f0.js` + vendored pitchy, `PitchChart` SVG hook, playback sync/seek/reduced-motion/accessibility, manual checks).
- [ ] `[js]` Verify F0 fallback path (decode/pitch failure → text-only result still works) and Blob URL cleanup on retry/destroy.

### Phase 5 — Assets, ops & polish
- [ ] Complete **mini-plan 07** (word audio via Azure REST/cache + optional Oban pre-gen; optional dev-only reference contours; tests).
- [ ] Complete **mini-plan 08** (concurrency gate, rate limits, feature flag/config, telemetry, privacy/terms/consent, deployment docs, error polish).

### Phase 6 — Validation gate (pre-launch)
- [ ] Obtain live key and complete **mini-plan 09** (validation matrix, F0/device checks, policy tuning, report, launch checklist).
- [ ] `[elixir]` Final verification: `mix precommit` (compile --warnings-as-errors, format, test) and `mix assets.build`; update `docs/MANUAL_VERIFICATION.md`; review `git diff` for secrets/audio storage.

## 6. Verification commands

- Per task/phase: `mix compile --warnings-as-errors`, `mix format --check-formatted`, targeted `mix test test/...`.
- JS/assets changes: `mix assets.build`.
- Final: `mix precommit` (this is the project alias: compile --warnings-as-errors, deps.unlock --unused, format, test). **Note:** Credo is not currently a dependency/alias in this repo; do not require `mix credo` unless it is added separately.
- Manual/browser (cannot be automated in LiveView tests): `docs/MANUAL_VERIFICATION.md` steps — recording permission, MIME per browser, playback-synced chart, seek, reduced motion, error rehearsal via `TonePerfect-Test-Outcome`.

## 7. Risks & self-check (deep)

### Risks / unresolved items
| Risk | Mitigation / next step |
|---|---|
| Live-key scoring unknown (test key fixture only; zh-CN marked experimental) | Mini-plan 09 validation gate; keep provider behind behaviour; fallback providers researched (`docs/PITCH_TRAINER_RESEARCH.md`) |
| TonePerfect doesn't handle 一 / 3+ T3 chains / half-third as policy expects | Our `Sandhi`/`Policy` overrides + live-key test matrix; accept-sets; document limitations |
| Client F0 inaccurate on phone mics/noisy rooms; pitchy vs YIN | Fallback text-only; compare with `librosa.pyin`; tune; swap to server-side F0 later if needed (phase 2) |
| iOS Safari MediaRecorder/AudioContext differences | Detect MIME (`audio/mp4`), server validates/forwards; manual device matrix in 09; TonePerfect accepts M4A |
| False positives on native/correct audio (category's #1 failure) | `decision`-driven UI, accept-sets, abstain/unclear, native validation clips; never gate progression |
| Rate limits/timeouts (60/min, 2 concurrent, 26s proxy, p90 2.2s) | Per-user rate limit + concurrency gate; retry same idempotency key; loading state; friendly 503/429 |
| Privacy/third-party audio processing; vendor terms | No audio storage; consent copy + privacy policy; owner legal check; account deletion cascades attempts |
| Cost at scale (credits; 15s/credit; free 50) | Persist credits; budget alert; caps; provider abstraction for SpeechSuper/iFlytek later |
| Production has no Python | Word audio via Azure REST from Elixir; reference contour script dev-only; client-side F0 |
| No live key available before implementation | Build/test everything with `Fake`/test key; 09 is a hard gate before launch; feature flag disables when no key |

### Self-check questions (deep)
1. **What could make this fail that we haven't verified?** Real TonePerfect behaviour on our hard cases/learner audio; client F0 accuracy on real phone mics; Safari MediaRecorder/CORS details; vendor terms/privacy; whether canonical bands feel pedagogically useful vs natural reference contours. All are explicitly gated/fallback-ed in mini-plans 06/09 and keep provider/UI boundaries swappable.
2. **What are we assuming that isn't proven?** That `surface`/accept-set policy matches TonePerfect's decisions without excessive overrides; that `Practice.Pinyin` splitting covers HSK content polyphones; that 1–2s vendor latency from our Fly region holds; that canonical target shapes (T1–T4/neutral) are reasonable defaults; that users won't be confused by sandhi "expected 3 → heard 2 ✓". Planned validation/tests and copy choices; tune in 09.
3. **What is the smallest cut that still delivers value?** Mini-plans 01–04 + 08: word practice with TonePerfect scoring, sandhi policy, persisted results, server-rendered per-syllable feedback (no chart). Then sentence mode (05), chart (06), word audio (07) add significant UX; reference contours (07 optional) and live-key calibration (09) are required before launch, not for the first internal demo.

### Findings coverage (research → plan)
- TonePerfect endpoint/contract/test key/limits/errors → mini-plans 01, 04, 08, 09.
- No F0/pitch contour in API → mini-plan 06 (own F0 + canonical bands), 07 (optional reference contours).
- Sandhi rules / 一 not handled / 3+ chains / neutral / half-third → mini-plans 02, 09.
- No Python in prod image → mini-plan 07 (Azure REST) + 06 (client F0).
- Existing repo patterns (contexts, SQLite JSON, Speech Fake, RateLimiter, ReaderAudio, Settings, Layouts, router permissions-policy) → mini-plans 01–08.
- Test key fixed fixture / error rehearsal → mini-plans 01, 08, 09 (Fake for UI data).
- Privacy/third-party audio, cost, rate limits → mini-plan 08; validation → 09.
- TV/other deferred items (real-time live pitch, provider failover, Taiwan/erhua, native recordings) → listed as non-goals in §1.

## 8. Open questions / prerequisites

1. **Live key** (`tp_live_…`, 50 free credits) — required for mini-plan 09; owner action. Test key only for wiring/dev.
2. **Privacy/terms sign-off** for sending learner recordings to TonePerfect; check vendor privacy/terms/DPA. 
3. **Word audio**: confirm Azure TTS REST voice/region available in production; whether to pre-generate HSK 1–3 or lazy-generate.
4. **Chart expectation**: confirm canonical target bands vs precomputed model contours is acceptable for v1 (owner/UX review); if natural reference line is required for v1, pull mini-plan 07 reference-contour tasks earlier.
5. **Auth/audience**: v1 practice is authenticated only (signed-in users); if anonymous/guest practice is desired, add rate limiting by IP and decide persistence semantics — not in current plan.
6. **Content alignment**: verify `Sentences`/`Tokens` pinyin char alignment on a sample (especially polyphones) before relying on precomputed canonical targets; `Practice.Pinyin` tests should flag failures.
