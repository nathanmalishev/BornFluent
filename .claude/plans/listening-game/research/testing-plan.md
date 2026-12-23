# Testing plan research

Unit tests for `LanguageApp.Library.ListeningRounds` (`test/language_app/library/listening_rounds_test.exs`):
- Only published official stories included; drafts and `source: "custom"` excluded.
- Deterministic output for fixed `seed` + `level`; different seeds vary target/options/order; option order deterministic.
- Each round includes target + 3 distractors when corpus is large enough; all option labels unique; target's `en_text` present exactly once.
- Distractors prefer same story/HSK level/similar length/shared tokens where available; no near-duplicate English/Chinese.
- HSK level filter limits rounds; empty/insufficient corpus returns `[]`/fewer options cleanly.
- Round limit respected and generated `question_id`/option ids stable.

LiveView tests (`test/language_app_web/live/listening_game_live_test.exs`):
- Signed-out redirect for authenticated route; signed-in setup screen shows level choices and entry/back link.
- Starting a session pushes URL with seed/level/q; exactly 4 options (or corpus fallback); replay button and audio data attributes (URL/start/end/text); speech fallback when no stored audio.
- Answer correct/incorrect shows feedback, highlights correct/selected option, updates `c` and stays on same `q`; stale `question-id`/duplicate answer ignored via `render_hook`.
- Next advances `q`, clears `picked`, shows summary at end, restart/new seed, change level back to setup.
- Reload/reconnect restoration:
  - `live(current_path)` mid-question restores same round/options/audio and unanswered state;
  - answered URL restores feedback, selected option, score;
  - summary URL restores summary; browser Back to unanswered question clears picked state.
- Canonicalization: invalid `seed`/`level`/`q`/`picked`/`c` and unknown params patch to canonical URL; out-of-range q summary/clamp; invalid picked ignored.
- Empty corpus state when no usable published sentences.
- Vocab page link navigation test (`#listening-game-link` -> `/vocab/listen`).
- Hook lifecycle test for the colocated audio hook (no lifecycle-method instance flags, replay/autoplay/fallback behavior source check or existing pattern).
- Verification commands: `mix format --check-formatted`, focused tests, then `mix precommit`.
