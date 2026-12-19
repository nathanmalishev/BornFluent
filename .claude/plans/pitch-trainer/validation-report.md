# Pitch Trainer — Validation Report

**Status:** SUPERSEDED/PARTIAL — test-key smoke is in §2; live-key validation was executed 2026-12-18 and is documented in `docs/PITCH_TRAINER_VALIDATION.md` (+ `.claude/plans/pitch-trainer/validation-results.json` and `validation-postfix-results.json`). A live key (`tp_live_…`) is configured only in the untracked local `.env`; value never recorded here. Remaining pending: native/learner human recordings, real-device browser F0/chart matrix, owner privacy/terms sign-off.

## 1. Live-key validation matrix (PENDING — blocked on `tp_live_…`)

Not yet run: real scoring/decisions on hard cases, 一/不 sandhi results, 3+ T3 chains, neutral tone, task/pinyin effects, char/token alignment, latency p50/p95, credit usage, false alarms on native/correct audio, different_content/incomplete_reading, and `model_version`/`engine_route` distribution. Requires a live key and validation recordings per mini-plan 09.

## 2. Test-key smoke (tp_test_…, request-path wiring only)

Date: 2026-12-18. Source audio: synthetic 0.8 s 16 kHz mono WAV generated locally; prompt `你好`, task `isolated_word`, filename `practice-smoke-nihao.wav`, content type `audio/wav`. Key configured in untracked `.env`; no key value logged or committed.

### 2.1 `GET /v1/capabilities` (no key)

- Service `model_version`: `oob-serving-rc8` (engine release `rc8`); engines `eu` up, `jkz` up.
- `zh-CN`: available, **status `experimental`**, dimensions `pronunciation, initial, final, tone, fluency`, tasks `general, connected_speech, isolated_word`, correction level `syllable`, max duration 120 s. Notes: send Hanzi in `text`, numbered pinyin in `pinyin` (or both), or pinyin alone up to 100 syllables / 30 s.
- Limits: max audio 120 s, max upload 8,000,000 bytes, concurrent requests 2 per account (all plans), 60 requests/min/account, engine timeout 90 s (180 s over 30 s audio), 15 s per credit. Response formats `full, compact`; versions 1, 2.

### 2.2 Test-key assessment request

- Result: `{:ok, %{provider: "toneperfect", test?: true, assessable?: true, credits: 0, latency_ms: 833}}`.
- `request_id`: opaque vendor id; `model_version: "test-fixture-v1+scoremap-5"`; `engine_route: nil` (absent in fixture response); `duration_ms: nil`; warnings: `["Test key: fixed example response. No audio was scored and no credits were charged."]`.
- Scores: overall 74, pronunciation 74, initial 90.0, final 84.0, tone 76.0, fluency/integrity null.
- Syllables (2): `你` pinyin nil, tone expected/heard nil, score 88.0, decision `no_correction`; `好` pinyin nil, tone expected/heard nil, score 64.0, decision `review`.
- Confirms the documented null-field fixture shape (`pinyin`/`expected`/`heard` null) is handled by our normalization/policy without crashing; scores/credits 0 are fixture-only and not real pronunciation feedback; test-mode banner should be shown in dev/test only.
- Test key does **not** score audio (audio ignored), so latency/scores from this call are not valid scoring/latency evidence.

### 2.3 Error rehearsal (`TonePerfect-Test-Outcome: insufficient_credits`)

- Result: `{:error, {:toneperfect, :insufficient_credits, %{status: 402, code: "insufficient_credits", message: "Your plan credits are used up. Add credits at https://api.toneperfect.app/dashboard?tab=billing. No credits were charged."}}}`.
- Confirms dev/test-only test-outcome header wiring and 402→`:insufficient_credits` error mapping; controller maps this to safe 503 `practice_unavailable` without leaking provider details/key.

## 3. Pending

- Live-key scoring/sandhi/latency/credits matrix + report sections.
- Policy tuning and fixtures from real responses.
- Client F0/chart validation across Chrome desktop/Android/iOS Safari vs offline `librosa.pyin` (MAE/voiced agreement, sync ±100 ms, seek, fallback).
- Provider/launch/cost decisions and release checklist/rollback flag.
