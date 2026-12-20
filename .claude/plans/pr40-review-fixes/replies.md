# PR #40 — exact reply drafts (NOT POSTED)

> Post only after fixes are committed/pushed and explicit posting approval is given. Resolve only after separate approval.

1. **PRRT_kwDOWW0Hzs7GmPFK** (`assets/js/tone_chart.js:50`)
   Fixed: failed contour promises are now evicted from `CONTOUR_CACHE` when fetch/extraction resolves with an error, so replay/remount retries while successful and in-flight results stay shared. Verified with `mix assets.build`.

2. **PRRT_kwDOWW0Hzs7GmPFP** (`assets/js/tone_chart.js:117`)
   Fixed: renamed the boolean state flag to `isDestroyed` and updated all reads/writes. `destroyed()` remains the LiveView lifecycle callback and performs listener/animation cleanup.

3. **PRRT_kwDOWW0Hzs7GmPFS** (`lib/language_app_web/live/practice_live.ex:275`)
   Fixed: `move_item/2` now rejects negative target indexes before `Enum.at/2`. Added a regression test that a stale/second Previous at the first item does not wrap to the last item. Verified with `mix test test/language_app_web/live/practice_live_test.exs`.

4. **PRRT_kwDOWW0Hzs7GmPFT** (`lib/language_app_web/live/practice_live.ex:281`)
   Fixed: `.PitchRecorder` tracks target changes and cancels/discards an active capture when `data-target-id` changes, and uploads use the captured recording context rather than the new item config. Also aborts applying a response if the target changed while uploading.

5. **PRRT_kwDOWW0Hzs7GmPFV** (`lib/language_app_web/live/practice_live.ex:324`)
   Fixed: chart payloads now include `attempt_id`; `.PitchChart` associates local recording/contour with the attempt ID and clears local playback/curve when a restored attempt differs, while preserving it when only `details` changes. Updated practice tests assert `attempt_id` in the pushed chart payload.

6. **PRRT_kwDOWW0Hzs7GmPFY** (`lib/language_app_web/live/practice_live.ex:573`)
   Fixed: the header position is rendered only when `@item_count > 0`, while mode/HSK summary stays visible. Added empty-set assertion ensuring `1/0` is not shown.

7. **PRRT_kwDOWW0Hzs7GmPFc** (`lib/language_app_web/live/practice_live.ex:787`)
   Fixed: `#practice-feedback-region` is internally scrollable (`overflow-y-auto overscroll-contain`) in both collapsed and expanded states, keeping Details/Retry/Next/No-score and the summary reachable on short mobile viewports without page scroll.

8. **PRRT_kwDOWW0Hzs7GmPFe** (`lib/language_app_web/live/practice_setup_live.ex:303`)
   Fixed: Setup preserves an explicitly saved microphone even when permission-limited enumeration omits it (shown as a selectable option), and choosing Default clears the stored ID. `.PitchRecorder` now falls back to the default input when an exact saved device is unavailable and clears the stale preference.

9. **PRRT_kwDOWW0Hzs7GmPFf** (`lib/language_app_web/live/practice_setup_live.ex:331`)
   Fixed: `.PracticeMicSetup` tracks pending request tokens and a pending state before awaiting `getUserMedia`. Stop/destroy/retest invalidates the token, stops late or superseded streams, and prevents overlapping requests from starting multiple meters.

10. **PRRT_kwDOWW0Hzs7GmPFg** (`lib/language_app_web/live/tone_guess_live.ex:1037`)
    Fixed: both `.ToneSwipe` and `.SentenceAudio` track the previous answered state and restart the prompt (stopping comparison/speech audio first) when transitioning from answered to unanswered, including browser Back transitions. Partial sentence answers and unrelated DOM updates do not restart playback.

11. **PRRT_kwDOWW0Hzs7GmPFh** (`lib/language_app_web/live/tone_guess_live.ex:1284`)
    Fixed: My-Words sessions now store a sorted snapshot of participating dictionary entry IDs in the URL (`words` param) and rebuild rounds from that snapshot. Added a regression test that saving a new tone pair before reloading a completed summary keeps the original 1-question summary instead of mutating the session.

12. **PRRT_kwDOWW0Hzs7GmPFi** (`lib/language_app/content/word_audio.ex:257`)
    Fixed: `link_seed_audio!/1` now uses a conditional update that only sets `audio_url` when it is still NULL/blank and returns the actual affected-row count, so concurrently written URLs are preserved and skipped rows are not counted. Updated tests cover preserving existing audio and idempotent zero-count relinking.

13. **PRRT_kwDOWW0Hzs7GmPFk** (`lib/language_app/vocabulary/sentence_rounds.ex:138`)
    Fixed: sentence candidates resolve the token's contextual reading from `sentence.pinyin` via `Pinyin.syllables_from_text_and_pinyin/2` and build the base/distractors from that reading. Ambiguous tokens are excluded. Added a test for `我还来。`/`还` using `hái` instead of the linked `huán` dictionary reading.

14. **PRRT_kwDOWW0Hzs7GmPFn** (`priv/repo/migrations/20261220000410_default_continuous_reading_true.exs:7`)
    Fixed: migration `up/0` is now a no-op preserving persisted `continuous_reading` values, including explicit `false` opt-outs. Schema/defaults still provide `true` for users without a row. Added a migration regression test.

15. **PRRT_kwDOWW0Hzs7GmPFo** (`scripts/generate_tone_pools.py:60`)
    Fixed: `tones/1` now lowercases NFC-normalized pinyin before `TONE_MAP` lookup. Added Python unit coverage (`Éyǔ` → `(2, 3)`) and regenerated `priv/data/tone_pools.json` from the generator.

16. **PRRT_kwDOWW0Hzs7GmPFq** (`scripts/generate_tone_pools.py:361`)
    Fixed: `expert_pair/3` now compares syllable-aware segmental forms before accepting a pair, rejecting `余额`/`曰` and `巨额`/`倔`-style mismatches while preserving valid neutral-tone pairs. Added Python and Elixir pool tests and regenerated `tone_pools.json` (100 words per level).

17. **PRRT_kwDOWW0Hzs7GmPFs** (`test/language_app_web/live/tone_guess_live_test.exs:387`)
    Fixed: the restart test no longer requires independent random draws to differ. It asserts `q=0`, absence of `picked`/`c`, reloadable unanswered arena, and no feedback state.

## Review summary — non-resolvable architecture findings
- **Release seed-audio publication:** `Release.sync/1` now defers standalone word-audio linking on R2 until `Release.sync_seed_assets/1` completes `SeedAssets.sync!` successfully (fail-closed). `Library.get_word_audio/1` verifies storage availability via `Storage.exists?/2` and falls back to legacy sentence audio; missing clips are repaired by `GenerateWordAudioWorker`. Tests cover failed sync (no link), successful sync (link), and playback fallback.
- **Continuous-reading migration:** addressed in thread `PRRT_kwDOWW0Hzs7GmPFn` (migration preserves explicit opt-outs).
