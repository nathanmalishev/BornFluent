# T1 — TonePerfect API evidence (fetched 2026-12-18)

## Endpoint / auth
- `POST https://api.toneperfect.app/v1/assess`, `multipart/form-data`.
- Headers: `Authorization: Bearer <key>` (or `X-Api-Key`), recommended `Idempotency-Key: <uuid>`.
- Test key (`tp_test_…`): runs full request path, returns **fixed example fixture** (`"test": true`), 0 credits, 60 req/min per key, safe in CI/demo. Verified with sample audio `speech-zh-nihao.ogg` → HTTP 200, `"test": true`, `billing.source: "test"`, fixture scores (overall 74, tone 76), phones `expected/heard: null`.
- `TonePerfect-Test-Outcome: insufficient_credits` verified → HTTP 402 `{error:{code:"insufficient_credits", ...}}`.
- `GET /v1/capabilities` (no key) verified: `zh-CN` `status: "experimental"`, dimensions `pronunciation, initial, final, tone, fluency`, tasks `general, connected_speech, isolated_word`, max 120s.

## Request
- `audio` file (WAV, MP3, **M4A**, Ogg, WebM; 0.15–120s; ≤8MB; decoded to 16 kHz mono).
- `text` (Hanzi up to 600 chars recommended; digits read as numbers; Latin words unassessed).
- `language=zh-CN` always.
- `task` optional (`general|connected_speech|isolated_word`, echoed; docs say same scoring; sandhi blog says policy scoped to connected_speech → verify live).
- `pinyin` optional numeric/diacritics per character picks polyphone readings; sandhi spellings are **not** honored as expected tones (`pinyin_sandhi_or_unknown_reading_kept`); pinyin-only input allowed (≤100 syllables/30s).

## Response (used fields)
- `assessable, status, reason, warnings[], model_version, engine_route {engine, fallback, reason}, duration_seconds, timing_ms, billing {credits, source, balance_credits, free_credits...}`.
- `scores`: `overall, pronunciation, initial, final, tone, fluency, integrity` (0–100; null when unmeasured).
- `words[]` (Mandarin = one per Hanzi): `word, pinyin, score, decision, start_ms, end_ms, omitted, omission_suspected, sounds_heard`.
  - `phones[]`: `dimension: initial|final|tone`, `expected`, `heard` (tone 1–4, 5=neutral), `score`, `decision`, `flagged`, `reason` (e.g. `heard_as_other`).
- `syllables[]`: `index, expected {pinyin, initial, final, tone}, span_ms [start,end], score, components.{initial,final,tone}` with `expected, heard, agrees_with_prompt, score, confidence, alternatives[{label,probability}], decision, advice`.
- `heard`: per-syllable initial/final/tone estimates.
- Decision bands: **80–100 no_correction**, **65–79 uncertain**, **0–64 review**. Drive UI from `decision`; `assessable:false` is never 0 and is free.

## Tone / sandhi behaviour
- Tone scored as a separate component per syllable; `expected`/`heard` are tone numbers 1–5; `alternatives` gives 5-way probabilities.
- **T3+T3 → 2+3 accepted** (vendor example: 你好 correct → 你 expected 3, heard 2, score 93, `no_correction`).
- **不 before T4 accepted** (`{4,2}`, character-aware).
- **一 deliberately NOT applied** (vendor measured blind rule hurts AUC 0.82→0.69; lexically conditioned). Ours to handle.
- 3+ T3 chains undocumented → live-key check.
- `advice` field exists in schema but is `null` in examples; plan our own templated tips.
- **No F0/pitch/contour/SVG fields** — verified from OpenAPI 3.1 (`https://api.toneperfect.app/openapi.json`): 0 matches for pitch/contour/f0/svg/visual. Per-syllable `span_ms` timings are provided (good for chart + slice replay).

## Limits / latency / billing
- 60 assessment req/min per account; **2 concurrent** per account (all plans); `/v1/lint` & `/v1/capabilities` 120/min/IP.
- Limits: audio 0.15–120s, 8MB, 600 Hanzi, 1000 pinyin chars; engine timeout 90s (≤30s audio) / 180s; API proxy timeout **26s** (retry same `Idempotency-Key` on 504); results cached 24h; recordings >30s / >100 Hanzi scored in pieces; ≥10-char different content refused `different_content` (free); shorter prompts scored low with `content_mismatch_suspected`.
- Verified from `/v1/terms`: 15s/credit; max 8 credits; `free_credits.amount=50`, `shared_daily_cap=1500`; plans: Starter $10/2,500 credits, Builder $50/15,000, Scale $150/50,000; packs 2,500/$10, 10,000/$40, 25,000/$100; failed/unassessable free.
- Vendor-reported latency: median **1.2s**, p90 **2.2s**; long passages 10–20s; short clips may use standby engine (`engine_route.engine="fallback"`), store it.
- Errors branch on `error.code`: `401 invalid_api_key`; `402 subscription_required|subscription_past_due|insufficient_credits`; `409 idempotency_conflict|request_pending|idempotency_expired`; `413 upload_too_large`; `415 invalid_content_type`; `422 invalid_audio|invalid_reference|invalid_language|missing_audio...`; `429 rate_limit|account_busy|free_capacity`; `503 engine_unavailable|gateway_busy|decoder_busy`; `504` proxy.
- Safe retry: new UUID per recording attempt; retry same key on 504/503/429; same key + different body = 409.
- Free helper `POST /v1/lint` (JSON `{text, language}`, no key): validates reference (verified ok for 你好/不是/一起/一个/纸老虎/保管好/老保管/妈妈/知道/一点儿). OpenAPI available for contract tests. MCP tools incl. free `explain_tone_error` (optional).

## Implications
- Adapter needs idempotency, timeout/retry, error taxonomy, normalization tolerant of null fixture fields, `test?`/`engine_route`/`credits` persistence.
- Sanity/limits UI: client cap uploads (< ~6–8MB, 0.15–30s), 1 attempt per record, disable while in flight.
- Test key cannot validate scoring/latency/sandhi → live-key validation mini-plan.
