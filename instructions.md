# Mandarin Learning App — Product & Engineering Instructions

> **For future agents:** read this file and `AGENTS.md` in full before planning or changing code. This file is the product/architecture brief. `AGENTS.md` contains the mandatory Phoenix/Elixir/Tailwind conventions (they override generic habits, including in this brief). See `docs/OWNER_TASKS.md` for the human-only setup checklist.

## 1. What we are building

A mobile-first Mandarin Chinese graded-reading app. The learner browses illustrated stories graded by HSK level, reads and listens with synchronized word highlighting, saves vocabulary, and practices with flashcards. A later phase adds user-supplied custom stories (text/photo), AI conversation practice, and generated content at scale.

**Current repo state:** The MVP is implemented (library, reader, vocabulary/flashcards, settings, account/auth, SQLite + Oban, content pipeline, and seeded stories). See `README.md` and `docs/MANUAL_VERIFICATION.md` for the current architecture and verification steps.

**Language scope:** Mandarin Chinese, Simplified first. Tone colors are MVP; Traditional display is deferred to phase 2 (see §10).

## 2. Scope

### MVP (must ship)
- **Library home:** mobile-first list of stories with cover image, title, chapter count, HSK level; filter by HSK level; "Continue" progress state; bottom navigation (Library, Vocab, Settings, Account).
- **Reader:** story/chapter reader with configurable display — Chinese only / Chinese + pinyin / Chinese + English, pinyin mode (off/smart/full), tone colors, font size, theme (light/warm/dark). Audio player: play/pause, previous/next sentence, playback speed, progress; currently spoken word/phrase highlighted in sync; tap a word to see definition/pinyin/HSK level and mark known / needs practice.
- **Accounts:** username + password sign-in, sign-up, logout, protected routes. Use Phoenix 1.8 generated auth conventions or a clean custom implementation; never store plaintext passwords.
- **HSK grading:** every token in a story is linked to a dictionary entry with pinyin, English gloss and HSK level. HSK level filtering and word grading must be data-driven, not hardcoded.
- **Vocabulary + flashcards:** list saved/needs-practice words and run a spaced-repetition review session with scheduling. Track per-user progress on words and stories.
- **Content seed:** enough polished stories to demo every offered HSK level, with audio and timings. The original brief asks for 10 stories per level — start with a smaller verified sample per level, build the pipeline, then scale.

### Extended (later phases — do not let them block MVP)
- **Custom stories from text or photo:** user submits text or a photo of a lesson/vocabulary page; extract Chinese/English words (OCR + parsing); if too few words, ask the user to confirm an HSK level; generate a level-appropriate story that reuses supplied words with deliberate repetition; generate audio.
- **Conversation practice:** a guardrailed AI speaking partner pre-prompted with the story and HSK level; streams/plays speech, respects level, gives gentle corrections. Consider pronunciation feedback (see §3).
- **Bulk content generation:** HSK treemaps/curricula (words, phrases, communication styles, grammar), generated stories per level, audio, cover art.
- **Monetization:** not specified in the brief. Do not build billing until the owner defines it.

## 3. Technical decisions (recommended, with alternatives)

The owner's original preferences are noted where they differ. Do not blindly follow stale choices; verify and document changes.

### App stack
- **Elixir / Phoenix 1.8 / LiveView 1.2**, Bandit, Tailwind CSS v4, esbuild (already scaffolded). Mobile-first responsive web; a PWA manifest/offline caching can come later. Avoid native unless the owner asks.
- **Realtime/UI:** LiveView + streams for lists, colocated JS hooks (`<script :type={Phoenix.LiveView.ColocatedHook}>`, names start with `.`) for audio synchronization, small `<audio>`-driven JS; never inline raw `<script>`.
- **HTTP:** `Req` only (already a dep). Do not add `httpoison`/`tesla`.
- **Background jobs:** Oban for LLM/TTS/OCR/audio generation, imports, and other slow work. Queues per external provider with concurrency limits, retries/backoff, and `unique` jobs for idempotent generation. Never run paid/slow API calls inside a LiveView process.
- **Database (decided):** **SQLite** (`ecto_sqlite3`) + Oban SQLite (Oban ≥ 2.24; SQLite ≥ 3.37). WAL mode, busy timeout, foreign keys ON; separate git-ignored dev/test DB files; runtime `DATABASE_PATH` for production on a persistent volume. Single-node MVP; Postgres only as a future scaling option.
- **Auth (decided):** username + password only; no email required for MVP and no email/password-reset flow initially. Use secure password hashing/session handling; dev email uses Swoosh Local if ever needed.
- **Object storage (decided):** local `priv/static` / `priv/uploads` for development/fixtures; production uses **Cloudflare R2** (slightly cheaper than Tigris: $0.015/GB-month now, $0.0185/GB-month for new plans from Jan 2027, 10 GB free, $4.50/M Class A, $0.36/M Class B, free egress; Tigris is $0.02/GB-month, 5 GB free, free egress and mainly wins on Fly.io integration). **Bucket is private (owner decision):** never expose public objects; generate short-lived presigned GET URLs server-side for story audio/images and presigned PUT URLs for user uploads (TTL e.g. 15 min–1 hour, refreshed on page load). Do not depend on `R2_PUBLIC_BASE_URL`; keep storage access behind one storage module.
- **Deployment (decided):** **Fly.io** with a persistent volume for SQLite and backups (e.g. Litestream to R2). App name remains placeholder `LanguageApp` until branding is chosen; domain TBD.

### Content data (HSK, dictionary, pinyin)
- **HSK list (owner decision):** filter and grade by **discrete HSK levels** (HSK 1, HSK 2, HSK 3, …), one level per story/filter — **no grouped bands and no HSK0/starter band**. Use `ivankra/hsk30` (MIT, 11,092 HSK 3.0 terms) or `drkameleon/complete-hsk-vocabulary` (MIT compilation with HSK 2.0/3.0 levels + frequency) and record the version. Note: the official HSK 3.0 vocabulary list labels levels 1–6 individually and groups 7–9 together (5,636 terms); since the owner wants each level separate, split the 7–9 list deterministically into HSK 7/8/9 (e.g. by frequency/difficulty bands, documented) unless an official discrete 7/8/9 list is adopted. Avoid unlicensed repos (e.g. `krmanik/HSK-3.0` has no license) and GPL lists unless licensing is acceptable.
- **Dictionary/glosses:** **CC-CEDICT** (CC BY-SA 4.0 — attribution and share-alike obligations on derived dictionary data). **Unihan** (Unicode License, permissive with notice) for character readings. Be careful with SUBTLEX-CH frequency data (original site returned 404; redistribution license unclear). Store license/attribution metadata and include an attributions screen/docs.
- **Segmentation + pinyin:** do not rely on LLM tokenization. Use `jieba` (Hex, Rustler NIF over jieba-rs, MIT) for Chinese segmentation, and `hanyutils`/`alchemic_pinyin` or a CC-CEDICT longest-match layer for pinyin. All are 0.x packages — wrap them behind a small module and test edge cases (names, particles, polyphones/多音字). `pinyin-pro` (npm, MIT) via Node sidecar is a fallback.
- **Images/illustrations:** no truly open hand-drawn Chinese library covers this style well. Options: public-domain/CC0 art (Met Open Access, Wikimedia Commons public domain, openclipart), permissively licensed AI-generated art with a consistent style prompt, or commissioned art. If AI-generated, verify commercial terms and avoid non-commercial models (e.g. FLUX dev); track source/license per asset. Icons: Heroicons (already installed) or Lucide/Tabler.

### Audio / TTS (important: word-level timing)
The reader needs timings so highlighting follows the audio. **Architecture:** generate audio and timings at content-authoring time (not on every play), store per-sentence/chunk clips + timing JSON in the DB/storage, and keep a provider-agnostic module behind a behaviour so vendors can be swapped and faked in tests. Prefer sentence-sized clips: simpler, cheaper to regenerate, and easy previous/next navigation. Normalize vendor timings to our own tokenizer's character offsets (Mandarin timing boundaries follow vendor lexicons and may split differently from our tokens).

Options researched (verify current pricing/voice lists before committing — figures are approximate):
- **Azure AI Speech (recommended primary):** best Mandarin voice range and explicit `WordBoundary`/sentence events with text offsets/durations; pay-per-character neural tier with a free monthly allowance. Caveat: word-boundary events arrive via the Speech SDK/WebSocket flow; the plain REST endpoint returns audio only — plan a small Elixir WebSocket client or a sidecar using the official SDK. Simple subscription-key + region auth.
- **Google Cloud TTS (recommended fallback / simplest HTTP):** pure REST; emit SSML `<mark>` before each word and request `enableTimePointing: ["SSML_MARK"]` to get timepoints. Caveats: SSML length caps and SSML characters are billed; verify timepoint support for the exact voice family (e.g. Chirp 3 HD). OAuth service account or key.
- **Amazon Polly (owner's original suggestion):** supports `cmn-CN` with only one Mandarin voice (`Zhiyu`) and speech marks; auth is AWS SigV4/IAM (no simple API key); reasonable cost, but weakest voice variety and timing support must be spiked before relying on it. Keep as an optional provider, not the default.
- **ElevenLabs:** best timing API (character-level alignment returned with audio), but Mandarin quality lags native-tuned vendors and cost is roughly an order of magnitude higher. Do not use for bulk generation.
- **OpenAI TTS:** good voices, simple bearer key, but **no timestamps**; you must add forced alignment (WhisperX/MFA/etc.) — extra pipeline/cost.
- **Edge TTS (unofficial):** free but violates Microsoft ToS, unstable, not production-safe; fixture prototyping only.
- **Self-hosted (Piper/Kokoro/CosyVoice2):** avoids vendor lock-in/cost but Mandarin quality/CPU needs and missing timing APIs make it phase 3. Needs forced alignment if used.

If a chosen provider cannot give reliable timing, add a forced-alignment step (e.g. WhisperX or MFA) producing token timestamps. Do not fake timing by evenly dividing duration.

### LLM / generation / OCR / conversation
- **LLM adapter:** one behaviour/client module over `Req`, configurable provider via env; keep prompts versioned in code; require structured JSON outputs and validate with changesets/JSON schema. Faking the adapter for tests/dev must be easy.
- **Story generation:** supply the HSK level's allowed word inventory, grammar/phrase/style guidance, length, and any user-provided target words. Validate generated text independently: segment with jieba, look up every token, flag out-of-level/unknown tokens, and check repetition requirements. Never display unvalidated LLM output directly in the reader.
- **Provider choice (decided):** **DeepSeek** for cost. Base URL `https://api.deepseek.com` is OpenAI-compatible (Anthropic format also at `/anthropic`); model `deepseek-flash` supports JSON output, tool calls, and vision, covering story generation and later OCR/structuring. Recent pricing ~$0.15/M input (cache miss), $0.003/M cached input, $0.60/M output off-peak (doubled at peak); verify at `api-docs.deepseek.com`. Keep the adapter provider-neutral so the verifier can use a different model/provider for independence.
- **Automated content verification (owner decision):** no native-speaker/human review gate. Every generated story must pass an **AI verifier pass** (independent prompt, ideally a different model/provider) checking Mandarin grammar/naturalness, pinyin, translation, HSK-level compliance, and content safety. Deterministic checks (tokenizer/dictionary/level validation) run first; auto-publish when both pass, store verification results/confidence, regenerate flagged stories. Do not label content as human-reviewed.
- **OCR (phase 2):** DeepSeek vision can handle image → structured `{hanzi, pinyin, english}` in one pass; alternatively a dedicated cloud Vision OCR (Google Cloud Vision / Azure AI Vision) is more trustworthy for rare hanzi. Start with DeepSeek; add OCR vendor only if quality is insufficient.
- **Conversation practice (phase 2):** options are realtime speech-to-speech APIs (OpenAI Realtime / Gemini Live, simpler, higher cost) or streaming ASR + LLM + TTS (Deepgram/Azure STT + LLM + chosen TTS). For Mandarin learners, Azure Speech **pronunciation assessment (`zh-CN`)** is a differentiator worth evaluating. Guardrails: level-appropriate language, story context, no medical/legal advice, refusal/fallback behavior, moderation, and clear disclosure that it is AI.
- **Story images:** if AI-generated, use one provider/key and a fixed style prompt; otherwise curate CC0/public-domain art. Keep image licensing/attribution data.

### Design / UX
- Design feel: dark, warm, calm reading surface; generous type; rounded cards; coral accent; subtle motion. Must also support light/warm themes and large text sizes.
- Mobile-first: bottom nav, safe-area insets, touch targets ≥ 44px, no hover-only affordances, responsive max-width on desktop. Reader audio must work on iOS Safari (playback requires a user gesture; unlock audio on first tap; handle background/phone-call interruptions gracefully).
- Subtle micro-interactions and loading states (e.g. generating audio shows progress via PubSub). Respect `prefers-reduced-motion`; accessible contrast/focus/semantics.
- Keep typography for Chinese readable: appropriate CJK font stack/fallbacks, line-height, pinyin ruby or above-line layout that does not cause reflow jumps when toggled.

## 4. Suggested data model

Adapt as needed; add indexes and DB constraints. Use `mix ecto.gen.migration` for every migration.

- `users`, `users_tokens` / `user_sessions` (auth)
- `dictionary_entries`: `simplified`, `traditional`, `pinyin`, `definitions` (JSON or text), `hsk_level` (nullable), `frequency_rank`, `part_of_speech`, unique on simplified (+ pinyin if polyphonic)
- `stories`: `title_zh`, `title_en`, `description`, `hsk_level`, `cover_image_url`, `status` (`draft`/`published`), `source` (`seed`/`generated`/`custom`), `author_id` (nullable), `published_at`
- `chapters`: `story_id`, `position`, `title`, `audio_url`, `audio_duration_ms`
- `sentences`: `chapter_id`, `position`, `zh_text`, `pinyin`, `en_text`, `audio_url`, `audio_start_ms`, `audio_end_ms`
- `tokens` (or `sentence_tokens`): `sentence_id`, `position`, `surface` (raw text incl. punctuation handling), `dictionary_entry_id` (nullable for names/unknown), `pinyin`, `hsk_level`, `char_start`, `char_end` (offset in sentence), `start_ms`, `end_ms`
- `user_word_progress`: `user_id`, `dictionary_entry_id`, `status` (`new`/`learning`/`known`/`needs_practice`), SRS fields (`due_at`, `interval_days`, `ease_factor`/stability/difficulty, `reps`, `lapses`, `last_reviewed_at`), unique `(user_id, dictionary_entry_id)`
- `user_story_progress`: `user_id`, `story_id`, `chapter_id`/`sentence_id` (last position), `percent_complete`, `completed_at`, `last_read_at`
- `review_logs` (optional): `user_id`, `dictionary_entry_id`, `rating`, `reviewed_at`

Flashcard algorithm: pick one deliberately — SM-2 is simple; FSRS (there may be an Elixir package) schedules better. Keep it behind a module and unit-test interval calculations.

## 5. Application architecture

- Contexts: `Accounts` (users/auth), `Library` (stories/chapters/sentences/tokens/reading progress), `Vocabulary` (dictionary, user word progress, SRS), `Content` (generation/import jobs, TTS, storage), plus external-provider modules (e.g. `LanguageApp.AI`, `LanguageApp.Speech`, `LanguageApp.Storage`) behind behaviours.
- LiveViews: `LibraryLive`, `ReaderLive`, `VocabLive` (or `FlashcardsLive`), `SettingsLive`, `AccountLive`/auth LiveViews. Keep LiveView modules focused; extract pure functions to context modules. Avoid LiveComponents unless there is a strong reason.
- Use `stream/3` for story/vocab lists per `AGENTS.md`; assign small scalar data (filters, current chapter, display prefs). Do not assign unbounded lists.
- Reader audio: render sentence text as spans with `data-start-ms`/`data-end-ms` and token IDs; a JS hook listens to `<audio>` `timeupdate`/`requestAnimationFrame` and toggles an active class; tapping a token pushes a LiveView event. Store reader preferences per user (and mirror to localStorage for instant load). Debounce/avoid re-rendering audio on preference changes.
- Oban workers: `ImportHskWorker`/import mix task, `GenerateStoryWorker`, `GenerateAudioWorker` (per chapter/sentence, unique), `ExtractTextWorker` (OCR), etc. External calls must be idempotent, time-bounded, rate-limited, and use `Req` with sensible retries. Provide a fake/stub provider for dev/test so tests never hit paid APIs.
- Background updates to live UI via PubSub (`Phoenix.PubSub`), not polling where avoidable.

## 6. Content generation pipeline (when built)

1. Seed dictionary + discrete HSK levels from open lists; record licenses/attribution.
2. For each HSK level, build level guidance (allowed words, grammar/phrases/communication styles) and a prompt template.
3. Generate story JSON (title, chapters, sentences, target vocabulary). Validate schema + vocab constraints via jieba/dictionary; retry or flag failures; never publish unvalidated output.
4. Run the AI verifier pass (see §3): grammar/naturalness, pinyin, translation, level compliance, safety. Publish automatically when deterministic checks + verifier pass; otherwise flag for regeneration. No human gate required.
5. Generate TTS per sentence/chunk (or chapter) with word timing; store audio + normalized timings.
6. Generate/attach cover image (CC0/public-domain or commercial-safe AI art) and publish.
7. Keep generation/verification prompts, model names, and costs in code/config; log token/character usage per job for budget tracking.
8. For photo imports: validate file type/size, strip EXIF, OCR, show extracted words to user for confirmation, ask HSK level if needed, then run generation pipeline.

## 7. Coding rules & quality gates

- Follow `AGENTS.md` strictly: Phoenix 1.8 layouts with `current_scope`, `<Layouts.app>`, `<.input>`, `to_form`, Tailwind v4 `@source` imports, no `@apply`, no deprecated `live_redirect`/`live_patch`, no raw `<script>`, streams, `Req`, Ecto/Elixir rules. **Do not run `git commit`, `git push`, or `git add`** unless the user explicitly asks in the current session.
- Run `mix precommit` before declaring work done and fix issues (compile warnings-as-errors, format, tests). Run targeted `mix test test/...` during iteration.
- Tests: ExUnit + Phoenix.LiveViewTest; IDs on key elements; `start_supervised!/1` for processes; no `Process.sleep` (use monitors/`:sys.get_state`); stub external HTTP/TTS/LLM; add unit tests for tokenizer/pinyin/HSK mapping, timing normalization, SRS scheduling, and generation validators.
- Security: secrets only via env/runtime config, never committed (`.env` is git-ignored — see `docs/OWNER_TASKS.md`); validate/sanitize user input and uploads; rate-limit auth and costly generation endpoints; authorization on story/vocab/progress resources; safe HTML rendering; treat user-supplied text as untrusted data in LLM prompts (prompt-injection guardrails); use HTTPS/secure cookies in production.
- Cost/ops safety: cap max tokens/characters, per-user generation quotas, Oban concurrency limits, and provider budget alerts; cache generated assets; ensure jobs fail gracefully with visible admin/status errors.

## 8. Delivery milestones (suggested order)

1. **Foundation:** SQLite migration + Oban SQLite, add Oban, auth, dictionary/HSK import (+ attribution), DeepSeek/Azure provider behaviours with fake implementations, base layouts/mobile nav. Tests green.
2. **Library + Reader MVP:** seed/fixture story + audio + timings; library filters/progress; reader display settings; synchronized highlighting; word tap sheet with save/known/needs-practice; audio controls/speed; progress persistence.
3. **Content pipeline:** LLM story generation + validation, TTS generation + timing normalization, Oban workers, seeded stories per level, draft/publish flow.
4. **Vocabulary/SRS:** vocab screen, flashcard review, scheduling, review history, integration with reader markings.
5. **Polish:** accessibility, offline/PWA considerations, performance, error/empty/loading states.
6. **Extended features:** photo import, conversation practice, bulk curriculum generation, monetization only after owner decisions.

Each milestone should end with `mix precommit` green and a short note of what was verified manually vs. with fakes.

## 9. Human-only tasks (owner)

Many features cannot be completed until the owner supplies accounts/keys or makes decisions. **Do not block early development on these:** build against fakes/fixtures first, then wire real providers. The detailed checklist, recommended providers, env var names, and decision list live in **`docs/OWNER_TASKS.md`**. Summary:

- Accounts/credentials likely needed: DeepSeek LLM API key (also covers vision/OCR); Azure AI Speech key+region (TTS; also usable for later pronunciation assessment); production Cloudflare R2 storage; optional speaking-practice key; image generation key or curated art; Fly.io/domain account. No email provider needed for username/password MVP.
- Decisions: most are now resolved in §10; remaining are final app name/branding, domain, monthly provider budget caps/alerts, and any later Traditional support.
- Local machine: ensure Elixir/Erlang matching `mix.exs` (`~> 1.17`) and run `mix setup`; with SQLite no database server is required.

Never ask the owner to paste secrets into chat or commit them. Ask them to place keys in an untracked `.env`/shell environment/secret manager using the names in `docs/OWNER_TASKS.md`.

## 10. Decided settings (owner, latest)

1. **Database:** SQLite.
2. **HSK:** discrete per-level grading/filtering (HSK 1, 2, 3, …), no grouped bands, no HSK0. Use HSK 3.0; split the official 7–9 list into separate 7/8/9 if no official discrete list is found.
3. **Content licensing:** HSK list (MIT, e.g. `ivankra/hsk30`) + CC-CEDICT (CC BY-SA attribution/share-alike) is acceptable; include attribution.
4. **LLM:** DeepSeek (`deepseek-flash`, OpenAI-compatible API) for cost; supports JSON output + vision. Keep provider adapter neutral.
5. **TTS:** Azure AI Speech primary, voice `zh-CN-XiaoxiaoNeural` (Standard Mandarin), voice/key via env; Google TTS as fallback.
6. **Language display:** Simplified Chinese MVP; pinyin modes, font size, theme, **tone colors in MVP**; Traditional toggle deferred to phase 2.
7. **Content review:** fully automated AI verification pipeline (no native-speaker/human gate). Deterministic vocab/level checks + independent AI verifier; auto-publish on pass, regenerate on fail.
8. **Monetization:** out of scope for MVP.
9. **Auth:** username + password only; no email required for MVP.
10. **Privacy/legal:** general/adult learners (not child-directed); privacy policy, terms, AI disclosure before public launch.
11. **Deployment:** Fly.io + SQLite persistent volume + backups to R2. Storage: Cloudflare R2. App name remains placeholder `LanguageApp`; domain TBD.
12. **Extended feature order:** bulk content generation → text/photo custom stories → conversation practice (pronunciation assessment with conversation work).

Still open: final app name/branding, domain, monthly provider budget caps/alerts, whether to offer Traditional later, public launch timeline.
