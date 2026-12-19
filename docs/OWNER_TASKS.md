# Owner Manual Tasks & Setup Checklist

This file lists the things **only the owner can do** (accounts, credentials, payments, decisions, licensing approvals). Agents should build against fake/fixture providers first and only need these when wiring real services.

**Security rules:** never paste API keys/tokens into chat, and never commit them to the repo. Put them in an untracked `.env` file (already git-ignored), your shell environment, or a secret manager. Use the env var names below so the app wiring stays predictable. Start with the **MVP required** column; defer the rest.

---

## 1. Quick summary by phase

| Task | Needed for | Required now? | Recommended option | Alternatives |
|---|---|---|---|---|
| Decide SQLite vs Postgres | Foundation | **Decided: SQLite** | SQLite (`ecto_sqlite3`) + Oban SQLite, migration implemented | — |
| LLM API key + billing cap | Story gen / AI verification / OCR | Only before pipeline integration | **DeepSeek API key** (`deepseek-flash`; cheap, JSON output + vision) | Anthropic / Google Gemini / OpenAI |
| TTS account/key | Audio generation (phase 3); fixtures can be pre-made | Only before real audio generation | Azure AI Speech resource (key + region) | Google Cloud TTS service account; AWS IAM for Polly; ElevenLabs (costly); OpenAI TTS (no timings) |
| Object storage bucket | Production audio/images / user uploads | Before production | Cloudflare R2 bucket + S3 API token | AWS S3 + CloudFront; Tigris (on Fly); local disk for dev |
| Transactional email | Optional; auth is username/password only | No (defer) | Postmark / Resend / SendGrid if email is added later | Dev uses Swoosh local mailbox (no account) |
| HSK list + art licensing | Before importing/generating content | **Decision: accepted** | `ivankra/hsk30` (MIT) + CC-CEDICT (CC BY-SA attribution) | `drkameleon/complete-hsk-vocabulary`; art: CC0/public domain or commercial-safe AI |
| Pronunciation/ASR key | Practice word/sentence pronunciation scoring | Before enabling Practice in production | **TonePerfect API** live key (`TONEPERFECT_API_KEY=tp_live_...`; 50 free credits, Starter $10/2,500 credits; test key `tp_test_...` for dev only); review vendor privacy/terms | SpeechSuper/iFlytek (future provider behind `Practice.Assessment`); `Fake` adapter for dev/tests |
| Conversation/ASR key | Conversation practice (later) | No | Azure Speech pronunciation assessment (`zh-CN`); reuse Azure Speech resource | OpenAI Realtime / Gemini Live; Deepgram streaming ASR |
| OCR/vision key | Photo import (later) | No | Reuse DeepSeek vision key | Google Cloud Vision or Azure AI Vision; on-device OCR |
| Image generation key or art curation | Story cover illustrations | Before bulk art | Curate CC0/public-domain art; or AI image provider with commercial terms | openclipart/OpenGameArt/unDraw; commissioned art |
| Hosting + domain/DNS + secrets | Deployment | Before launch | Fly.io (Elixir-friendly) with persistent volume if SQLite | Render / Railway / Gigalixir / Hetzner / Cloud Run |
| Decisions & content review | Throughout | Ongoing | See §4 | — |

---

## 2. Detailed account setup (when needed)

### 2.1 LLM provider (decided: DeepSeek — story generation, AI verification, OCR/structuring)
1. Create a DeepSeek account at `platform.deepseek.com`, add credit, and set a budget alert/spend cap.
2. Create an API key. The API is OpenAI-compatible at `https://api.deepseek.com`; default model `deepseek-flash` (supports JSON output, tool calls, vision). Pricing is low (~$0.15/M input cache-miss, $0.60/M output off-peak; check current rates).
3. Set env vars (future agents should read these, or adapt names in one config module):
   - `LLM_PROVIDER=deepseek`
   - `LLM_API_KEY=...`
   - optional model override `LLM_MODEL=deepseek-flash`
   - optional monthly budget/safety cap vars if the implementation adds them.
4. Keep the key out of git and logs.

### 2.2 TTS provider (audio + word-level timings)
**Recommended: Azure AI Speech.**
1. Create an Azure account/subscription, then an **Azure AI Speech** resource in a region (e.g. `eastasia` or `eastus`; pick one close to users and confirm Mandarin voices available).
2. From the resource, copy **Key** and **Region** (no need for a service account file).
3. Free tier typically includes a monthly character allowance; set a budget alert. Neural TTS is pay-per-character (~$15–16 per 1M chars at last check — verify current pricing).
4. Set:
   - `AZURE_SPEECH_KEY=...`
   - `AZURE_SPEECH_REGION=...`
   - optional `AZURE_SPEECH_VOICE=zh-CN-XiaoxiaoNeural` (or another approved voice)
5. Note for future agents: Azure `WordBoundary` timings require the Speech SDK/WebSocket flow, not the plain REST endpoint.

**Alternative: Google Cloud TTS.**
1. Create a Google Cloud project, enable billing, enable the **Cloud Text-to-Speech API**.
2. Create a service account with the Text-to-Speech User role and download the JSON key **outside the repo** (or create an API key if the chosen endpoint supports it).
3. Set `GOOGLE_APPLICATION_CREDENTIALS=/absolute/path/outside/repo.json` (or `GOOGLE_TTS_API_KEY=...` if using API-key auth).
4. Timings via SSML `<mark>` + `enableTimePointing`; verify support for the chosen voice family and note SSML characters are billed.

**Alternative: Amazon Polly (owner's original idea).**
1. Create an AWS account; do not use root credentials. Create an IAM user with a least-privilege policy allowing `polly:SynthesizeSpeech` (and any needed speech-mark permission).
2. Create an access key for that user and choose a region where `cmn-CN` (`Zhiyu`) is available.
3. Set:
   - `AWS_ACCESS_KEY_ID=...`
   - `AWS_SECRET_ACCESS_KEY=...`
   - `AWS_REGION=...`
   - `TTS_PROVIDER=polly` (once the app supports providers)
4. Caveats: only one Mandarin voice (`Zhiyu`), AWS SigV4 signing (no simple bearer key), and word-mark support for Mandarin must be spiked before relying on it. Recommended primary remains Azure/Google.

**Other options not needing action unless chosen:** ElevenLabs (simple `xi-api-key`; expensive, weaker Mandarin), OpenAI TTS (no timings; requires forced alignment), Edge TTS (free but ToS-violating/unstable — never production), local Piper/Kokoro (no timings; phase 3).

### 2.3 Database (decision + local setup)
- **Decided: SQLite** — no server account or install needed. `ecto_sqlite3`, WAL mode, busy timeout, foreign keys ON, git-ignored dev/test DB files (`language_app_dev.db`, `language_app_test.db` in the project root), production `DATABASE_PATH` (default `language_app_prod.db`). Oban uses its SQLite engine (Oban 2.24+; SQLite 3.37+). Production uses a persistent Fly.io volume + backups (e.g. Litestream to R2). The repo has been migrated from Postgres to SQLite; no owner action required.

### 2.4 Object storage (production / larger assets)
Recommended: **Cloudflare R2** (S3-compatible, zero egress).
1. Create a Cloudflare account; enable R2; create a bucket (e.g. `your-bucket-name`).
2. Create an R2 API token with Object Read & Write scoped to that bucket.
3. Set (names finalizable by implementation):
   - `R2_ACCOUNT_ID=...`
   - `R2_ACCESS_KEY_ID=...`
   - `R2_SECRET_ACCESS_KEY=...`
   - `R2_BUCKET=...`
   - (private bucket — no public base URL needed; `R2_PUBLIC_BASE_URL` can be left blank/removed; the app will use presigned GET/PUT URLs)
4. Alternatives: AWS S3 + CloudFront, Backblaze B2, or Tigris if deployed on Fly.io. For dev, local disk is fine and no account is needed.

### 2.5 Email (optional — auth is username/password only)
- Decided: no email required for MVP. Dev uses Swoosh Local at `/dev/mailbox` — no setup.
- If email is added later: choose Postmark, Resend, SendGrid, or SMTP, verify the sending domain (SPF/DKIM), and set `MAIL_FROM`/SMTP or API-key env vars.

### 2.6 Optional (extended features)
- **OCR / vision:** reuse the DeepSeek API key from §2.1 (`deepseek-flash` supports vision). Add Google Cloud Vision or Azure AI Vision only if OCR accuracy proves insufficient.
- **Conversation practice:** Azure Speech (already created in §2.2) covers pronunciation assessment; for streaming ASR/realtime add a Deepgram or OpenAI Realtime/Gemini Live key if that architecture is chosen. Set `STT_API_KEY` / `REALTIME_API_KEY` as needed.
- **Image generation:** if generating cover art, open a provider account with commercial-use terms (e.g. Google Gemini image, OpenAI image, BFL/Replicate for FLUX schnell — avoid non-commercial FLUX dev). Set `IMAGE_API_KEY`. Otherwise, no key needed: owner/future agent curates CC0/public-domain art and records attribution.

### 2.7 Hosting / deployment (before launch)
1. Choose host (Fly.io recommended for Phoenix; or Render/Railway/Hetzner/etc.), create account, add payment method.
2. Register/point a domain and configure DNS.
3. Provide production secrets via host secret manager: `SECRET_KEY_BASE`, `PHX_HOST`, `PHX_SERVER=true`, `DATABASE_PATH` (pointing at the persistent volume), plus the provider keys above. Never commit production secrets.
4. Attach a persistent volume for the SQLite DB and set up backups (e.g. Litestream to R2/S3).
5. If deploying from CLI, owner may need to run `flyctl auth login` (or equivalent) and add deploy tokens.

### 2.8 TonePerfect pronunciation assessment (Practice)
1. Create a TonePerfect account at `https://toneperfect.app/` and generate an API key (no card required for the 50 free credits; Starter plan is $10/mo for 2,500 credits; 1 credit per started 15 s; failed/unassessable requests are free). Set a budget/usage alert in the vendor dashboard.
2. Review the vendor privacy policy and terms (`https://toneperfect.app/privacy`, `https://toneperfect.app/terms`) and confirm data-processing/retention terms before enabling Practice for learners. The app sends learner recordings to TonePerfect for scoring, does not store audio server-side, and stores derived scores/feedback/attempt metadata; TonePerfect deletes audio after scoring and retains results up to 24 h for idempotent retries. If legal review cannot approve TonePerfect, the provider boundary (`LanguageApp.Practice.Assessment`) allows switching later, or keep Practice disabled.
3. For local dev/wiring use a **test key** (`tp_test_...`, fixed fixture, 0 credits, never real scoring) in the untracked `.env` as `TONEPERFECT_API_KEY=...`; for production set a **live key** (`tp_live_...`) with `flyctl secrets set TONEPERFECT_API_KEY="tp_live_..."`. Optional `TONEPERFECT_BASE_URL` override. Never commit or paste keys; keys are never logged.
4. Optional word model audio reuses the Azure Speech resource in §2.2 (`AZURE_SPEECH_KEY`/`AZURE_SPEECH_REGION`) via Azure TTS REST; if omitted, word Listen is hidden and practice still works. Optional dev-only reference pitch contours require `pip install librosa numpy` in a dev venv (not production); see `scripts/README_PITCH_REFERENCE.md`.
5. Before launch, complete the live-key validation matrix in `.claude/plans/pitch-trainer/mini-plans/09-live-key-validation.md` (real scoring/sandhi/latency/false-alarm checks; test keys cannot validate scoring). Use `TONEPERFECT_TEST_OUTCOME` in dev/test only to rehearse 402/429/503 UX. **Status 2026-12-18:** live-key TTS/seed matrix executed and recorded in `docs/PITCH_TRAINER_VALIDATION.md` (46 entries, 42 credits + 4 post-tuning spot-check credits = 46 of 50 free credits used; 4 remain). Still requires owner native/learner recordings, real-device Chrome/Android/iOS manual matrix, and privacy/terms sign-off before launch.
6. Rollback: `PRACTICE_ENABLED=false` (or removing `TONEPERFECT_API_KEY`) disables Practice recording/assessment safely; keep this documented in the release checklist (`docs/DEPLOYMENT.md`).

---

## 3. Local machine checklist

- Elixir ~> 1.17 (with compatible Erlang/OTP) installed; `mix`, `node` not required by current esbuild/tailwind setup (they download binaries).
- Run `mix setup` after dependencies/config are settled. SQLite needs no database server.
- For any `.env` keys: export them in your shell or use direnv/a loader. Future agents may add `.env` loading (e.g. dotenvy) or `config/runtime.exs` reads. `.env` is git-ignored.
- Optional: `flyctl`/deploy CLI login, GitHub CLI if the owner wants repo/branch operations (agents will not commit or push without explicit instruction).

---

## 4. Decisions (owner answered)

1. **Database:** SQLite (migration implemented).
2. **HSK:** discrete per-level grading/filtering (HSK 1, 2, 3, …), **no grouped bands and no HSK0**. HSK 3.0 list; split official 7–9 into separate 7/8/9 deterministically unless an official discrete list is found.
3. **Content licensing:** accepted — MIT HSK list (`ivankra/hsk30`) + CC-CEDICT (CC BY-SA attribution/share-alike); include attribution. Illustration source: prefer CC0/public-domain or commercial-safe AI art.
4. **LLM/TTS vendors:** LLM = **DeepSeek** (`deepseek-flash`) for cost; TTS = **Azure AI Speech** primary, Google TTS fallback. Budget caps/alerts still to be set by owner.
5. **Voice & accent:** Standard Mandarin, starting voice `zh-CN-XiaoxiaoNeural`; other voices later.
6. **Language display:** Simplified MVP; pinyin modes, font size, theme, **tone colors in MVP**; Traditional toggle deferred to phase 2.
7. **Content review:** **fully automated** — no native-speaker/human gate. Deterministic checks + independent AI verifier (grammar, pinyin, translation, HSK compliance, safety); auto-publish on pass, regenerate on failure.
8. **Monetization:** out of scope for MVP.
9. **Auth:** username + password only; no email required for MVP.
10. **Privacy/legal:** general/adult learners (not child-directed); privacy policy, terms, AI disclosure before public launch.
11. **Deployment:** Fly.io + SQLite persistent volume + backups to R2; storage default Cloudflare R2. App name placeholder `LanguageApp`; domain TBD.
12. **Extended feature order:** bulk content generation → text/photo custom stories → conversation practice (with pronunciation assessment).

Still open: final app name/branding, domain, monthly provider budget caps.

---

## 5. Ongoing owner tasks

- Rotate/revoke any key that is accidentally exposed.
- Monitor provider dashboards/budget alerts (LLM tokens, TTS characters, storage/egress).
- Spot-check AI-verified stories/audio occasionally for quality; failures should trigger regeneration via the automated verifier.
- Review/approve changes to content licenses or attribution requirements.
- Provide new credentials when adding a new provider; never in chat.

---

## 6. Verification notes for future agents

- Do **not** call real paid APIs in tests or CI; use fake providers and committed fixtures.
- Before committing to a TTS vendor, run a small spike in dev to confirm Mandarin timing output format (Azure `WordBoundary`, Google SSML timepoints, or Polly speech marks) against our tokenizer and iOS Safari playback.
- Pricing/feature claims above are approximate from 2025–2026 research; verify current vendor docs/pricing before purchase or architecture commitment.
