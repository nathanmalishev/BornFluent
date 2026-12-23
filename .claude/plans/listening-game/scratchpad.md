# Listening Game — Research Scratchpad

Feature (revised): Listening game using random story sentences by HSK category. Users hear a sentence clip, type what they heard in English, Chinese, or pinyin, and a DeepSeek grader scores comprehension 0-100 (80+ passing). 10 questions per game. All resumable game state must round-trip through URL query params via `handle_params/3` + `push_patch/2`.

## Concern tracks
- [x] Codebase patterns: existing game/practice LiveViews, navigation, named routes, URL-driven state, styling conventions
- [x] Content/data: story sentence schema, sentence audio retrieval, published-story visibility, English text fields, HSK categories, available fixtures/tests
- [x] DeepSeek grading: existing behaviour/client/fake/prompts/error handling, structured JSON scoring, async task pattern, rate limiter
- [x] Prompt injection / safety: untrusted learner answer framing, output validation, server-side pass threshold, cost/length limits
- [x] LiveView/URL design: route, params (incl. answer/score/history), canonicalization, async grading restoration, round flow, scoring/reset/reload behavior
- [x] Testing plan: ExUnit/LiveViewTest coverage for URL restoration, invalid params, grading, injection, audio, HSK categories

## Decisions
- Route `/vocab/listen`, authenticated, `active_nav={:vocab}`, linked from `/vocab` beside Tone guess (follows existing game placement).
- Session: HSK category `level` required (1..9), exactly 10 rounds (`@round_limit 10`); a level is playable only when its published corpus has >= 10 usable sentences (dev corpus has 34-498 per level). Setup shows each level's count and disables insufficient levels.
- Only published official story sentences (`status == "published"`, `source != "custom"`) with non-empty `zh_text`/`en_text`; seeded shuffle picks 10 unique sentences at the chosen HSK level.
- Answer is free text accepted in English, Chinese characters, or pinyin (with or without tones). Graded by DeepSeek on a 0-100 scale; pass is `score >= 80` computed server-side.
- Grading only sends the correct sentence (`zh_text`, `en_text`) and learner answer to DeepSeek. Static rubric system prompt, JSON-encoded user data, ignore embedded instructions, validate integer score, fail closed on bad output.
- URL params: `level` (1..9), `seed`, `q` (0..10), `a` (current submitted answer), `s` (current score 0..100), `r` (comma-separated prior scores for questions 0..q-1). Pending grading = `a` present without `s`; reload re-triggers grading. Setup screen when no valid session. All canonicalized via `handle_params/3` + `push_patch/2`.
- Grading runs via `start_async` keyed on `{seed, q, a}`; stale results ignored if URL params changed. Rate-limited per user via `RateLimiter`.
- No migrations, schema changes, DB score persistence, or Oban jobs in v1; score/history is URL state.
- Sentence audio may use story narrator voices and speech fallback; word/tone default-voice Iron Law is unaffected.

## Dead ends / deferred
- No public route in v1 (keep authenticated placement consistent with Tone guess; can later move to public live_session).
- No option distractors / multiple choice (replaced by free-text grading).
- No snapshot of sentence IDs in URL in v1 (deterministic seed over current published corpus, same contract as Tone guess); add snapshot only if corpus edits must preserve an old session exactly.
- No long LLM feedback stored in URL; only score/pass state. Answer length capped at 300 graphemes.
