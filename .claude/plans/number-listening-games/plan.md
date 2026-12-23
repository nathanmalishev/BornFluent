# Number Listening Games (Food-Hall Numbers + Spot Your Number)

## Goal

Add two number-focused modes to the listening game:

1. **Numbers listening practice** — a numbers-only subset of the listening game where the learner hears a spoken number (order/table number, 3–5 digits) and writes it using digits, Chinese characters, or pinyin. It must accept the legitimate spoken variants of longer numbers.
2. **Spot Your Number (Bingo-style)** — the learner is shown a target number, then hears a randomized sequence of numbers (random length/timing, target appears at least once / optionally more than once). They must tap only when their number is heard. Tapping on a distractor or missing the target window loses the round/streak.

Existing sentence listening game (`/vocab/listen`) and all its URL-driven resume behavior stay intact.

## Assumptions (confirm or adjust)

- Numbers are Mandarin Chinese, standard China Mandarin.
- Number ranges by difficulty:
  - **Easy**: 1–99 (e.g. 7, 42)
  - **Medium**: 100–999 (105, 240, 999)
  - **Hard**: 1000–9999 + 5-digit order/table numbers (1050, 2048, 12050)
- Variants accepted/used for TTS:
  - `105` = 一百零五 / 一零五
  - `200` = 二百 / 两百
  - `1001` = 一千零一
  - `1100` = 一千一百 / 一千一 (colloquial)
  - `12050` = 一万二千零五十 / 一二零五零 (digit-by-digit)
  - For the bingo-style game, TTS may read a number using any valid variant, so recognition cannot rely on one fixed character string.
- Default Spot Your Number round: 1 target, 4–12 total numbers, random gaps 0.8–2.0s, hit window covers target clip duration + ~450ms grace. Wrong tap or missing the window ends the run (or decrements 3 lives — pick one; plan assumes 3 lives unless changed).
- Audio uses `LanguageApp.Content.Speech`, default Mandarin voice `zh-CN-XiaoxiaoNeural`, cached in `LanguageApp.Storage` under a deterministic key so the same number/variant is never synthesized twice.
- No LLM grading for numbers; all grading/validation is deterministic server-side.

## Architecture Decisions

- New domain module `LanguageApp.Numbers` (or `LanguageApp.Listening.Numbers`) owns:
  - number→Chinese-reading conversion and variant generation
  - parsing learner answers (digits / Chinese numerals / pinyin) back to integer value
  - deterministic round/sequence generation from seed
  - target/hit-window validation for Spot Your Number
- New audio cache module `LanguageApp.Content.NumberAudio`:
  - canonical key `seed/audio/numbers/<sha256(zh_text, voice)>.mp3`
  - all clips are pre-generated ahead of time by `mix content.generate_number_audio` using Azure Speech and stored under the seed asset tree (synced to R2 by `SeedAssets`)
  - runtime `ensure_url(zh_text, opts)` only looks up/returns signed URLs for pre-generated clips; no lazy synthesis and no browser SpeechSynthesis fallback
- New LiveViews rather than bloating `ListeningGameLive`:
  - `/vocab/listen/numbers` → `NumbersListenLive` (feature 1)
  - `/vocab/listen/numbers/spot` → `NumberSpotLive` (feature 2)
  - Both authenticated under existing `/vocab` scope; `/vocab/listen` setup gains a “Numbers” entry card/link.
- URL/query-param driven state (Iron Law):
  - Feature 1 params: `level`, `seed`, `q`, `a`, `ok`/`s` (graded result), `o` (ordered round item ids/values snapshot), `m` (optional progress summary), canonicalized through `handle_params/3` + `push_patch/2`.
  - Feature 2 params: `level`, `seed`, `r` (round index), `seq` (sentence number sequence snapshot or deterministic `seed+r` plus generated sequence id), `phase` (`ready|playing|result`), `taps`, `result` (`won|lost|timeout`), `lives`. `push_patch` on every state transition. Reload during `playing` restarts current round playback from the start with the same sequence; `result`/score persists in URL.
- Reuse `ListeningGameLive`’s colocated audio playback pattern or extract a shared `NumberAudioHook` external hook in `assets/js` (decide during implementation; avoid inline raw `<script>`).

## Phase 1 — Number domain + audio cache

- [x] [elixir] Create `LanguageApp.Numbers` with `to_chinese/2` (standard/colloquial/digit-by-digit variants), `parse_answer/1` (digits, Chinese numerals including `两`, pinyin tone-less), `normalize_number/1`, and range metadata. — implemented `li/language_app/numbers.ex` with `build_round/3`, `spot_round/3`, `judge_spot/2`
- [x] [elixir] Add `variants_for(number, style)` and deterministic `generate_number_sequence(seed, opts)` (target index, distractor list, clip gaps, variants).
- [x] [elixir] Add exhaustive unit tests for 0–9999 + 5-digit numbers, variant spellings, digit-by-digit readings, answer parsing, and malformed input.
- [x] [elixir] Create `LanguageApp.Content.NumberAudio` with deterministic Storage key, `Storage.exists?` cache check, `Speech.synthesize/2` (default voice), `Storage.put/3`, signed URL; injectable adapter/storage for tests. — added `li/language_app/content/number_audio.ex`; added `exists?/2` to Local storage adapter
- [x] [elixir] Test NumberAudio pre-generated lookup and missing-clip errors using `Speech.Fake` and local storage; ensure generation tests use the fake adapter and runtime never synthesizes.
- [x] [elixir] Add `mix content.generate_number_audio` pre-generation task for all catalog readings; tests cover generation/skip behavior. (Superseded the earlier optional Oban prewarm idea.)

## Phase 2 — Numbers listening practice (feature 1)

- [x] [liveview] Add `NumbersListenLive` at `/vocab/listen/numbers`, linked from `/vocab/listen` setup. — `lib/language_app_web/live/numbers_listen_live.ex`, route added
- [x] [liveview] Build setup by difficulty (`Easy/Medium/Hard`), 10 rounds per session, seeded snapshot `o` so reload/reconnect restores exact items and progress.
- [x] [liveview] Build question UI: play/replay number audio, text input accepting digits/Chinese/pinyin, immediate deterministic feedback showing correct number, accepted variants, and pinyin.
- [x] [liveview] Persist/encode all resumable state (`level`, `seed`, `q`, `a`, `ok`, `o`) in URL via `handle_params/3`; canonicalize invalid params; test reload/reconnect/back-forward.
- [x] [liveview] Add summary screen with score, restart, change level, back to listening hub.
- [x] [js] Add audio playback hook that plays the pre-generated number clip only; missing audio shows a retry error instead of browser SpeechSynthesis.
- [x] [test] Add LiveView tests for grading (digits, Chinese variants, pinyin, wrong answers), audio URL presence, URL restoration, and empty/error states.

## Phase 3 — Spot Your Number / Bingo-style game (feature 2)

- [x] [elixir] Add deterministic sequence builder for Spot Your Number: target number, distractor numbers from same level, target occurrence count (1+), random total count, random gaps, per-clip variant text; expose clip schedule `[%{number, zh_text, start_ms, end_ms, target?}]`.
- [x] [elixir] Add server-side validation `judge_submission(sequence, payload)` where client sends `clip_index` + `offset_ms` (or `elapsed_ms`) and server checks target window with grace tolerance; return `:correct | :wrong_number | :too_slow | :too_early`.
- [x] [elixir] Tests for sequence determinism, target always present, variant generation, hit-window boundaries, too slow, false positive, early tap, and repeated target occurrences.
- [x] [liveview] Add `NumberSpotLive` at `/vocab/listen/numbers/spot` with states: ready → playing → result; target displayed prominently (`Your number: 204`), Start/Replay button, large “That’s me!” button, lives/streak, feedback (“Heard 204 — correct!”, “That was 207”, “Too slow: you missed 204”). — `lib/language_app_web/live/number_spot_live.ex` with 3 lives, 5 rounds, URL phase/r/lives/result
- [x] [liveview] Encode all resumable state in URL (`level`, `seed`, `r`, `seq`, `phase`, `result`, `lives`, `taps`), canonicalize through `handle_params/3`; reload during playback restarts same sequence; result persists.
- [x] [js] Add playback hook that plays sequence clips with schedule gaps, exposes current clip index/elapsed time on tap, emits event with timing; stops on navigation/destroy; supports replay.
- [x] [liveview] Server records round outcome (win/loss/lives) and advances next round via `push_patch`; no trust in client for correctness.
- [x] [test] LiveView tests for each state transition, false tap loss, timeout loss, correct tap win, lives decrement, URL restoration/reload, stale async/audio event handling.

## Phase 4 — Integration, polish, verification

- [x] [liveview] Update `/vocab/listen` setup with clear “Numbers” entry card and links to both number modes; keep sentence HSK categories unchanged.
- [x] [liveview] Add navigation/breadcrumbs between listening hub and both number modes; mobile tap targets and keyboard support (Space/Enter for Spot Your Number).
- [x] [test] Add regression tests ensuring existing sentence listening game URL params and behavior are unchanged (existing `listening_game_live_test.exs` stays green).
- [x] [docs] Update listening-game moduledocs / README notes for new routes and URL params.
- [x] [verify] Run `mix format`, `mix test test/language_app/numbers_test.exs test/language_app/content/number_audio_test.exs test/language_app_web/live/numbers_listen_live_test.exs test/language_app_web/live/number_spot_live_test.exs test/language_app_web/live/listening_game_live_test.exs`, then `mix precommit`.

## Open Questions

1. Spot Your Number loss rule: single wrong/missed tap ends the whole game, or 3 lives then game over?
2. Should the target appear once per sequence, or sometimes multiple times (harder mode)?
3. Should Number listening practice also track “recently heard” history like sentence listening, or is seeded non-repeating-per-session enough?
4. Audio generation: decided to pre-generate all number clips offline with Azure (`mix content.generate_number_audio`); runtime never synthesizes.
5. Should number answers accept pinyin (`yi bai ling wu`) as well as digits/Chinese characters? Plan assumes yes with deterministic parser.
