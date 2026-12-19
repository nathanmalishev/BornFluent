# Pitch Trainer Implementation Plan — TonePerfect, Word + Sentence Practice, Tone Visualization

> **Implementation notes / deviations (as built):** client F0 uses a compact inline YIN/autocorrelation module (`assets/js/practice/f0.js`) instead of bundling pitchy/FFT; `Practice.Concurrency` fast-fails with `:busy` rather than queueing; Practice rate limit defaults to 30 assessments / 10 min per user plus the global 2-slot gate; word model audio uses Azure TTS REST in `Practice.WordAudio` (with optional Oban `PrepareWordAudio` pre-generation); optional reference contours are provided by the dev-only `scripts/pitch_reference.py` + `mix practice.contours` (librosa, never runtime); provider error rehearsal uses `TONEPERFECT_TEST_OUTCOME` in dev/test. See `docs/DEPLOYMENT.md`, `docs/OWNER_TASKS.md`, and `docs/MANUAL_VERIFICATION.md` for operations/verification.


**Status:** design/implementation research · **Date:** 2026-12-18
**Companion doc:** [`PITCH_TRAINER_RESEARCH.md`](PITCH_TRAINER_RESEARCH.md) (market/API feasibility research)

**Goal:** add a pronunciation + tone practice feature to the existing Mandarin app:

- **Word practice** — learner speaks an HSK word, gets segmental + tone feedback per syllable.
- **Sentence practice** — learner reads a sentence from our content, gets per-character feedback.
- **Tone visualization** — show the expected tone target vs the pitch curve the learner actually produced, animated in sync with playback of their recording, ending with "expected tone X / heard tone Y" per syllable.
- **Tone-sandhi-aware grading** (你好 → ní hǎo, 不是 → bú shì, 一/不, 3+ third-tone chains).
- **Grading provider: TonePerfect API** (test key available now; live key with 50 free credits for validation).

No model training, no customisation of vendor models. We own only: audio capture, sandhi/policy layer, pitch-contour extraction, visualization, and UX.

---

## 1. Scope

### In scope (v1)

1. Authenticated practice page with **Words** and **Sentences** tabs.
2. Browser recording (short clips, 0.15–30 s cap; webm/ogg/mp4 depending on browser).
3. Server-side proxy to TonePerfect `POST /v1/assess` (`zh-CN`), never exposing the API key to the browser.
4. Per-syllable result model: expected/heard tone, tone score, initial/final scores, decision band; sentence scores (pronunciation/tone/initial/final/fluency/overall).
5. Our sandhi/accept-set policy on top of TonePerfect (especially 一, 3+ T3 chains, optional neutral; TonePerfect already accepts 3-3 sandhi and 不+4).
6. **Tone chart**:
   - expected target curve/band per syllable (canonical tone template, optionally model-audio F0);
   - actual learner F0 curve over the same syllable spans;
   - playback-synced animation while their recording plays, with a moving playhead, per-syllable highlight, and end-state tone markers;
   - replay-slice on syllable click.
7. Attempt persistence (scores + derived contours, not raw audio) and a simple retry/next loop; weak-spot review can follow in phase 2.

### Out of scope for v1 (phase 2+)

- **Real-time live pitch line while speaking** (AudioWorklet; see §7.5). Playback-synced visualization is v1.
- Own classifier/model, unscripted speech, conversation grading.
- Taiwanese Mandarin contour sets, erhua policy (accept but don't drill), child voice models.
- Multi-provider failover (but build behind a behaviour so SpeechSuper/iFlytek can be added, see research doc).
- Native-recording library for tone models (v1 uses existing Azure TTS audio; native recordings are a content upgrade).

---

## 2. What we verified about TonePerfect

Everything in this section is from the live docs/OpenAPI/capabilities on 2026-12-18, plus calls made with the provided `tp_test_…` test key. See §14 for URLs.

### 2.1 Endpoint and auth

- `POST https://api.toneperfect.app/v1/assess`, `multipart/form-data`.
- Headers: `Authorization: Bearer <key>` (or `X-Api-Key`), optional but recommended `Idempotency-Key: <uuid>`.
- Test key (`tp_test_…`) behaviour (verified):
  - Runs the full request path (auth, multipart, reference validation, idempotency) but returns a **fixed example response**, never scores audio, never spends credits.
  - Response includes `"test": true` and a `warnings` entry; `billing.credits = 0`, `billing.source = "test"`, `billing.free_credits = 50`.
  - 60 requests/minute per test key; safe in demos/CI.
  - `TonePerfect-Test-Outcome: insufficient_credits | engine_unavailable | rate_limit | account_busy | unassessable | …` rehearses error responses (verified: returns `402 insufficient_credits` with the normal `{error:{code,…}}` shape).
- **The test key cannot validate real tone scoring, sandhi, latency, or F0** — for that we need a live key (50 free credits on sign-up, no card).

### 2.2 Request

| Field | Type | Notes |
|---|---|---|
| `audio` | file, required | WAV, MP3, **M4A**, Ogg or WebM; **0.15–120 s**; **≤ 8 MB**; decoded to 16 kHz mono server-side |
| `text` | string, required | Mandarin Hanzi up to **600 chars** (recommended). Digits read as Mandarin numbers; Latin words excluded |
| `language` | string | Always send `zh-CN` |
| `task` | string, optional | `general` (default), `connected_speech`, `isolated_word`; echoed in response. Docs say scoring is the same; the sandhi blog says correction policy is scoped to `connected_speech` — **verify with live key** |
| `pinyin` | string, optional | Numeric `ni3 hao3` or diacritics, one syllable per character to pick polyphone readings. Sending sandhi spellings (`ni2`) does **not** override expected tone — docs warn the dictionary reading is kept (`pinyin_sandhi_or_unknown_reading_kept`); sandhi is accepted at scoring time. Pinyin-only input allowed (≤ 100 syllables / 30 s) |
| `TonePerfect-Response: compact` | header, optional | Compact stable schema; default full response includes diagnostics (`syllables`, `heard`, `model`, probabilities) |

Free helpers:
- `POST /v1/lint` (JSON `{text, language}`; free, no key) — validates reference text/length/digits and returns `units`. We can call it at content-authoring time.
- `GET /v1/capabilities` (no key) — live locale/limits/status. **`zh-CN` currently reports `status: "experimental"`**, dimensions `pronunciation, initial, final, tone, fluency`, correction level `syllable`, max 120 s.
- `GET /v1/status` — service health; `GET /v1/terms` — plan/credit terms.
- OpenAPI 3.1: `https://api.toneperfect.app/openapi.json` (usable to generate typed schemas or contract tests).

### 2.3 Response fields we will use

Verified from the docs, OpenAPI, and the example on the Mandarin API page:

- Top level: `id`, `assessable`, `status`, `reason`, `warnings[]`, `language`, `locale`, `task`, `model_version`, `engine_route {engine: primary|fallback, reason}`, `duration_seconds`, `timing_ms` (includes Mandarin pause/speaking-rate measurements), `billing {credits, source, balance_credits, free_credits, …}`.
- `scores`: `{overall, pronunciation, initial, final, tone, fluency, integrity}` — 0–100; dimensions not measured are `null`.
- `words[]` — **one entry per character in Mandarin**:
  - `word` (Hanzi), `pinyin` (numeric citation, e.g. `"ni3"`), `score`, `decision`, `start_ms`, `end_ms`;
  - `phones[]` — three rows per character: `dimension: "initial" | "final" | "tone"`, `expected`, `heard` (tone numbers 1–4, **5 = neutral**), `score`, `decision` (`review` / `uncertain` / `no_correction`), `flagged`, `reason` (e.g. `"heard_as_other"`);
  - `omitted`, `omission_suspected`, `sounds_heard`, `p_error`.
- `syllables[]` (Mandarin) — per syllable:
  - `index`, `expected {pinyin, initial, final, tone}`, `span_ms: [start, end]`, `score`;
  - `components.initial|final|tone` each with: `expected`, `heard`, `agrees_with_prompt`, `score`, `confidence`, `alternatives[] {label, probability}`, `decision`, `advice` (string or null; null in examples);
  - `heard` (top-level object) repeats per-syllable initial/final/tone estimates.
- Correction bands (documented and enforced by vendor): **80–100 `no_correction`**, **65–79 `uncertain`**, **0–64 `review`**. Drive UI from `decision`, not raw scores; never treat `assessable: false` as 0.

### 2.4 Tone-specific behaviour (important)

- Every Mandarin syllable is scored on **three components**: initial, final, **tone**.
- Tone `expected`/`heard` are **tone numbers 1–4, 5 = neutral**; `alternatives` gives the full 5-way distribution with probabilities.
- **Sandhi support:**
  - Third-tone sandhi (3+3 → 2+3) is **taken into account**: 你好 said correctly returns `expected: 3, heard: 2, score: 93, decision: no_correction` in the vendor example. Good — learners are not penalised for correct sandhi.
  - 不 before a 4th tone is taken into account (`{4,2}` accepted; character-aware).
  - **一 is deliberately NOT applied** (vendor measured it hurts: blind application dropped 一 tone-error AUC 0.82→0.69 because it is lexically conditioned on the word/context: 第一, 一起, 一天, numbers). **This is ours to handle in policy.**
  - 3+ consecutive third tones: not documented; must verify with a live key (e.g. 纸老虎, 保管好, 老保管).
  - Pinyin without tones is refused; sending surface (sandhi) pinyin does not change expected tone.
- `confidence` and `alternatives` are available per component — we can use them to decide when to abstain ("unclear") and to show which tone alternatives were considered.
- Vendor docs mention that `advice` may be null; plan on generating our own templated correction copy from expected/heard/dimension (and optionally test the free MCP `explain_tone_error` tool later).

### 2.5 What TonePerfect does **not** give us: pitch curves

Verified from the OpenAPI schema and docs: **there is no F0, pitch, contour, SVG or visualization field**. The API gives expected/heard tone numbers, scores, decisions, alternatives, and per-syllable `span_ms`. Therefore the tone graph (expected line vs actual line) must be built by us from audio (see §7).

### 2.6 Limits, latency, billing, errors

- Limits (from `/v1/capabilities` and docs):
  - 60 assessment requests/minute per account; **2 concurrent assessments per account** on every plan;
  - max 120 s audio; 8 MB upload; 600 Hanzi; 1,000 pinyin chars;
  - `/v1/lint` and `/v1/capabilities` 120/min per IP;
  - engine timeout 90 s (≤30 s audio) / 180 s (>30 s); website proxy timeout **26 s** (on 504, retry with the **same** `Idempotency-Key`);
  - recordings >30 s (or reference >40 words / 100 Hanzi) are scored in pieces;
  - recordings ≥10 Hanzi that are a different text are refused (`different_content`, not charged); shorter prompts are scored low with `content_mismatch_suspected`.
- Latency (vendor-reported): median **1.2 s**, p90 **2.2 s** for short clips; first request after quiet period can take several seconds; passages >30 s take 10–20 s; queue bursts can fall back to a standby engine (`engine_route.engine = "fallback"` — store `engine_route` with every score because calibration differs).
- **Billing** (per started **15 s** of decoded audio):
  - up to 15 s = 1 credit; 15–30 s = 2 credits; max 8 credits at 120 s;
  - failed/useless/unassessable requests = **0 credits**; `billing` returned on every response;
  - plans: **Starter $10/mo = 2,500 credits**, **Builder $50/mo = 15,000**, **Scale $150/mo = 50,000**; unused credits roll over; extra credit packs available on paid plans (Starter 2,500 / Builder 10,000 / Scale 25,000 credits; 10–20% discount on extra packs for higher plans);
  - **50 free credits per new account**, no card; free pool has a shared daily cap (1,500 credits/day per `/v1/terms`); free credits are spent before plan credits.
  - Effective: **~$0.004/attempt** on Starter (1-credit clip), down to ~$0.003 at Scale. A 16–30 s sentence costs 2 credits.
- Errors: JSON `{"error":{"code","message"}}`; branch on `error.code`:
  - `401 invalid_api_key`; `402 subscription_required` / `subscription_past_due` / `insufficient_credits`; `409 idempotency_conflict` / `request_pending` / `idempotency_expired`; `413 upload_too_large`; `415 invalid_content_type`; `422 invalid_audio` / `invalid_reference` / `invalid_language` / `missing_audio` / etc.; `429 rate_limit` / `account_busy` / `free_capacity`; `503 engine_unavailable` / `gateway_busy` / `decoder_busy`; `504` proxy timeout (retry same key).
  - **Safe retry rule:** generate a UUID `Idempotency-Key` per recording attempt; reuse it only for retries of the same audio+text+fields. Completed results are cached 24 h; 5xx are not cached; replay returns `Idempotent-Replayed: true` without charging again.
- Privacy (vendor docs): audio is deleted after scoring and not used for training; JSON results kept up to 24 h for idempotent retries. Verify `/privacy` and `/terms` before launch and include in our privacy policy.

### 2.7 Test key vs live key

| | Test key (`tp_test_…`) | Live key (`tp_live_…`) |
|---|---|---|
| Returns | fixed example fixture (`"test": true`) | real scores against the audio |
| Credits | never spends | 1 credit per started 15 s |
| Rate limit | 60 req/min per key | 60/min, 2 concurrent per account |
| Use for | wiring, error rehearsal via `TonePerfect-Test-Outcome`, CI/UI demos | real validation, calibration, production |
| Need | none | free sign-up (50 credits) |

The key provided for this research (`tp_test_…`) must be stored only in local `.env` / Fly secrets — never committed to source. It is safe for browser demos per vendor docs, but we still keep it server-side.

---

## 3. Target architecture

```
Browser (LiveView + hooks)                         Phoenix (Elixir)                            External
──────────────────────────────                     ────────────────────────────                ──────────
PracticeLive (/practice)                           Practice context                          TonePerfect
  ├─ mode: Words | Sentences                         ├─ list_words / list_sentences             POST /v1/assess
  ├─ .PitchRecorder hook                            ├─ assess(kind, target_id, audio)             (audio + text)
  │    getUserMedia → MediaRecorder                   │    1. validate target (DB, user)
  │    blob → POST /practice/assess (multipart)     │    2. normalize audio meta
  │    decode blob → F0 worker (Pitchy/YIN)         │    3. call Assessment adapter (Req)  ───────►  scores,
  │    pushEvent result metadata                    │    4. apply Sandhi policy                   heard/expected,
  └─ .PitchChart hook (SVG, animation)              │    5. persist attempt + syllables           span_ms
       expected band + actual F0 curve              │    6. return normalized JSON
       playhead synced to audio.currentTime       ├─ Practice.Assessment behaviour
       syllable click → seek audio slice           │    ├─ TonePerfect (Req, idempotency)
                                                    │    └─ Fake (tests)
Reference assets (precomputed offline)             ├─ Practice.Sandhi (rules + accept-sets)
  scripts/pitch_reference.py → contours JSON       ├─ Practice.ReferenceContours (precompute)
  Azure TTS word/sentence audio + timings          └─ DB: attempts, syllable results, contours
```

Key decisions:

1. **Provider behind a behaviour** (`Practice.Assessment`), mirroring the existing `Content.Speech` adapter pattern. Adapter returns a normalised internal result; UI never sees vendor JSON.
2. **Audio never stored by us by default.** Browser sends the clip to our endpoint; our server forwards the bytes to TonePerfect and discards them. The browser keeps the recording as an object URL for replay/charting. (If later we want saved recordings, add explicit opt-in storage via `Storage` — separate privacy review.)
3. **Scoring is server-side, charting is client-side.** TonePerfect key stays on the server. F0 extraction for the visualization runs in the browser (Web Worker or main-thread async) so we do not add a runtime Python service. Reference contours are precomputed offline in Python (content pipeline) and stored.
4. **TonePerfect supplies timing + tone labels/decisions; we supply F0, sandhi policy, and feedback.**
5. **No arbitrary text from the browser.** The assess endpoint takes `kind` + `target_id`; the server fetches text/pinyin from the DB (prevents cost abuse and reference tampering). Custom items can be added later through an authoring flow.

### 3.1 Module / file layout (proposed)

```
lib/language_app/practice.ex                    context (list items, assess, attempts)
lib/language_app/practice/assessment.ex        behaviour + normalised result struct
lib/language_app/practice/assessment/tone_perfect.ex
lib/language_app/practice/assessment/fake.ex
lib/language_app/practice/sandhi.ex            surface tones + accept sets
lib/language_app/practice/policy.ex            vendor result + sandhi → UI outcomes
lib/language_app/practice/f0.ex                normalise contour data (shared with JS format)
lib/language_app/practice/attempt.ex
lib/language_app/practice/syllable_result.ex
lib/language_app/practice/reference_contour.ex
lib/language_app/practice/workers/prepare_item.ex   Oban (word TTS + ref contour)
lib/language_app_web/live/practice_live.ex
lib/language_app_web/components/practice_components.ex  (result card, tone chips, chart)
lib/language_app_web/controllers/practice_controller.ex (POST /practice/assess; JSON)
assets/js/pitch/… or colocated hooks (.PitchRecorder, .PitchChart)
scripts/pitch_reference.py                     offline reference contour extraction
config: TONEPERFECT_API_KEY via runtime.exs
```

Routes (authenticated `live_session`):
- `live "/practice", PracticeLive, :index` (Words | Sentences tabs; optional `?mode=words|sentences&level=2`).
- `post "/practice/assess", PracticeController, :assess` (session-authenticated browser pipeline; CSRF token header from meta tag; accepts multipart).
- Later: `live "/practice/history"` or a history section; deep links from reader/vocab ("Practice this sentence/word").

---

## 4. Data model & content pipeline

DB is SQLite; follow existing patterns (JSON stored as text via `LanguageApp.Ecto.JSON`, timestamps `utc_datetime`).

### 4.1 New tables (migration)

**`practice_attempts`**
- `id`, `user_id` (FK delete_all)
- `kind`: `"word" | "sentence"`
- `dictionary_entry_id` (nullable FK), `sentence_id` (nullable FK)
- `text`, `pinyin` (numeric or tone-marked copy at assessment time), `task`
- `provider` default `"toneperfect"`, `provider_request_id`, `model_version`, `engine_route` (`"primary" | "fallback"`), `is_test` boolean default false, `idempotency_key`
- `assessable` boolean, `reason` (string, nullable), `warnings` (JSON)
- `scores`: `overall`, `pronunciation`, `initial`, `final`, `tone`, `fluency`, `integrity`, `duration_ms`, `credits`, `latency_ms`
- `raw_result` (JSON text; full response up to a size cap, or compact — keep for debugging/analytics; no audio)
- `actual_contour` (JSON text, optional: normalized learner F0 points for replay/history)
- timestamps
- indexes: `(user_id, inserted_at)`, `(kind, dictionary_entry_id)`, `(kind, sentence_id)`

**`practice_syllable_results`**
- `id`, `attempt_id` (FK delete_all), `index`, `hanzi`, `citation_pinyin`, `surface_pinyin`
- `expected_tone` (int), `heard_tone` (int, nullable), `accept_set` (JSON ints), `rule_fired` (string nullable)
- `tone_score`, `tone_decision`, `tone_confidence`, `alternatives` (JSON)
- `initial_expected`, `initial_heard`, `initial_score`, `initial_decision`
- `final_expected`, `final_heard`, `final_score`, `final_decision`
- `policy_outcome`: `"exact" | "accepted_variant" | "wrong" | "unclear" | "unassessable"`
- `start_ms`, `end_ms`
- unique index `(attempt_id, index)`

**`practice_reference_contours`** (offline-generated assets)
- `id`, `target_kind` (`"word" | "sentence"`), `target_key` (e.g. `"dictionary_entry:1234"` / `"sentence:567"`), `text`, `pinyin_numeric`
- `voice`, `audio_storage_key` (for words; sentences already have `audio_url`), `duration_ms`
- `syllables` (JSON: `[{hanzi, citation_tone, surface_tone, accept_set, start_ms, end_ms}]`)
- `contour` (JSON: list of `{t_ms, f0_hz, syllable_index, voiced}` or normalized `{t_ms, semitones}`)
- timestamps; unique index `(target_kind, target_key)`

**Optional later:** `practice_item_stats` (per-user weak syllables) or simply query `practice_syllable_results`; do not touch SRS tables in v1.

### 4.2 Word practice content

- Source: `dictionary_entries` (`simplified`, `pinyin` with tone marks, `hsk_level`, `definitions`), filtered by HSK level and/or user's vocab categories/needs-practice; v1: level filter + "random/next".
- Word audio: `dictionary_entries` has no audio. Generate with the existing `LanguageApp.Content.Speech` Azure adapter (`speech.azure` / `scripts/azure_tts_timing.py`) as an Oban job, cached in storage under e.g. `practice/words/<entry_id>.mp3` + boundary JSON. Pre-generate HSK 1–3 first; lazy-generate otherwise. Keep voice selection consistent with the app (or let the user's playback speed setting apply).
- Text for TonePerfect: `entry.simplified`; `pinyin`: convert tone-marked pinyin to numeric if supplying; otherwise omit and let TonePerfect derive (recommended for v1; pinyin only needed to disambiguate polyphones, which are separate dictionary rows on `(simplified, pinyin)`). For single-character words, TonePerfect supports single-syllable prompts (min 0.15 s audio; short clips may get `short_clip_padded` warning).
- `task`: `isolated_word`.
- Expected/surface tones: from our sandhi engine for the single word (a word like 你好 gets T3+T3 → T2+T3; TonePerfect also accepts it).

### 4.3 Sentence practice content

- Source: `sentences` from published library stories (`zh_text`, `pinyin`, `en_text`, `audio_url` storage key, tokens for word timings); filter by HSK level via story. Existing sentence audio is the model audio.
- Text for TonePerfect: `zh_text` (strip/keep punctuation? TonePerfect handles punctuation in reference; punctuation isn't scored as a character — verify with live key; send `zh_text` as stored).
- `task`: `connected_speech`.
- Per-character mapping: TonePerfect `words[]` = one entry per Hanzi; map to sentence characters (skip punctuation/whitespace) for UI highlighting; align with existing sentence tokens via `char_start`/`char_end` for word grouping.
- Long sentence: keep to ≤100 chars (single credit if audio ≤15 s; else 2 credits); passage >30 s or >100 Hanzi scored in pieces — not expected for our HSK sentences.

### 4.4 Sandhi / accept-set layer (`Practice.Sandhi`)

We still own this layer even though TonePerfect handles 3-3 and 不+4, because:
(a) 一 is explicitly not applied by TonePerfect;
(b) 3+ T3 chains / half-third / optional neutral / Taiwan variants need policy;
(c) we need surface pinyin + explanations for the UI, and pre-call reference targets for the chart.

Design:
- Input: list of `{hanzi, citation_tone}` (from content pinyin for reference; from TonePerfect `words[].pinyin` for the scored attempt — note TonePerfect returns citation tones, so its `expected` is comparable).
- Rules (data-driven, unit-tested):
  1. **T3+T3 → T2+T3** within word/phrase domain; for 3+ chains use word boundaries (from `tokens`/`jieba` segmentation), accept both 2-2-3 and 3-2-3 when ambiguous (纸老虎 → zhǐ láo hǔ; 保管好 → báo guán hǎo; 老保管 → lǎo báo guǎn).
  2. **不**: T2 before T4, T4 otherwise; A-not-A may neutralise.
  3. **一**: yí before T4; yì before T1/T2/T3; yī when final / ordinal (`第一`) / number-final / before digit (`十一`, `一一`); `看一看` may neutralise. Handle with character context, not just pinyin.
  4. **Half-third**: non-final T3 accepted as low-falling (not requiring 214); sandhi-T2 accepted with relaxed contour.
  5. **Neutral**: content can mark optional-neutral words; accept both neutral (5) and full citation tone.
  6. **T2 raising / T4 lowering** contexts: accept both variants (soft policy; we are not doing contour grading in v1 beyond TonePerfect + chart).
  7. Taiwan/Guóyǔ set deferred (flag in content, don't fail; can be added as a variety setting).
- Output per syllable: `{index, hanzi, citation_tone, surface_tone, accept_set, rule_fired}`.
- Policy mapping (`Practice.Policy`):
  - Start from TonePerfect `tone.decision` + `expected` + `heard`.
  - If `decision != no_correction` but `heard ∈ accept_set` → `policy_outcome = accepted_variant` (do not show red; show sandhi note).
  - If `decision == no_correction` but `heard ∉ accept_set` and our rule is confident (e.g. 一 misfire) → mark `unclear` (don't claim wrong; don't claim exact).
  - If `decision ∈ {uncertain, review}` and `heard ∉ accept_set` → `wrong` with expected/heard copy.
  - If TonePerfect already accepts a sandhi realization (你好: expected 3, heard 2, no_correction), `policy_outcome = accepted_variant` with rule `t3_t3` — **we should label it as a correct sandhi, not "exact expected 3"**. UI copy: "expected 你 tone 3 → spoken tone 2 (third-tone sandhi) ✓".
  - TonePerfect `expected` remains citation; our UI shows both citation and spoken/surface pinyin (toggle already exists for pinyin; add a "spoken pinyin" concept in practice).
- Pre-call reference targets: from content pinyin (`sentences.pinyin` / `dictionary_entries.pinyin`) converted to per-character numeric pinyin + our surface rules. For v1, exact pinyin→per-character alignment: use existing tokens + dictionary pinyin; fall back to TonePerfect response pinyin for post-call; mark polyphones in content overrides.

### 4.5 Reference pitch contours (offline)

- Script `scripts/pitch_reference.py` (Python 3):
  - Input: audio file (Azure TTS mp3/m4a; sentences from storage, words from generated TTS) + syllable spans (sentence tokens `start_ms/end_ms`; word TTS boundaries; fallback energy split).
  - F0: `librosa.pyin` (ISC) or `pyworld` (MIT), fmin 65 Hz, fmax 500 Hz, frame ~10–20 ms; keep voiced frames + clarity; drop octave errors; median filter.
  - Normalise: convert Hz → semitones relative to the speaker's median F0 (`12*log2(f0/median)`) or map to Chao 1–5 band; store both raw `f0_hz` and normalized `semitone`.
  - Output JSON per item: syllable spans + citation/surface tones + contour points; store in `practice_reference_contours` (or as a JSON file in storage, keyed like audio).
- Motivation: gives a natural "where the tone should be" line for each sentence/word that matches the existing model audio; canonical tone templates remain the fallback when no reference contour exists (e.g., new content before the offline job runs).
- Note: existing Azure TTS can occasionally mispronounce a tone/character; validate reference contours on our sampled content; do not display a reference line for items flagged bad by spot-checks (or rely on canonical bands).

---

## 5. Backend flows

### 5.1 `Practice.Assessment` behaviour

```elixir
@type result :: %{
  provider: String.t(),
  request_id: String.t() | nil,
  model_version: String.t() | nil,
  engine_route: String.t() | nil,
  assessable?: boolean(),
  reason: String.t() | nil,
  warnings: [String.t()],
  duration_ms: non_neg_integer() | nil,
  credits: non_neg_integer() | nil,
  latency_ms: non_neg_integer(),
  test?: boolean(),
  scores: %{overall: number | nil, pronunciation: ..., initial: ..., final: ..., tone: ..., fluency: ..., integrity: ...},
  syllables: [
    %{
      index: non_neg_integer, hanzi: String.t(), pinyin: String.t() | nil,
      start_ms: integer | nil, end_ms: integer | nil,
      initial: %{expected: term, heard: term, score: number | nil, decision: String.t() | nil},
      final: %{...},
      tone: %{expected: 1..5 | nil, heard: 1..5 | nil, score: number | nil,
              decision: String.t() | nil, confidence: String.t() | nil,
              alternatives: [%{label: term, probability: number}], reason: String.t() | nil},
      score: number | nil, raw: map()
    }
  ]
}
```

- `TonePerfect` adapter maps `words[].phones[]` (per character) and `syllables[].components` (span_ms, alternatives, confidence) into this shape. Use `syllables[].span_ms` when present; fall back to `words[].start_ms/end_ms`.
- `Fake` adapter returns deterministic fixtures for tests/UI development.
- Store the vendor's full/compact JSON (`raw_result`) with the attempt; normalise for UI. Configure whether to request `TonePerfect-Response: compact` (smaller storage; default full gives alternatives/confidence; keep full for v1, maybe cap size).

### 5.2 TonePerfect adapter details

- Config:
  ```elixir
  config :language_app, LanguageApp.Practice.Assessment.TonePerfect,
    api_key: System.get_env("TONEPERFECT_API_KEY"),
    base_url: "https://api.toneperfect.app",
    open_timeout_ms: 10_000,
    receive_timeout_ms: 30_000   # proxy limit is 26 s; retry 504 with same key
  ```
  Add `TONEPERFECT_API_KEY=` to `.env.example`; set via `fly secrets set TONEPERFECT_API_KEY=…` in production. Never log the key or request headers.
- Request (`Req`):
  ```elixir
  Req.post("https://api.toneperfect.app/v1/assess",
    headers: [
      {"authorization", "Bearer " <> api_key},
      {"idempotency-key", idempotency_key},
      {"accept", "application/json"}
    ],
    form: [audio: {bytes, filename: filename, content_type: content_type},
           text: text, language: "zh-CN", task: task] ++ pinyin_field,
    receive_timeout: 30_000,
    retry: false
  )
  ```
  (Check `Req` multipart form support/`Req.Multipart`; set `filename` extension matching content type so TonePerfect/Netlify decodes it: webm/ogg/mp4/wav.)
- Idempotency: generate UUID in the controller/context before calling; save it; on timeout/5xx/429 retry with **same** key after backoff. On `409 idempotency_conflict` or `expired`, generate new key only for a new attempt.
- Timeouts: `receive_timeout: 30_000` (longer than proxy 26 s); if 504, retry once same key (result held 24 h); if 503, retry once or twice with small backoff (short clips usually <3 s); total user wait budget ~5–8 s in-request; beyond that return async/polling UX (phase 2) — v1 can show a spinner up to timeout then a clear retry message. Consider doing the TonePerfect call in a `Task` with a `Task.await`/LiveView loading state; Oban job with polling only if p99 becomes a problem.
- Store `X-Request-Id`/`id` and `engine_route`; log latency + credits (no audio, no key).
- Rate limiting/quotas:
  - Per-user: e.g. 20 assessments/hour and/or daily cap (use existing `LanguageApp.RateLimiter` with keys `{:practice_assess, user_id}`); plus global concurrency semaphore around TonePerfect (2 concurrent per account) so a burst doesn't 429; queue/return "busy, try again" gracefully.
  - Health/status: optionally poll `/v1/status` in admin/ops; on repeated 503s disable button with message.
- Error mapping to UI:
  - `402 subscription_required/insufficient_credits` → internal ops alert; user sees "practice temporarily unavailable" (don't expose billing to learners).
  - `429` → "Too many attempts — take a breath and retry in a few seconds."
  - `503/504` → retry automatically same key once → "Service busy — try again."
  - `assessable:false` (200) → friendly reason: `no_speech`/`no_audio` ("We didn't hear anything — check your mic and try again"), `too_short` ("Try saying the whole word"), `different_content` ("That sounded like a different sentence"), `incomplete_reading` ("Read the whole sentence"), etc. Never show 0.
  - `422 invalid_audio` (too short/too long/undecodable) → client-side validate duration/format first.
- Test key mode: when `TONEPERFECT_API_KEY` starts with `tp_test_`, the response is a fixture; mark attempts `is_test: true` and show a small "test fixture" warning in dev only — do not mistake fixture scores for real feedback.

### 5.3 Assessment endpoint flow

`POST /practice/assess` (multipart: `audio` file; `kind`; `target_id`; optional `task`):

1. Auth: session user required; CSRF verified (browser sends `x-csrf-token` from `<meta name="csrf-token">`); route inside authenticated `browser` pipeline.
2. Validate:
   - audio present, content type in allowed set, size ≤ 8 MB (hard cap e.g. 6 MB client-side), duration 0.15–30 s (server can trust client-declared? Better decode/probe if cheap; at minimum enforce byte size + let TonePerfect validate duration and map `invalid_audio`).
   - `kind` ∈ `word|sentence`; `target_id` integer; fetch target from DB; server builds `text`, `pinyin`, `task`:
     - word: `DictionaryEntry` (must exist); `text = simplified`; `task = isolated_word`;
     - sentence: `Sentence` belonging to a published story (and for custom stories only accessible ones? keep to published library for v1); `text = zh_text`; `task = connected_speech`.
   - Never accept raw `text`/`pinyin` from client in v1.
   - Per-user rate limit.
3. Call `Practice.assess/4`:
   - create attempt row (pending) with idempotency key;
   - call adapter;
   - on error: persist failure (optional) and return mapped JSON error;
   - on success: run `Sandhi` + `Policy`, insert syllable results, update attempt (scores, raw, engine, credits, latency), return normalized payload.
4. Response JSON (subset):
   ```json
   {
     "attempt_id": 123,
     "assessable": true,
     "scores": {"overall": 86, "pronunciation": 86.4, "tone": 80, "initial": 91, "final": 89, "fluency": 92},
     "text": "你好",
     "task": "isolated_word",
     "duration_ms": 1200,
     "syllables": [
       {"index": 0, "hanzi": "你", "citation_pinyin": "ni3", "surface_pinyin": "ni2",
        "expected_tone": 3, "heard_tone": 2, "tone_score": 93, "tone_decision": "no_correction",
        "policy_outcome": "accepted_variant", "rule_fired": "t3_t3",
        "initial": {...}, "final": {...}, "start_ms": 200, "end_ms": 480,
        "tone_alternatives": [{"label": 3, "probability": 0.01}, ...]},
       {"index": 1, "hanzi": "好", ...}
     ],
     "sandhi_notes": ["第三声变调：nǐ hǎo → ní hǎo"],
     "chart": {
       "spans": [{"index": 0, "start_ms": 200, "end_ms": 480}, ...],
       "reference": {"source": "canonical|model", "points": [[t_ms, semitone], ...]},
       "actual": "computed client-side from recording blob" 
     }
   }
   ```
   Note: the **actual** F0 contour is computed client-side from the blob (no need to return from server). The **reference** contour (canonical bands or precomputed model contour) is returned, or fetched from the item endpoint.
5. LiveView: controller returns JSON directly to the hook (fast path). The hook then:
   - computes actual F0 from the recorded blob (async, Web Worker),
   - renders the result text/score area? Two options:
     - **A (recommended):** hook calls `this.pushEvent("assessment_ready", {attempt_id})` and LiveView loads the attempt and re-renders server-side HEEx for feedback (text, chips, tips), while pushing chart data via `push_event("pitch_chart", payload)` to the chart hook; the recorder/chart hook keeps the blob URL + F0 locally.
     - **B:** hook renders everything client-side from JSON (more JS duplication; worse for tests/accessibility). Avoid unless needed.
     With A, the LiveView template renders result components with unique DOM ids (for tests), and the chart hook receives `{spans, actual_contour, reference_contour}` as JSON attribute or pushed event. Server-rendered feedback remains consistent with the rest of the app.

### 5.4 LiveView event flow (sketch)

- `PracticeLive.mount`: assign current user, settings, mode, level, list of practice targets (limit 20–50; use list not huge), current item (word entry or sentence with resolved model audio URL via `Storage.signed_get_url/2`), reference contour if available, empty result state, recording state.
- Events: `select_mode`, `select_level`, `select_item`, `next_item`, `try_again`, `assessment_ready` (loads attempt, sets result assigns, pushes chart event), `clear_recording`.
- The `.PitchRecorder` hook manages mic permission, recording, upload via fetch to `/practice/assess`, captures server JSON/attempt id, pushes `assessment_ready`, and holds the blob URL + computes F0.
- The same hook (or a sibling `.PitchChart`) listens for `pitch_chart` pushed event or reads a `data-chart` JSON attribute and draws SVG with animation; on `destroyed()` revoke object URLs and stop tracks/timers.
- Colocated hooks pattern from `reader_components.ex` (`.ReaderAudio`) — keep hooks `.`-prefixed with unique DOM ids; add `phx-update="ignore"` to any element whose DOM the hook owns. If the F0 code needs a vendored library import, use an external hook in `assets/js/` imported in `app.js` and registered in `hooks: {...colocatedHooks, PitchRecorder}` instead.

---

## 6. Practice UX specification

### 6.1 Navigation / modes

- `/practice` authenticated page; header mode switch **Words** / **Sentences**; HSK level filter (default user level or 1); progress indicator (e.g., 3 / 10).
- Entry points later: `Practice` button on a vocab card; "Practice this sentence" action in the reader (passes sentence id / mode). v1 just the page + direct links.

### 6.2 Word mode flow

1. Card: Hanzi large (word), pinyin (citation; toggle "spoken pinyin" to show surface when different), English definitions (respect user `show_english`), HSK badge.
2. **Listen** button → model audio (Azure TTS word audio; existing sentence-style audio element; if word audio not ready, show a loading state/Oban-generated fallback — for v1 pre-generate HSK 1–3; for other levels generate lazily on item selection with a short spinner or skip model audio until ready).
3. **Record** (press to start, press to stop; auto-stop at e.g. 15 s; min 0.15 s; show level meter + elapsed; permission denial instructions; require HTTPS/localhost).
4. On stop: show "Check my tone" / auto-submit (prefer explicit submit so learner can re-record; configurable). Loading state ("Listening…") for TonePerfect call.
5. Result:
   - Top: dimension breakdown (Pronunciation, Tone, Initial, Final) using decision colours; no single opaque number without breakdown.
   - Per-syllable/character row: Hanzi + pinyin + tone chip ("expected 3 → heard 2 ✓ sandhi" or "expected 4, heard 3 ✗"). Clicking a syllable replays its span from the learner recording.
   - Tone chart: expected target band/line over each syllable span, learner actual curve; playback button animates; marker at each syllable end showing where the pitch ended (e.g., dot + ending tone).
   - One actionable tip generated from the worst dimension ("Tone 2 needs to rise more steeply — listen, then try again").
   - Buttons: ▶ Your recording (with animated chart), ▶ Model, **Try again**, **Next word**.
6. Unassessable/empty recording: friendly message + retry; no score.

### 6.3 Sentence mode flow

Same loop, but:
- Card shows sentence (Hanzi), pinyin (respect settings), English, story title/level context; model audio = existing sentence audio; token-level text highlighting could reuse reader logic later (not required v1).
- Recording cap e.g. 30 s (TonePerfect max 120 s; keep UX short; recommend ≤15 s for 1 credit); auto-stop.
- Result: per-character chips in sentence order (grouped by words using tokens if available); sentence scores include Fluency; chart spans across the sentence; overall decision/score; same playback animation; "Try again"/"Next sentence".
- Sandhi notes inline on affected syllables (你好 → ní hǎo, 不是 → bú shì, 一 handled by policy).
- For sentences with 10+ characters, TonePerfect may refuse `different_content`; surface it kindly ("That sounded like a different sentence — listen to the model once more and try again").

### 6.4 Never do / accessibility / copy

- Never show a red mark for `uncertain` or for accepted sandhi variants; never show 0 for unassessable.
- `decision` drives colours (green ≥80 / amber 65–79 / red-ish <65), but copy should be encouraging and concrete.
- Chart must not be the only feedback: always render text per-syllable results (screen readers, colour-blind).
- Respect `prefers-reduced-motion`: disable curve-reveal animation, show full curves; playback still moves cursor optionally off.
- Unique DOM ids for key elements (tests): `#practice-recorder`, `#practice-chart`, `#practice-result`, `#practice-syllable-0`, etc.
- Mobile-first layout; touch targets; audio playback only on user gesture.

---

## 7. Tone visualization — how to build it

### 7.1 What we show

For each syllable in the learner's recording (time span from TonePerfect `syllables[].span_ms` / `words[].start_ms/end_ms`):

- **Expected target**: a canonical tone contour band/line for the expected tone (from `Practice.Sandhi` surface tone; optionally the precomputed reference-model contour for the same syllable/time).
  - Canonical shapes (Chao-style, relative semitones; tune constants with native data):
    - **T1**: high level (flat, ~+3..+4 st relative to speaker median);
    - **T2**: rising (start ~-1..0, end ~+3..+4), with tolerance for an initial dip;
    - **T3**: low (start mid-low, dip to ~-4..-5, final rise only on phrase-final/stressed; accept low-flat half-third);
    - **T4**: falling (start ~+4, end ~-3..-4);
    - **T5 (neutral)**: short, mid/low depending on previous tone;
    - sandhi T3→T2: draw relaxed T2 target.
  - Since both voices differ, plot **relative pitch**: normalize learner F0 to semitones relative to their median (or Chao 1–5 mapping); normalize reference contour the same way. Never compare raw Hz; avoid absolute-pitch "wrong" claims.
- **Actual**: F0 curve extracted from the learner's recording, in the same normalized scale; voiced frames only; gaps for silence/unvoiced; smoothed lightly.
- **Playback sync**: while the learner's audio plays, reveal the actual curve up to `audio.currentTime` and move a vertical playhead; highlight the active syllable; at playback end show full curves plus **per-syllable endpoint markers** and the expected-vs-heard tone chips ("you ended on tone 2" — matching TonePerfect `heard`). This directly answers "the line of where the tone should be, while the actual note is being played" + "the tone of where they ended up".
- Also play the model audio with its reference contour animated if available (optional tab/toggle); user recording is the default playback for the chart.

### 7.2 F0 extraction — client-side (v1 recommendation)

- Recorded blob is already in the browser; decode via `AudioContext.decodeAudioData(await blob.arrayBuffer())` (mono; any sample rate; downmix).
- Run pitch tracking in a Web Worker (or chunked async in main thread if worker bundling is awkward) on mono Float32Array:
  - Use a small MIT-licensed MPM/YIN implementation: **pitchy 4.1.0** (MIT; vendor its ESM build into `assets/vendor/pitchy.js` and import relative, or write a ~100-line YIN/autocorrelation function inline — no build-system change needed).
  - Parameters: frame ~2048 samples at 48 kHz / 16 kHz resampled to ~16 kHz; hop 10–20 ms; min Hz 65, max Hz 500; clarity/probability threshold (e.g., >0.5) to mark voiced; median smoothing; drop frames with silence (RMS threshold); restrict to `span_ms` windows.
  - Output: `[{t_ms, f0_hz, voiced, clarity}]` → normalize to semitones relative to median of voiced frames inside the recording (or per syllable for display, but keep one global normalization + show per-syllable shape). Store rounded points (10–20 ms) in `actual_contour` on the attempt (optional).
- Why client-side: zero extra runtime service; audio stays in browser for visualization; fast (5–15 s clip in a few hundred ms–1 s); no GPL (avoid Parselmouth GPLv3 in server images); works offline. Validate accuracy against `librosa.pyin` offline on a set of recordings; if phone mics create too many octave errors, add server-side F0 later (Python sidecar with librosa ISC/pyworld MIT) behind the same JSON contract.
- Browser compatibility: `decodeAudioData` supported everywhere; Safari needs `webkitAudioContext` fallback; Worker optional (can fall back to main thread with `setTimeout` chunks).

### 7.3 Reference contour for the expected line

- **Phase 1 (v1):** canonical tone template band per syllable (drawn inside the learner's syllable `span_ms` normalized time, or on a common time axis). Simple, works for any word/sentence, no extra assets. Use our `Sandhi` surface tones so 你好's first syllable target is the relaxed T2, not T3.
- **Phase 2:** precomputed reference contour from the existing model audio (Azure TTS sentence audio; generated word audio) via offline `scripts/pitch_reference.py` (librosa.pyin, ISC). Store `{t_ms, f0_hz, syllable_index, voiced}` per item; normalize to semitones relative to that voice's median; draw as the expected line (optionally with the canonical band behind it).
  - Natural speech has coarticulation/sandhi/creak; reference contours look more authentic than idealized templates. Validate that Azure TTS itself pronounces the target tones correctly (spot-check; TTS occasionally errs).
- **Available immediately for chart drawing even before a scoring call:** item payload includes `syllables` (tones/spans for reference audio) and `reference_contour` if precomputed.

### 7.4 Chart rendering & animation

- Prefer **inline SVG** rendered by the chart hook (crisp, testable via DOM, easily themed with Tailwind colours, no chart library):
  - Plot: x = time (ms) across recording duration; y = semitones relative to median (range e.g. −12..+12; auto-fit to both curves with padding); dotted midline 0; vertical dashed syllable separators; light band for expected contour (from canonical/reference); expected line (e.g., dashed/teal); actual line (solid, amber/blue) drawn as a polyline path; small circle "end of syllable" marker; cursor line; tone labels above each syllable (`你 T2`, `好 T3`).
  - If `prefers-reduced-motion` or no audio: render full curves static.
  - Tooltip/press on syllable chip seeks audio to `span_ms[0]` and plays that slice; clicking chart near x seeks proportionally.
- Sync mechanics:
  - two audio elements (or one controlling which src): `user-audio` (object URL from blob) and `model-audio` (signed storage URL). Hook keeps one active; `play` starts `requestAnimationFrame` loop; each frame computes progress fraction from `audio.currentTime`; reveal actual path up to the cursor; set `stroke-dasharray`/`dashoffset` or clip the path with an SVG `clipPath`; move playhead `x`; highlight active syllable via spans; on `ended`/`pause` stop loop and show full curve.
  - "Spoken vs expected" verdict chips render server-side (HEEx) from normalized result; the hook only draws geometry + playback.
  - Ensure `phx-update="ignore"` on the chart container (hook owns its children); only update via pushed `pitch_chart` events/attributes; unique DOM id.
- Data shape from LiveView to hook:
  ```json
  {
    "duration_ms": 1200,
    "semitones_range": [-12, 12],
    "spans": [{"index": 0, "hanzi": "你", "citation_tone": 3, "surface_tone": 2, "heard_tone": 2, "start_ms": 200, "end_ms": 480}],
    "expected": {"source": "canonical", "points": [[0, 4], [100, 4], ...]},
    "reference": {"points": [[t_ms, semitone], ...]},
    "actual": [[t_ms, semitone], ...],
    "audio_url": "blob:..."
  }
  ```
  (Expected/reference per-syllable coordinate normalization to be defined in `Practice.F0` and shared tests.)

### 7.5 Real-time live pitch (phase 2, optional)

- Feasible in-browser with `getUserMedia` + `AudioContext` + `AudioWorklet`/`AnalyserNode` running the same F0 estimator; draw live meter/curve while speaking. Caveats: mic/noise/echo, mobile CPU/battery, iOS worklet quirks, latency (~50–100 ms), and it must never be used as the grade (TonePerfect scores the recorded clip after stop). Keep as an opt-in enhancement after v1; the playgrounds/experiments can use the same F0 code as §7.2.

---

## 8. TonePerfect + our sandhi policy — end-to-end examples

**你好 (word, T3+T3)**
- TonePerfect expected/citation: `ni3 hao3`.
- Our surface: `ni2 hao3` (`t3_t3` fired).
- Learner says ní hǎo: TonePerfect `你`: expected 3, heard 2, score ~93, `no_correction`; `好`: expected 3, heard 3, `no_correction`.
- Our policy: `accepted_variant` for 你 with note "third-tone sandhi: nǐ hǎo → ní hǎo ✓"; 好 exact/no correction.
- Chart: expected 你 = relaxed T2 band; actual shows rising; endpoint markers; copy "你: heard tone 2 — correct here (sandhi)".
- Learner says nǐ hǎo (no sandhi): heard 3 vs expected 3, TonePerfect may say `no_correction`; our policy notes "Natural speech is usually ní hǎo" as a soft style hint (not red; matches research: under-application is a style note; over-application is the error to coach). Note: verify with live key how TonePerfect scores a full T3 in sandhi position; policy can override.

**不是 (不 before T4)**
- TonePerfect handles 不 sandhi (`{4,2}` accepted; character-aware). Expected citation bu4; learner says bú shì → heard 2 accepted.
- Our surface: `bu2 shi4`; show note "不 + 4th tone → bú".

**一起 / 一天 / 第一 (一 sandhi — TonePerfect does NOT apply)**
- Our policy computes expected/surface: 一起 yì qǐ (T4 before T3), 一天 yì tiān (T4 before T1), 第一 dì yī (T1 ordinal), 一个 yí ge (T2 before T4).
- If TonePerfect flags heard 2/4 where not expected (e.g. 一起 heard 4 vs expected 1), our policy marks `accepted_variant` with rule `yi_sandhi` and does not show a red error. If learner says wrong tone (not the accepted 一 sandhi), mark wrong normally.
- Chart target for 一 uses surface tone (e.g., 一起: 一 target T4 falling) with a note explaining citation vs spoken.

**3+ third tones: 纸老虎 / 保管好 / 老保管**
- TonePerfect behavior unknown → live-key validation. Our engine computes accept-set (both 2-2-3 and 3-2-3 where ambiguous) and overrides any wrong flag for an accepted realization. UI notes the grouping; over-application (turning every T3 into T2) is flagged as the main learner error to coach.

**Neutral tone: 妈妈 / 知道 / 朋友**
- TonePerfect returns expected/heard 5 for neutral; content can flag optional-neutral words (知道/朋友): accept both neutral and citation. Policy outcome adjusts.

**Unassessable:** `assessable:false` (no_speech/too_short/different_content/incomplete_reading) → friendly message; no chart of scores; never 0.

---

## 9. Configuration, deployment, ops

- Env/config:
  - `.env.example`: add `TONEPERFECT_API_KEY=` (and optional `TONEPERFECT_BASE_URL=https://api.toneperfect.app`).
  - `config/runtime.exs`: read `TONEPERFECT_API_KEY` at runtime; crash/warn in prod if missing? For dev allow missing → adapter falls back to Fake/test fixture with a visible dev banner; production should require it (or disable practice feature until configured).
  - Local dev: add provided `tp_test_…` key to `.env` (not committed). Production: `fly secrets set TONEPERFECT_API_KEY=tp_live_…`.
- Microphone permission: update `lib/language_app_web/router.ex` browser `permissions-policy` header from `camera=(), microphone=(), geolocation=()` to `camera=(), microphone=(self), geolocation=()` (needed for `getUserMedia`; verify the policy syntax `microphone=(self)` works; or omit microphone directive for the practice route only).
- Storage: reference audio for words generated via existing `Storage.put/3`; sentences already stored. Signed GET URLs via `Storage.signed_get_url/2`; note browser F0 reference decode may need same-origin fetch: either fetch via a Phoenix proxy endpoint or configure R2 CORS to allow `GET` from our origin (check current R2 config; if CORS is awkward, use same-origin `/practice/audio/:kind/:id` streaming endpoint from storage). Mention decision.
- DB migration using `mix ecto.gen.migration create_practice_tables` (per AGENTS).
- Oban: add `practice` queue for `PrepareItem` (word TTS + reference contour) and optional retries; config existing Oban queues (check config).
- Telemetry/logging: log attempt id, provider, latency, credits, status, engine_route; **never** raw audio, keys, or full API response with personal data; metrics for 402/429/5xx, p95 latency, unassessable rate.
- Rate limit/cost control: per-user limits (`RateLimiter`), global concurrency guard (2), daily free-tier budget alarm; admin can see credits via `billing` fields.
- Privacy/legal: update privacy policy & terms (learners' audio sent to a third-party processor; TonePerfect says audio deleted after scoring, results kept 24h; our storage of derived scores/contours; retention/delete account). Check vendor DPA/terms; note `zh-CN` experimental status in docs/readme.
- Testing: `mix precommit` before finishing changes (per AGENTS.md).

---

## 10. Testing & validation plan

### 10.1 Automated tests (no network)

- `Practice.Sandhi` unit tests: 你好, 不是, 一起, 一天, 一个, 第一, 纸老虎, 保管好, 老保管, 妈妈, 知道, optional neutral, 3+ chains both accepted groupings, polyphones, punctuation.
- `Practice.Policy`: fixtures shaped like TonePerfect responses (from docs/live-like), covering: exact/no_correction; review wrong tone; accepted sandhi (T3T3, 不+4); 一 override accepted variant; uncertain band; unassessable; missing/null scores; fallback engine.
- `Assessment.TonePerfect`: request building (multipart fields, headers, idempotency key, language/task), response mapping to normalized result, error mapping for all codes, retry behavior with same key on 504/503; use a stub HTTP layer or `Req` test adapter/Bypass if added (otherwise test pure mapping functions + adapter with injected `req_options`/`plug`).
- `Assessment.Fake` + LiveView tests (`test/language_app_web/live/practice_live_test.exs`): render tabs, select word/sentence, simulate assessment_ready with fixture attempt, assert result DOM (`#practice-result`, `#practice-syllable-*`, tone chips, unassessable message), chart element presence with expected data attrs; no real network/audio.
- Controller test for `/practice/assess`: auth required, CSRF, rejects unknown target/oversize/too-many-attempts, returns normalized JSON; `Practice` context tests for persistence.
- `Practice.F0` normalization tests (Hz→semitones, median, range clamping, voiced filtering) mirrored in JS? Keep JS math simple and verify manually against Python reference on fixtures.
- JS hook: manual verification doc (`docs/MANUAL_VERIFICATION.md` additions) + optional JS unit tests if test runner exists (none currently) — prefer small pure functions and test via browser manual steps; at minimum verify in Chrome desktop + iOS Safari + Android Chrome.

### 10.2 Test-key smoke checks (dev/manual, no credits)

- With `TONEPERFECT_API_KEY=tp_test_…`:
  - happy path returns fixture with `test: true`, result UI renders using fixture (expected/heard may be null in fixture — design UI to tolerate null expected/heard, or use a normalised dev fixture adapter in dev instead of real test key).
  - error rehearsal via `TonePerfect-Test-Outcome` header for 402/429/503/unassessable: verify our UI messages/handling.
  - idempotency: same key + same body replays; same key + different body → 409.
- Note: test fixture has `pinyin: null` and `expected/heard: null` in phone rows; the policy/UI must handle null gracefully (and live responses populate them). For UI development without a live key, use a recorded live-like fixture in `Fake` (write from docs example) — do not pretend test-key fixture is real scoring.

### 10.3 Live-key validation (first 50 free credits)

Before shipping to users, with a live key:
1. Run ~20–40 clips: 4 tones × single syllables (妈麻马骂, 买/卖, 汤/糖/躺/烫), words 你好/不是/一起/一个/很好/妈妈/知道/一点儿, sentences with sandhi, plus a few native-speaker and learner recordings (record with our UI/mic). Verify:
   - scores/decision bands and null handling;
   - sandhi: 你好 (expects 3/heard 2 accepted), 不是, 一 words (does TonePerfect flag 一起 heard 4? our override needed?), 3+ T3 chains (纸老虎 etc.);
   - `task` effect (`isolated_word` vs `connected_speech` vs `general`) — check whether correction policy/output differs (docs vs blog discrepancy);
   - pinyin parameter for polyphones (e.g. 行, 长, 重, 还) and whether sending surface pinyin changes anything;
   - latency from Fly region: measure p50/p95 of our server→TonePerfect call; confirm <2–3 s typical; test a >15 s sentence (2 credits) and a >30 s passage behavior;
   - audio formats: WebM/Opus (Chrome), MP4/AAC (Safari), Ogg; check decoding/duration floor;
   - false positives: make sure correct native/learner clips are mostly `no_correction`; record metrics.
2. Decide policy overrides and whether a second provider (SpeechSuper) should be trialled later for scale/cost.

### 10.4 Visualization validation

- Compare client F0 (Pitchy/YIN) against offline `librosa.pyin` on the same recordings; document tolerance (e.g., median absolute error in semitones, voiced-frame agreement); reject obviously wrong points (octave errors) by sanity checks.
- Manual browser checks: playback animation sync (±100 ms), chart renders with no reference contour (canonical fallback), syllable click seeks correctly, reduced-motion mode, missing mic permission, very short/quiet/noisy recordings, iOS Safari.

---

## 11. Costs, limits, scaling

- **TonePerfect**: 1 credit per started 15 s. Plans: $10/2,500 credits, $50/15,000, $150/50,000; unused roll over; 50 free credits on signup (shared daily free cap 1,500); failures/unassessable free.
  - 1,000 word attempts ≈ 1,000 credits = **$4** (Starter).
  - 10,000 attempts/day (~300k credits/mo) exceeds the 50k Scale plan → extra packs / vendor discussion; effective cost roughly **$0.003–$0.004/attempt** at Scale rates. Budget a per-user daily cap and monitor `billing`.
  - A 16–30 s sentence costs 2 credits — encourage short practice sentences; auto-stop recording at ~15 s.
  - Compare later: SpeechSuper ($0.004–0.006/request) + iFlytek (cheaper at volume) behind the same behaviour; Azure for pronunciation/segments if TonePerfect tone quality disappoints. For MVP, TonePerfect is cheap enough for a spike/small cohort.
- **Our extra costs**: negligible compute (client F0); word TTS audio via Azure (existing, cheap); storage for reference contours/small JSON; no audio storage.
- **Rate limits**: 60/min, 2 concurrent per account — enforce a global concurrency gate in the app (e.g., `Task.Supervisor`/`:global`/simple GenServer semaphore) so concurrent users don't trigger 429; per-user limit to prevent abuse; queue bursts gracefully (disable button + retry message). For classroom-scale bursts, vendor says contact them.
- **Latency budget**: TonePerfect median 1.2 s / p90 2.2 s; add upload + network + our DB ~50–200 ms; target total <3 s; use loading states. On slow/long clips, async/polling later.

---

## 12. Risks / open questions

| Item | Notes / action |
|---|---|
| **Test key gives fixed fixture only** | Cannot validate scores/sandhi/latency with it. Get a live key early (50 free credits) for §10.3; use `Fake` adapter for UI dev. |
| **`zh-CN` marked experimental** in `/v1/capabilities` | Vendor supports it with docs, but calibrate on our content; have fallback provider adapter ready; mention caveat in internal docs. |
| **No F0/pitch data** | Chart depends on our client F0; validate accuracy/sync; prepare fallback static canonical guide if F0 fails. |
| **一 sandhi not handled by TonePerfect** | Our policy/accept-set layer must override; verify with live key. |
| **3+ T3 chains & `task` semantics** | Verify live; docs and sandhi blog differ on `task`; accept both groupings where ambiguous. |
| **Half-third / creaky T3 / T2-T3 confusion** | TonePerfect may flag naturally produced half-third; our accept-sets/messaging should be tolerant; don't hard-fail on T3 contour in v1. |
| **False positives on native/correct audio** | Known category failure mode; validate with native clips; prefer `uncertain`/accept variants; don't gate progression. |
| **Browser audio** | iOS Safari MediaRecorder uses Mp4/AAC, not WebM; detect supported MIME (`MediaRecorder.isTypeSupported`), send matching extension; `AudioContext` decode differences; getUserMedia needs HTTPS + permissions-policy fix; echo cancellation/noise suppression can distort pitch — try constraints `{echoCancellation:false, noiseSuppression:false, autoGainControl:true?}` and test. |
| **Latency spikes / 26 s proxy timeout / 2 concurrent** | Retry same idempotency key; show loading; global semaphore; possibly queue/async with polling if usage grows. |
| **Vendor maturity / business continuity** | Small vendor (`toneperfect.app`), self-reported benchmarks; keep `Assessment` behaviour + `Fake`; don't hard-couple DB/UI to TonePerfect JSON; consider SpeechSuper/iFlytek fallback later. |
| **Privacy/compliance** | Learner audio sent to third-party processor; vendor says deleted after scoring; verify terms/privacy; add consent + privacy policy; no audio stored by us; derived contours/scores retention. Children's data (if applicable) requires extra review. |
| **Scale cost** | 15 s rounding + plan credit cap; add budget alerts and per-user caps; model cheaper provider at volume. |
| **Reference audio quality** | Azure TTS may occasionally mispronounce tones; reference contour from TTS could teach wrong contour; validate items, prefer canonical guide where uncertain; native recordings later. |
| **Word audio generation** | Dictionary entries have no audio; needs TTS + boundary timing + storage/Oban; pre-generate HSK 1–3 or lazy generation UX. |
| **Chart accessibility & performance** | SVG + text fallback; `prefers-reduced-motion`; revoke Blob URLs; cancel rAF/animation; cleanup mic tracks. |
| **Pinyin alignment for content** | `sentences.pinyin` is word-level with tone marks; need per-character numeric pinyin for our sandhi/reference; TonePerfect returns per-character pinyin after call; authoring/precompute may need a pinyin library or curated overrides. |

**Open questions to settle in the spike/phase 1:**
1. TonePerfect real behavior on our hard-case list (一, 3+ T3, neutral, half-third, native audio, polyphones).
2. Does `task=connected_speech` vs `isolated_word` change correction policy? (docs vs blog)
3. Client-side F0 accuracy on phone mics; whether a Python sidecar is needed.
4. Reference contour source (canonical templates vs precomputed TTS F0) — visual quality/usefulness test with users.
5. Best flow for word model audio (pre-generate levels vs on-demand + Oban).
6. Whether free MCP `explain_tone_error` yields useful explanation text vs our templates.
7. Exact privacy terms/DPA of TonePerfect and retention of results.

---

## 13. Delivery plan / estimate

Rough order (1 experienced dev, after research):

**Phase 0 — TonePerfect probe & config (1–2 days)**
- Add `TONEPERFECT_API_KEY` config + `.env.example`; `Assessment` behaviour + `TonePerfect` adapter (Req multipart, idempotency, timeout, error mapping); `Fake` adapter; normalizer; a dev script/test (`scripts`/`mix run`) calling `capabilities`, `lint`, and assess with the test key to verify request/path/errors. Update permissions-policy for microphone.

**Phase 1 — Sandhi + word practice backend (3–5 days)**
- `Practice.Sandhi` + tests; migrations `practice_attempts`, `practice_syllable_results`, `practice_reference_contours`; `Practice` context (list words, assess, attempts); `POST /practice/assess` controller; `PracticeLive` word mode with recorder hook; result rendering (text/chips); persistence; rate limiting. Use `Fake` for UI; test-key smoke; then live key checks.

**Phase 2 — Tone chart + sentence practice (5–7 days)**
- Client F0 extractor (Pitchy vendored or inline YIN) + Web Worker/main-thread; SVG chart hook with expected canonical band vs actual curve + playback sync (rAF, playhead, syllable highlight, click-to-seek, reduced motion); sentence mode (sentence selection, mapping TonePerfect words to characters, model audio); sandhi surface display + notes; unassessable/error UX; mobile Safari/Chrome checks.

**Phase 3 — Reference contours, polish, validation (4–6 days)**
- Offline `scripts/pitch_reference.py` + `PrepareItem` Oban job for word audio/reference contours; optional reference F0 line in chart; run live evaluation set (natives/learners/hard cases) and tune policy; privacy policy/terms copy; telemetry/cost alerts; `docs/MANUAL_VERIFICATION.md` update; `mix precommit`.
- ~2.5–4 weeks total to a solid v1, plus calibration iteration.

**Tests/definition of done**
- Sandhi/policy/adapter unit tests green; LiveView tests for word/sentence flows with Fake; controller auth/rate-limit tests; manual browser verification on desktop Chrome + iOS Safari + Android Chrome; live-key validation report with false-alarm/catch counts on our set; no API key or audio logged/stored; `mix precommit` passes.

---

## 14. References (verified 2026-12-18)

TonePerfect:
- API home: https://api.toneperfect.app/
- Docs (auth, test keys, request/response, limits, errors, billing): https://api.toneperfect.app/docs
- Mandarin page (sandhi, per-tone fields, example): https://api.toneperfect.app/mandarin-tone-scoring-api/
- Tone sandhi blog (AUC 0.50 citation; accept-sets; 一 not handled): https://api.toneperfect.app/blog/tone-sandhi-in-pronunciation-scoring/
- How scoring works: https://api.toneperfect.app/blog/how-pronunciation-scoring-works/
- OpenAPI 3.1: https://api.toneperfect.app/openapi.json
- Capabilities: https://api.toneperfect.app/v1/capabilities · Status: https://api.toneperfect.app/v1/status · Terms: https://api.toneperfect.app/v1/terms
- llms.txt (machine overview): https://api.toneperfect.app/llms.txt
- Sample audio: https://api.toneperfect.app/capsule/speech-zh-nihao.ogg · https://api.toneperfect.app/capsule/speech-zh-maishu.ogg
- SDKs: https://api.toneperfect.app/sdk/ · Quickstart: https://api.toneperfect.app/quickstart/
- Free helper: `POST /v1/lint` (no key) · MCP tools incl. `explain_tone_error` (free): https://api.toneperfect.app/v1/mcp

App/repo references:
- `docs/PITCH_TRAINER_RESEARCH.md` (feasibility, alternatives, sandhi rules, costs)
- `AGENTS.md` (Phoenix/LiveView/Tailwind/Elixir conventions; colocated hooks; `Req`; `mix precommit`)
- `instructions.md` (content/pinyin/jieba/TTS architecture; Azure TTS + timings; storage)
- `lib/language_app/content/speech.ex`, `scripts/azure_tts_timing.py` (TTS audio + timings for model audio)
- `lib/language_app_web/components/reader_components.ex` (`.ReaderAudio` colocated hook pattern, `Storage` signed URLs)
- `lib/language_app/rate_limiter.ex` (ETS fixed-window rate limiter)
- `lib/language_app_web/router.ex` (browser pipeline `permissions-policy` currently blocks microphone)
- `lib/language_app/library.ex`, `lib/language_app/vocabulary.ex` (content/context APIs)
