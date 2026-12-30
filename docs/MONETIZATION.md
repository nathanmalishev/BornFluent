# Monetization — AI Credits, Costs & Pricing Proposal

**Status:** proposal (not implemented) · **Date:** 2026-12-30  
**Goal:** keep the app and mobile app free/open, break even on hosting, and make heavy AI usage self-funding through prepaid **AI credits**.  
**Scope:** web app (`bornfluent.app`), mobile app (`language_device`: iOS, Android, mobile web), and the shared `/api/v1` backend. (F-Droid is out of scope — the source-available license is not F-Droid-eligible; see §6.)

---

## 1. Recommendation (short version)

1. **Keep everything that has no marginal AI cost free forever**: bundled/offline reading, audio playback (pre-generated), flashcards/SRS, tone guesser, listening *audio*, number games, community browsing, sync, word saves. This matches the open-source/offline-first positioning and costs ~nothing to serve.
2. **Meter only on-demand AI with one shared credit wallet** (the existing `users.credits`, already used by custom stories and shown on web + mobile):
   - Custom story generation — **1 credit per word token** (already implemented; default 90 credits).
   - Speaking/pitch assessment (TonePerfect) — **4 credits per started 15 s** (word: 4, sentence: 4–8; server-side duration caps of ≤15 s for words and ≤30 s for sentences enforced before reservation/calling the provider; settles to vendor-reported credits × 4, full refund on failed/unassessable).
   - AI listening grading — **1 credit per graded answer** (refund on provider failure). Offline/local grading stays free.
   - Dictionary definition lookup — free (already capped, mostly resolved from local CC-CEDICT; negligible cost).
3. **No subscription in v1.** Sell **prepaid credit packs** via Stripe on web and IAP on iOS/Android. Credits are account-scoped, non-expiring, and shared across web + mobile. Add a subscription only if users ask for it later.
4. **Keep the small signup grant** (currently 150 credits). Worst-case cost of burning a free grant on the most expensive feature (Practice) is ~$0.15, so username-only signups are not a meaningful abuse vector once Turnstile/IP rate limits stay in place.
5. **Keep vendor budget alerts + kill switches** (`PRACTICE_ENABLED`, etc.) and log actual provider usage so pricing can be re-tuned after real data.

At light usage, ~$25/month total COGS at 100 MAU (~$86/month at 1,000 MAU). That is covered by ~6 paying users out of 100 (or ~19 out of 1,000) at $4.99/pack — i.e. roughly 2–6% conversion, and heavy users pay for themselves through their own credit consumption.

---

## 2. What can cost money today (current structure)

| Feature | Provider | Current charge to user | Free/abuse exposure |
|---|---|---|---|
| Custom story generation (web + mobile) | DeepSeek (generate + verify) + Azure TTS | 1 credit/word, reserved then settled; refunds failed requests | Safe — already credit-gated; 150 free signup credits |
| Story verifier / regeneration | DeepSeek (`deepseek-v4-pro`) | included in story credits | Bounded retries (max 3 validation attempts, up to 2 regenerations) |
| Listening answer grading (web + mobile) | DeepSeek (`grade_answer`) | **none — unlimited except 30/5 min rate limit** | Main free-AI exposure |
| Speaking/pitch assessment (web + mobile) | TonePerfect ($10/mo Starter, 2,500 credits; ~$0.004/credit) | **none — unlimited except 30/10 min rate limit + 2 concurrent** | Largest free-AI exposure; also a fixed $10/mo floor |
| Word definition lookup | DeepSeek (batched) | free | Tiny; local CC-CEDICT first, 5-attempt cap per entry |
| Standard story generation | mix tasks / admin | internal only | Owner-controlled |
| Pre-generated story audio, word clips, covers | Azure TTS (one-time) | free | Fixed ~$0.33 for all 11,008 word clips; seed stories already generated |
| Hosting / storage | Fly.io + Cloudflare R2 | free | Fixed monthly infra |

Key takeaway: **custom stories are already metered; the two unmetered AI loops are Listening grading and Practice assessment.** A single account can currently spend up to ~$6/day on listening and ~$17/day on TonePerfect at the rate-limit ceiling. Metering those two is the core of the plan.

---

## 3. Estimated unit costs

Planning assumptions (verify against current vendor price sheets; using conservative standard/off-peak blend):

- **DeepSeek:** ~$0.15–0.27 / M input tokens (cache-miss), ~$0.60–1.10 / M output tokens; planning at the higher end.
- **Azure Speech TTS:** ~$15 / 1 M characters.
- **TonePerfect:** Starter $10/mo = 2,500 credits; ~$0.004 per vendor credit; failed/unassessable requests are free; 1 creditor started 15 s (word ≤15 s = 1 credit, 15–30 s sentence = 2 credits).
- **Fixed monthly:** Fly.io shared-cpu-1x 512 MB + 2 GB volume + R2 + domain ≈ **$6–10/mo**; + TonePerfect Starter **$10/mo** while Practice is enabled. **≈ $16–20/mo total fixed.**

| Action | Typical tokens / units | Estimated COGS |
|---|---:|---:|
| Custom story, default 90 word tokens | Gen input ~5–15k (vocab list, cached), output ~2–6k; verifier ~4k in / ~2k out; ~1.5× retry factor; TTS ~150–250 chars + ~50 word clips | **$0.01–0.03** (plan **$0.02**) |
| Custom story, max 500 word tokens | Output/TTS scale ~4–5×; input similar | **$0.05–0.10** (plan **$0.08**) |
| Listening answer grade | ~500 in / ≤512 out, 1 retry possible | **~$0.0005–0.001** |
| Practice assessment (word) | 1 vendor credit | **$0.004** |
| Practice assessment (sentence) | 1–2 vendor credits (≤15 s / 15–30 s) | **$0.004–0.008** |
| Word definition lookup batch | Batched, only missing CC-CEDICT words, 5-attempt cap | negligible (<$0.01/user/mo) |
| One-time word audio backfill | 11,008 words × ~2 chars | ~$0.33 total (one-time) |

Notes:
- DeepSeek input caching matters a lot: the HSK allowed-vocabulary block is large but identical per level. Keep it stable/prefix-first so cache hits keep story cost at the low end.
- `StoryLength` allows 24k–32k output tokens per generation (reasoning headroom). Monitor actual `usage` from responses and add telemetry; if many stories hit the max, tighten the output budget.
- Azure TTS for custom stories is small because it is per-character and only per story; practice word audio is generated globally once and reused.

---

## 4. Light-usage cost scenarios

Assumptions: light learner = ~1.5 custom stories/mo, ~25 AI-graded listening answers/mo, 20% of users try Practice for ~15 assessments/mo. Fixed cost includes the $10/mo TonePerfect plan.

| Monthly COGS | 100 MAU | 1,000 MAU |
|---|---:|---:|
| Custom stories (1.5/user × $0.02) | $3.00 | $30.00 |
| Listening grades (25/user × $0.0007) | $1.75 | $17.50 |
| Practice (20% × 15 × $0.006) | $1.80 | $18.00 |
| Word lookups / misc | $0.05 | $0.50 |
| Fixed infra + domain + R2 | ~$8.00 | ~$10.00 |
| TonePerfect Starter floor | $10.00 | $10.00 |
| **Total** | **~$25/mo** | **~$86/mo** |

Break-even in $4.99 web packs (net ~$4.55 after Stripe 2.9% + $0.30):
- 100 MAU: **~6 packs/mo** (~5.5% of users).
- 1,000 MAU: **~19 packs/mo** (~1.9% of users).

Mobile store sales net less (Apple/Google 15% for most small developers): $4.99 → ~$4.24 net; still only ~6–7 packs/mo at 100 MAU.

If Practice is disabled until credit revenue exists, fixed cost drops to ~$8/mo and break-even drops to ~2 packs/mo. A simple gate worth considering: Practice requires purchased credits (or a small trial), so the $10/mo vendor floor is always paid by someone who has already paid.

**Worst-case abuse math (why metering caps losses):**
- Unlimited listening at the 30/5 min limit ≈ 8,640 grades/day ≈ **$4–6/day**.
- Unlimited Practice at the 30/10 min limit ≈ 4,320 word assessments/day ≈ **$17/day**.
- With metering, an account with only the 150 free credits can burn at most **~$0.15** (all on Practice) or **~$0.03** (all on stories) before hitting the paywall. Every additional dollar of AI spend requires a purchase.

---

## 5. Pricing

### Credit packs (recommended v1)

| Pack | Web price (Stripe) | Net after fees | Mobile IAP (App Store / Play) | Net at 15% store fee |
|---|---:|---:|---:|---:|
| 500 credits | $4.99 | ~$4.55 | $4.99 | ~$4.24 |
| 1,500 credits | $12.99 | ~$12.31 | $12.99 | ~$11.04 |
| 5,000 credits | $39.99 | ~$38.41 | $39.99 | ~$33.99 |

- Do not sell packs below ~$4.99: fixed card fees ($0.30 + 2.9%) destroy small top-ups.
- Credits are **non-expiring, account-level, shared across web + mobile**. No separate web vs mobile balances.
- Optional later: monthly membership ("Plus") at $4.99/mo = 600 credits, $9.99/mo = 1,500 credits, auto-renewing. Add only after real usage shows demand; it requires subscription state, renewal grants, cancellation/past-due handling and recurring IAP products. The existing proposal in `docs/PITCH_TRAINER_CREDITS_BILLING.md` covers the ledger/subscription architecture if needed.

### Credit rates (what a user pays per action)

| Action | Credit charge | Revenue at practical pack price (~$0.01/credit) | COGS | Gross margin |
|---|---:|---:|---:|---:|
| Custom story | 1 / word token (default 90 credits) | ~$0.90 | ~$0.02 | ~98% |
| Practice word (≤15 s) | 4 credits | ~$0.04 | $0.004 | ~90% |
| Practice sentence (15–30 s) | 8 credits (settle down to 4 if ≤15 s) | ~$0.08 | $0.008 | ~90% |
| AI listening grade | 1 credit | ~$0.01 | ~$0.0007 | ~93% |
| Word definition lookup | free | — | negligible | — |

Why 4 credits per TonePerfect credit: (a) covers variable cost with a ~10× margin that also funds the $10/mo fixed vendor floor, (b) keeps the 150-credit free grant to a worst-case ~$0.15 vendor cost, (c) leaves the $4.99 pack usable for ~125 word assessments without encouraging unlimited free Practice.

Existing custom-story pricing (1 credit/word) is kept for backward compatibility and existing UI copy. It is already extremely profitable; the main constraint on stories is retry variance, not margin.

### Signup grant

- Keep **150 free credits** for now (matches existing tests/docs and lets a new user try one default story + a handful of Practice tries).
- Watch free-grant COGS in the first months; if signup abuse appears, lower to 50–100 credits or restrict free-grant credits from Practice first. Add verified email/device checks only if abuse actually shows up.

---

## 6. Purchasing across web + mobile (and source-available licensing)

| Surface | Mechanism | Notes |
|---|---|---|
| Web (`bornfluent.app`) | **Stripe Checkout** one-time payment + webhook | Cheapest fees; supports cards/wallets. Hosted Checkout avoids PCI scope. |
| Mobile web (Capacitor web build) | Same Stripe Checkout | Same-origin mobile web has no store fee. |
| iOS app | **Apple In-App Purchase** (consumable credit packs) via StoreKit | Required by App Store rules for digital credits. Apple Small Business Program (15%) if eligible, otherwise 30%. |
| Android (Play) | **Google Play Billing** consumable products | Required for digital credits on Play. 15% on first $1M/year. |
| F-Droid | **Not supported** — the source-available license is not F-Droid-eligible | Drop F-Droid distribution; keep the build docs only as reference. |
| Self-hosters | Own DeepSeek/Azure/TonePerfect keys + admin credit grants | Personal/non-commercial self-hosting is permitted by the license; the hosted AI service is what's paid for. |

Implementation notes:
- **Web:** create Checkout Session with `metadata.user_id` + pack SKU on an authenticated billing endpoint; handle `checkout.session.completed` in a signature-verified webhook; grant credits idempotently keyed by Stripe checkout session/event id. Include `payment_intent`/session id in a `credit_purchases` (or ledger) table with a unique index so replays never double-grant.
- **Mobile:** use a managed wrapper (RevenueCat is the lowest-effort option) or native StoreKit/Play Billing plugins to validate receipts and fire a webhook to the Phoenix backend keyed to the learner's user id. Product IDs per pack; consumable products for credits. Refresh `/api/v1/me` credits after purchase. Do not direct iOS/Play users to web checkout inside the app (store anti-steering rules).
- **Idempotency and audit:** add a lightweight append-only credit ledger or minimum `credit_purchases` table (provider, provider_payment_id unique, user_id, credits, amount, currency, created_at). The current `users.credits` integer balance can remain the fast-path cached balance. Existing reservation/settlement logic for custom stories stays; make Practice and Listening follow the same reserve → settle/refund pattern (refund on provider error; Practice refunds failed/unassessable vendor attempts).
- **Licensing (decided: owner-monetized source-available, NOT OSI open source):** the product is the owner's paid offering; others must not charge for it, host a competing paid service, or sell clones. This is incompatible with Apache-2.0 / MIT / AGPL-3.0 (all grant commercial use rights). **Implemented in both repos:** the *BornFluent Source-Available License 1.1* (`LICENSE`) with personal/non-commercial use only and explicit bans on commercial use, redistribution, paid/hosted third-party services, clones, app-store distribution, and trademark misuse; `TRADEMARK.md` (BornFluent name/logo/icon/domain reserved); `CLA.md` (contribution license to the Owner for relicensing/commercial use); README + mobile legal page updated; F-Droid submission marked not eligible. The Owner retains unrestricted commercialization rights and may sell separate commercial licenses.
  - **Existing public history caveat:** `BornFluent` (this repo) is currently **BornFluent Source-Available License 1.1** and public on GitHub, and `BornFluentApp` already carries the custom no-charge license. Earlier published versions were released under **Apache License 2.0**; those rights already granted for published versions cannot be revoked for existing copies/forks. Relicensing applies going forward; the real moat is the hosted backend + provider keys + credit ledger + brand/trademark + store listings, not the client code. Keep all paid AI calls server-side (never bundle provider keys in the mobile app). If exclusivity matters more than public source visibility, make future backend development private or keep only the client/self-host shim public.
  - **F-Droid:** a non-commercial/source-available license is not eligible for F-Droid (it requires a free-software license and no anti-features). Choose between F-Droid distribution and exclusivity; they cannot both hold. The current `docs/FDROID_SUBMISSION.md` already flags this eligibility issue.

---

## 7. Cost/abuse guardrails

Keep/extend what already exists:
- Per-user rate limits: auth 5/IP + 3/username; listening 30/5 min; practice 30/10 min; global TonePerfect concurrency 2.
- Credit check happens **before** calling any provider; failed/unassessable attempts refund automatically.
- Enforce Practice recording-duration limits server-side before reserving credits (≤15 s word, ≤30 s sentence; reject longer audio before reserving or calling TonePerfect) so the reservation always covers the maximum accepted billable duration. Settlement must debit atomically with a nonnegative balance guard (`credits >= amount`) and never allow `users.credits` to go negative.
- `PRACTICE_ENABLED=false` emergency kill switch (existing) — add equivalent flags for listening grading / custom stories if not already env-configurable.
- Vendor budget alerts and monthly spend caps (DeepSeek, Azure, TonePerfect) — owner task; also set a conservative Fly/R2 alert.
- Add lightweight usage telemetry (`prompt_tokens`, `completion_tokens`, TTS chars, vendor credits) per feature so ACTUAL cost can be compared with this model after a month.
- Keep Turnstile on web signup and IP/username limits on mobile signup; the largest free-grant exposure is Practice ($0.15/account), so consider requiring a paid pack to unlock Practice if abuse appears.
- Monitor failed custom-story retry loops (refunded to users but still cost tokens); bound retries and alert on high failure rates.

---

## 8. Suggested implementation order

**Phase 1 — Web monetization + metering (smallest revenue path)**
1. Add `credit_purchases`/ledger table(s) and billing context functions: `grant/3` (idempotent on provider id), `reserve/3`, `settle/3`, `refund/3`, `balance/1`.
2. Stripe Checkout endpoint(s) + signature-verified webhook; config env vars (`STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, price IDs). Success/cancel URLs back to `/account` or `/custom`.
3. Credit UI: balance, buy-pack buttons, pricing/terms copy; replace "ask an administrator to add credits" with a "Buy credits" link on web and mobile.
4. Meter Practice: first enforce server-side duration caps in both Practice endpoints (≤15 s word / ≤30 s sentence, rejecting over-limit audio before any reservation or TonePerfect call) so the reservation covers the maximum billable duration accepted by the endpoints; then reserve 4 credits (word) / up to 8 (sentence) before calling TonePerfect, settle to vendor `billing.credits × 4` with an atomic nonnegative balance guard (never let `users.credits` go negative), and refund on error/unassessable. Add credits-exhausted response (402 / `practice_credits_exhausted`) and UI states.
5. Meter mobile/web listening grade: 1 credit per graded answer; refund on provider failure; map to `insufficient_credits` envelope and update mobile UI.
6. Tests: ExUnit coverage for reserve/settle/refund, idempotent webhook replays, insufficient credits never calling providers, Practice settlement by vendor credits, listening refund, and URL/LiveView state where relevant (per Iron Laws).

**Phase 2 — Mobile store purchases**
1. Add RevenueCat (or native StoreKit/Play Billing) consumable packs in `language_device/app`, product IDs matching backend SKUs.
2. Backend receipt-validation/webhook endpoint keyed to the authenticated user; idempotent grant; refresh `/me`.
3. Mobile web / native builds: no F-Droid distribution; credits bought on web must appear after login on Android/iOS.
4. Tests for purchase → grant → balance refresh, plus contract tests for insufficient-credit errors on custom/practice/listening routes.

**Phase 3 — Optional, only with demand**
- Monthly membership (Stripe subscriptions + auto-renewable IAP) with monthly credit grant; reuse the same ledger/entitlement machinery.
- Referral/social or a small supporter tier if users want to fund the project without consuming credits.

---

## 9. Open decisions for owner

1. Confirm pack prices ($4.99 / $12.99 / $39.99) and whether 500 credits (~125 word Practice assessments or ~5 default stories) feels right.
2. Confirm credit rates: 4 credits per TonePerfect vendor credit and 1 credit per listening grade.
3. Do we gate Practice to accounts with purchased credits (or a small trial), or let free grant credits accumulate? (Recommended: keep shared credits; revisit if signup abuse appears.)
4. Billing provider: Stripe direct for web + RevenueCat for mobile, or RevenueCat for all? (Recommended: Stripe on web, RevenueCat on mobile.)
5. License: **Decided and implemented** — BornFluent Source-Available License 1.1 + `TRADEMARK.md` + `CLA.md` in both repos; F-Droid dropped. Remaining question: whether to keep the public backend repo public (prior Apache-2.0 versions stay forkable regardless) or move future backend work private.
6. Whether to run a subscription now or keep it packs-only until usage data exists.

---

## 10. References

- `lib/language_app/accounts/user.ex` — `users.credits`, 150 signup credits.
- `lib/language_app/custom_stories.ex` — existing reserve/settle/refund for custom stories (1 credit/word).
- `lib/language_app/content/deepseek.ex`, `lib/language_app/content/workers/*`, `lib/language_app/content/listening_grader.ex` — DeepSeek usage.
- `lib/language_app/practice.ex`, `lib/language_app/practice/assessment.ex` — TonePerfect assessment flow.
- `docs/PITCH_TRAINER_CREDITS_BILLING.md` — vendor terms, reserve/settle architecture, subscription design.
- `docs/PITCH_TRAINER_RESEARCH.md` / `docs/PITCH_TRAINER_VALIDATION.md` — TonePerfect pricing and live credit usage.
- `docs/DEPLOYMENT.md` — Fly.io + R2 + secrets, budget/kill-switch notes.
- `../language_device/docs/MOBILE_API_PLAN.md`, `.../FDROID_SUBMISSION.md` — mobile contract and F-Droid constraints.
