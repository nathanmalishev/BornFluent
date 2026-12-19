# Pitch Trainer — Credits, Billing & Pricing Research

**Status:** research / proposal (not implemented) · **Date:** 2026-12-19  
**Scope:** How pronunciation-practice assessments map to TonePerfect vendor costs, and options for charging users via app credits and/or a monthly membership.

## 1. Summary

- TonePerfect charges **1 credit per started 15 seconds** of uploaded audio (up to 8 credits for the 120 s vendor maximum). Failed, silent, or unassessable requests are free.
- Vendor credits cost approximately **$0.004** each on Starter, down to **$0.003** on Scale. A typical successful assessment therefore costs **$0.004–$0.005** (a 15–30 s sentence costs 2 credits).
- This repository has **no user credit wallet, subscription, or payment integration yet**. The only `credits` data currently stored is `practice_attempts.credits`, which records the **vendor-reported** TonePerfect credits per attempt.
- Recommended approach: introduce a local **app credit ledger** decoupled from the vendor balance, and optionally sell a **monthly membership that grants monthly credits + Pitch Trainer access**, with top-up packs and a small starter grant.
- Keep vendor credits and user credits separate: users spend app credits; the app spends vendor credits; successful vendor billing settles the user charge, and failed/unassessable attempts are refunded automatically.

## 2. Vendor cost model (TonePerfect)

From `/v1/terms` captured in the validation research (2026-12-18):

| Plan | Price | Credits | Cost per credit |
|---|---:|---:|---:|
| Starter | $10/mo | 2,500 | $0.004 (0.4¢) |
| Builder | $50/mo | 15,000 | $0.00333 (0.33¢) |
| Scale | $150/mo | 50,000 | $0.003 (0.3¢) |
| Credit packs | $10 / $40 / $100 | 2,500 / 10,000 / 25,000 | ~$0.004 |

Billing rules:

- **1 credit per started 15 s** of audio; 15–30 s = 2 credits; maximum 8 credits at 120 s.
- **Failed / unassessable requests cost 0 credits**: silent audio (`no_audio`), too-short/invalid audio, `different_content`, `incomplete_reading`, 4xx/5xx errors.
- **50 free credits** per new vendor account; shared daily free-pool cap (1,500 credits/day). Our 50 free credits were exhausted during live validation (46) and manual testing (4); a paid plan is required for real scoring.
- Vendor plan credits roll over; extra credit packs are available on paid plans.
- **Fixed minimum:** Starter is a **$10/month plan** (2,500 credits). At low volume, unused credits still cost $10/month, so effective cost is `$10 ÷ attempts used`.
- Plan switch point: move from Starter to Builder once usage exceeds ~15,000 credits/month; Scale above 50,000.
- Our current app recordings (`assets/js/practice.js`) send audio **untrimmed**. Recordings are capped at 15 s for words and 30 s for sentences, so words are always 1 credit when assessable; sentences can be 1 or 2 credits.

## 3. What exists in the repo today

- `practice_attempts.credits` (`lib/language_app/practice/attempt.ex`, migration `20261218060047_create_practice_tables.exs`) stores the vendor-reported credit count per attempt (`integer`), along with `duration_ms` and `raw_result`.
- Telemetry: `language_app.practice.assess.credits` in `lib/language_app_web/telemetry.ex`.
- Cost controls currently in place:
  - Per-user rate limit: 30 assessments / 10 min (`LanguageApp.RateLimiter`, controller/config).
  - Global concurrency gate: max 2 concurrent TonePerfect calls (`LanguageApp.Practice.Concurrency`), matching the vendor’s 2-concurrent-per-account limit.
  - No per-user balance, quota, paywall, subscription, or Stripe integration exists in this worktree.
- Auth is username + password only (no email verification), which matters for abuse of free credits.

## 4. Product models

### Option A — Credit packs / pay-as-you-go (no recurring subscription)

- Users buy credit packs once; assessment consumes credits; failed/unassessable attempts are refunded.
- No subscription lifecycle or recurring webhook complexity.
- Best if Pitch Trainer is an optional add-on and you want to validate demand before investing in memberships.
- Requires a way to buy credits (e.g. Stripe one-time Checkout / payment links) and a paywall/credit display in Practice.

### Option B — Monthly membership grants credits + Pitch Trainer access

- Active subscription unlocks Pitch Trainer and grants a credit allowance each billing cycle.
- Top-up packs cover overages.
- Needs subscription state, renewal grants, cancellation/past-due handling, and idempotent webhook processing.
- Best if the app is moving toward recurring membership revenue.

### Recommended: Hybrid

- **Free starter grant:** small one-time grant (e.g. 10 credits, ~$0.04 cost) so new users can try Practice; keep small until email/account verification exists to limit multi-account abuse.
- **Membership plans:** monthly fee grants credits + access; unused monthly credits expire or roll over with a cap (vendor credits roll over, so purchased credits can be non-expiring).
- **Top-up packs:** one-time purchases for extra credits, available to subscribers and pay-as-you-go users.
- **Access rule suggestion:** Practice is available to anyone with a positive credit balance; a subscription is the convenient way to get a monthly allowance and membership benefits. Alternatively, lock Practice entirely to active subscribers and let them purchase top-ups only while subscribed.

## 5. Proposed local credits architecture

### Credit unit

Map **1 local practice credit ≈ 1 vendor credit**:

| Recording | Local credits reserved | Settled on success |
|---|---:|---|
| Word (≤15 s cap) | 1 | 1 (or vendor-reported credits) |
| Sentence (≤30 s cap) | 2 | 2 if vendor charged 2 (15–30 s), 1 if vendor charged 1 (≤15 s) |
| Silent / too short / `different_content` / provider error | 0 | Reserve released in full |
| Test-key assessment (`tp_test_…`) | 0 | 0 (fixture only; never bill locally) |

Reservations should be settled against the vendor’s response `billing.credits` (persisted to `practice_attempts.credits`), so the user charge always matches actual vendor cost and failed attempts never cost the user a credit.

### Suggested tables

- `credit_wallets` — `user_id` (unique), cached `balance`, timestamps.
- `credit_ledger_entries` — append-only audit trail:
  - `user_id`, `delta` (+/-), `kind` (`grant | purchase | consume | reserve | refund | admin | expire`),
  - `reference_type`, `reference_id` (e.g. `practice_attempt`, `order`, `subscription_cycle`),
  - `balance_after`, `metadata`/`note`, `inserted_at`.
- `billing_plans` (or static config) — `code`, `name`, price, `monthly_credits`, `pitch_trainer_enabled`, active flag.
- `user_subscriptions` — `user_id`, plan code, status (`active | past_due | canceled | ...`), provider subscription id, `current_period_start`, `current_period_end`, cancel-at flag.
- `subscription_credit_grants` — unique `(subscription_id, period_start)` to make monthly grants idempotent against repeated billing webhooks.
- `practice_attempts` additions (optional if ledger references attempt id): `local_credits_reserved`, `local_credits_charged`, `credit_settled_at`.

### Reserve → settle flow

1. Request enters `PracticeController.assess/2` (already validates user, target, audio, rate limit).
2. Check access (enabled/entitled) and sufficient credits; return a normal **local paywall error** (e.g. HTTP 402 / code `practice_credits_exhausted`) before calling the vendor.
3. Generate/obtain idempotency key and create the attempt.
4. Inside a DB transaction, reserve credits (word: 1, sentence: 2) with a conditional balance check (`balance >= amount`); record a `reserve` ledger entry keyed uniquely by `attempt_id`.
5. Call TonePerfect through the existing concurrency gate.
6. On success:
   - `credits = vendor billing.credits` (0–2 for our caps; treat `nil`/test as 0 or configured default).
   - Convert reservation into `consume` for `credits` and `refund` the remainder (`reserved - credits`).
7. On provider error / exception / timeout:
   - Refund the full reservation, mark attempt failed, release credit.
8. A periodic sweep can release stale reservations for abandoned/crashed requests (idempotent).
9. Store both user ledger entries and the vendor `practice_attempts.credits` for COGS reconciliation.

### Concurrency and idempotency

- Reserve in a single DB transaction with a conditional update (`UPDATE ... WHERE balance >= ?`) or Ecto `Multi`; SQLite single-node is sufficient for the current MVP.
- Unique indexes on ledger references (e.g. `(user_id, reference_type, reference_id, kind)`) prevent double charge/refund on retries and webhook replays.
- Keep `Practice.Concurrency` for vendor API limits; it is not a user-balance control.
- Existing per-user rate limit (30/10 min) remains as an additional abuse guard; subscribe monthly credit caps bound spend.

## 6. Integration points

- **New context:** `LanguageApp.Billing` (or `LanguageApp.Credits`) — wallet/balance, ledger, `reserve/3`, `settle/3`, `refund/3`, `grant/3`, `purchase/2`, entitlement checks.
- **`lib/language_app/practice.ex`:** `assess_target/7` is the central flow (`start_attempt` → `Concurrency.acquire` → `Assessment.assess` → `finalize_normalized` / failure logging). Add reserve after `start_attempt` and settle/refund on every success/error branch. Keep billing optional/configurable so unit tests can run without wallets (or provide a test helper that seeds credits).
- **`lib/language_app_web/controllers/practice_controller.ex`:** friendly insufficient-credit response and paywall JSON, distinct from provider `503 practice_unavailable`; never conflate vendor `402 insufficient_credits` with user-balance exhaustion.
- **`lib/language_app_web/live/practice_live.ex` + `practice_components.ex`:** show remaining credits, link to plans/top-ups, update balance after each assessment (via response payload or PubSub/assign update), disable recorder at 0 credits with clear copy.
- **Billing callbacks/webhooks:** idempotent grant on successful purchase; idempotent monthly grant on subscription renewal; revoke entitlement on cancellation/past-due according to product policy. Store event ids to dedupe.
- **Admin/ops:** grant/revoke credits manually; view user ledger; monitor local credits issued vs consumed vs vendor `practice_attempts.credits` to track margin.
- **Terms/privacy:** update membership/credit terms, refund policy for failed assessments, expiry/rollover policy, and payment processor disclosure.

## 7. Pricing examples

Raw vendor cost at Starter = $0.004/credit; assume card processing ~2.9% + $0.30 per transaction (adjust for your processor/taxes). Suggested target is ~60–70% gross margin on vendor + payment costs.

| Plan / pack | Local credits | Vendor cost | Card fee (approx) | Price | Approx. gross margin |
|---|---:|---:|---:|---:|---:|
| Free starter | 10 | $0.04 | n/a | $0 | acquisition cost |
| Subscription | 300/mo | $1.20 | $0.445 | $4.99/mo | ~67% |
| Subscription | 700/mo | $2.80 | $0.59 | $9.99/mo | ~66% |
| Subscription | 1,500/mo | $6.00 | $0.88 | $19.99/mo | ~66% |
| Top-up pack | 100 | $0.40 | ~$0.37 | $2.49 | ~69% |
| Top-up pack | 500 | $2.00 | ~$0.53 | $7.99 | ~68% |

Notes:

- `$10/month` Starter is a fixed minimum; if active usage stays below 2,500 credits/month, total margin must also cover the unused vendor plan fee. With few users, even a small plan covers it, but don’t price a plan whose credits exceed the revenue.
- A 15–30 s sentence costs 2 credits; price/credit math assumes the recorded duration mix stays close to 1 credit average. Consider keeping sentence recording auto-stop at 15 s if you want strict 1-credit predictability, or keep 30 s and settle at 2 credits.
- The vendor’s 50 free credits are one-time validation credits and are already exhausted; production starts from a paid plan or new account trial.
- Re-evaluate pricing after real human usage data (average assessments/user/month, sentence share, abandonment).

## 8. Open decisions

1. **Model:** packs-only (A), membership + credits (B), or hybrid (recommended).
2. **Access policy:** Practice requires active subscription, or any positive credit balance (allowing one-time packs)?
3. **Credit expiry/rollover:** subscription grants expire per cycle vs rollover cap; purchased credits non-expiring.
4. **Starter grant:** amount and anti-abuse gate given username-only auth.
5. **Overage behavior:** block at 0, auto-top-up, or prompt purchase.
6. **Payment provider/structure:** Stripe subscriptions + Checkout vs existing/external billing system; where entitlements live.
7. **Who owns the “credit system”:** whether this app should own the ledger or integrate with a shared account/credit service elsewhere in the platform.
8. **Test/dev behavior:** billing bypass or seeded test credits in `config/test.exs`.

## 9. References

- `docs/PITCH_TRAINER_PLAN.md` (§ cost/rate-limit notes, vendor pricing and rollover)
- `docs/PITCH_TRAINER_VALIDATION.md` (live credit usage: 46 validation credits; costs/latency findings)
- `.claude/plans/pitch-trainer/research/01-toneperfect-api.md` (vendor limits/errors/billing notes)
- `lib/language_app/practice.ex` (`assess_target/7`, `start_attempt`, `finish_attempt`, telemetry)
- `lib/language_app_web/controllers/practice_controller.ex`
- `priv/repo/migrations/20261218060047_create_practice_tables.exs`
