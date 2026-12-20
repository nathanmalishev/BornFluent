# PR #40 Review Fixes & Comment Responses

**Status:** Planned — waiting for approval
**Source:** PR #40 unresolved review threads + review summary
**Branch:** `fixes` (rebased on `main`)
**Scope:** Fix all 17 unresolved inline findings and the actionable review-summary finding, add regression tests, verify, then draft/post replies and resolve threads under the PR review approval gates.

> Every review finding is mapped below. No finding is silently omitted. If any heavy-lift task is deferred, it must be explicitly marked deferred with user approval.

---

## Findings coverage map

| Finding | Thread / source | Plan task |
|---|---|---|
| Failed pitch graph cached forever | `PRRT_kwDOWW0Hzs7GmPFK` | 1.2 |
| `Destroyed()` hook method overwritten by boolean | `PRRT_kwDOWW0Hzs7GmPFP` | 1.1 |
| Previous navigation wraps to last item | `PRRT_kwDOWW0Hzs7GmPFS` | 2.1 |
| Recording uploads against new item after navigation | `PRRT_kwDOWW0Hzs7GmPFT` | 1.5 |
| Restored attempt paired with wrong local recording | `PRRT_kwDOWW0Hzs7GmPFV` | 1.6 |
| Empty set displays `1/0` | `PRRT_kwDOWW0Hzs7GmPFY` | 2.2 |
| Closed feedback region clips controls | `PRRT_kwDOWW0Hzs7GmPFc` | 2.3 |
| Setup mic display / saved preference desync + recorder fallback | `PRRT_kwDOWW0Hzs7GmPFe` | 1.3 |
| Late/overlapping `getUserMedia` test streams | `PRRT_kwDOWW0Hzs7GmPFf` | 1.4 |
| Back to unanswered doesn't restart prompt | `PRRT_kwDOWW0Hzs7GmPFg` | 3.1 |
| My-Words session list unstable across reload | `PRRT_kwDOWW0Hzs7GmPFh` | 3.2 |
| Word audio upsert race overwrites concurrent URL | `PRRT_kwDOWW0Hzs7GmPFi` | 4.1 |
| Sentence blanks use wrong contextual pronunciation | `PRRT_kwDOWW0Hzs7GmPFk` | 4.3 |
| Migration overwrites saved continuous-reading opt-outs | `PRRT_kwDOWW0Hzs7GmPFn` | 4.4 |
| Uppercase accented pinyin missed in tone extraction | `PRRT_kwDOWW0Hzs7GmPFo` | 5.1 |
| Expert pool accepts different syllable structures | `PRRT_kwDOWW0Hzs7GmPFq` | 5.2 |
| Restart test relies on random seeds differing | `PRRT_kwDOWW0Hzs7GmPFs` | 3.3 |
| Release publishes standalone audio refs before playable confirmation | Review summary architecture finding | 4.2 |

---

## Phase 1 — Practice chart/recorder JS reliability

- [x] **1.1 [liveview][js] Fix `ToneGuessChart` lifecycle flag (Major)** — Renamed boolean to `isDestroyed`; `destroyed()` lifecycle restored.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFP` (`assets/js/tone_chart.js:117`)
  - Rename boolean state from `this.destroyed` to `this.isDestroyed` throughout `ToneGuessChart`.
  - Keep `destroyed()` as the callable LiveView lifecycle method.
  - Verify no remaining reads/writes of `this.destroyed` as a boolean.
  - Verification: `mix assets.build`; focused hook lifecycle check/manual browser if available.

- [x] **1.2 [js] Evict failed pitch-contour cache entries (Minor)** — Failed contour promises are evicted from `CONTOUR_CACHE`; success/in-flight sharing kept.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFK` (`assets/js/tone_chart.js:50`)
  - In `contourForUrl`, remove the cached promise when fetch/extraction resolves to a failure (`fetch_failed` or equivalent).
  - Keep sharing successful results and in-flight requests; preserve cache size bounds.
  - Add/extend a minimal testable helper or Node check for retry-after-failure behavior.
  - Verification: `mix assets.build`; targeted test/check; manual replay check.

- [x] **1.3 [liveview][js] Synchronize microphone setup preference and add recorder fallback (Minor)** — Setup keeps saved device visible/resettable; recorder falls back to default on unavailable exact device.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFe` (`lib/language_app_web/live/practice_setup_live.ex:303`)
  - Let choosing “Default microphone” explicitly clear `practice_mic_device_id` even when Default is already displayed.
  - Do not discard a valid saved device ID solely because permission-limited `enumerateDevices()` omitted it; represent/retain the saved preference safely.
  - In `PitchRecorder.startRecording`, if an exact `deviceId` fails with `OverconstrainedError`/device-not-found, fall back to an available input and surface the fallback instead of leaving Record permanently broken.
  - Add LiveView assertions for default/saved preference markup/attributes if server-visible; add JS/manual verification notes.
  - Verification: `mix assets.build`; focused setup/practice tests; manual mic scenario check.

- [x] **1.4 [liveview][js] Invalidate pending microphone test requests (Major)** — Added request tokens/pending state and late-stream track cleanup in `.PracticeMicSetup`.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFf` (`lib/language_app_web/live/practice_setup_live.ex:331`)
  - Introduce a request token/generation in `.PracticeMicSetup` before `await getUserMedia(...)`.
  - On Stop, retest, or `destroyed()`, invalidate the pending token; if an old request resolves, stop all tracks and return without creating the meter.
  - Prevent overlapping Test clicks from starting multiple streams.
  - Verification: `mix assets.build`; setup LiveView tests; manual permission-prompt/destroy check.

- [x] **1.5 [liveview][js] Cancel/discard recording when practice item changes (Major)** — Recorder discards active capture when target changes; upload uses captured target context.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFT` (`lib/language_app_web/live/practice_live.ex:281`)
  - In `.PitchRecorder`, track the target ID/context at capture start; when the observed `data-target-id` changes during recording/processing, cancel and discard the capture without uploading.
  - Keep the normal Stop-before-upload path attached to the unchanged target.
  - Prefer explicit captured target ID in upload as defense-in-depth (never score old audio against new item).
  - Add regression test coverage where possible (hook/context markup + JS check/manual flow).
  - Verification: `mix precommit` targeted practice tests; `mix assets.build`; manual nav-during-record check.

- [x] **1.6 [liveview][js] Pair restored attempts with their own recording/contour (Minor)** — Chart payload now includes `attempt_id`; local recording/contour cleared on attempt mismatch and kept on details toggle.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFV` (`lib/language_app_web/live/practice_live.ex:324`)
  - Include the attempt ID with the `pitch_chart`/recording context (e.g. chart data/event payload) and tag local `recording`/`actualContour` with their attempt ID.
  - When a different attempt is restored via navigation/Back, clear local recording controls and extracted curve; keep them when only `details` changes.
  - Disable Play recording when local blob does not match the restored attempt.
  - Add LiveView test asserting attempt ID is present in chart payload/markup and details toggle preserves it.
  - Verification: focused practice LiveView tests; `mix assets.build`; manual Back/forward check.

---

## Phase 2 — Practice LiveView mobile/navigation

- [x] **2.1 [liveview] Bound Previous navigation at first item (Minor)** — Bounded `move_item/2`; regression test confirms Previous at first item does not wrap.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFS` (`lib/language_app_web/live/practice_live.ex:275`)
  - In `move_item/2`, compute target index and explicitly reject `< 0` before `Enum.at/2`.
  - Add regression test: rapid/double `prev_item` from first/second item never jumps to last.
  - Verification: `mix test test/language_app_web/live/practice_live_test.exs`.

- [x] **2.2 [liveview] Hide item position for empty sets (Minor)** — Position only rendered when `item_count > 0`; empty test asserts no `1/0`.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFY` (`lib/language_app_web/live/practice_live.ex:573`)
  - Render position `current / count` only when `@item_count > 0`; keep mode and HSK summary visible.
  - Add test for empty level asserting no `1/0` and empty-state still shows summary.
  - Verification: focused practice LiveView test.

- [x] **2.3 [liveview] Keep feedback controls reachable on short mobile viewports (Major)** — Feedback region is internally scrollable in both states; controls remain reachable.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFc` (`lib/language_app_web/live/practice_live.ex:787`)
  - Make `#practice-feedback-region` scrollable internally in both collapsed and expanded states (`overflow-y-auto overscroll-contain`), while keeping the page itself fixed/one-screen.
  - Ensure compact summary, Details toggle, Retry, Next, and No-score message remain reachable without page scrolling.
  - Recheck spacing/heights at 568×320 and 320×568; adjust `min-h`/shrink allowances if needed.
  - Update tests to assert scrollable feedback region in both states and controls remain rendered.
  - Verification: focused practice tests; manual mobile viewport check.

---

## Phase 3 — Tone guesser prompts, session stability, tests

- [x] **3.1 [liveview][js] Restart prompt when returning from answered to unanswered (Minor)** — Both tone-guess hooks track previous answered state and restart prompt on answered→unanswered.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFg` (`lib/language_app_web/live/tone_guess_live.ex:1037` + sentence hook ~1183)
  - Track previous answered state in both `.ToneSwipe` and `.SentenceAudio`.
  - On transition `answered=true` → `answered=false`, stop comparison audio and start prompt playback (including sentence mode after playback ended).
  - Do not restart on partial sentence answers or unrelated DOM updates; preserve normal fresh-mount behavior.
  - Add focused regression coverage where testable (hook attrs/state transition), plus manual Back/forward verification.
  - Verification: tone guesser LiveView tests; `mix assets.build`; manual browser check.

- [x] **3.2 [liveview] Stabilize My-Words session list across reload (Minor, Heavy lift)** — My-Words sessions encode sorted entry ID snapshot in URL `words` param; test covers vocab change at summary reload.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFh` (`lib/language_app_web/live/tone_guess_live.ex:1284`)
  - Add a stable session/list identity to the URL (recommended: resolved round source snapshot/fingerprint, e.g. entry IDs for `:my_words` and identical behavior for other sources).
  - When `handle_params/3` rebuilds rounds, detect a changed list; prefer restoring the original list/fingerprint, or if no longer available show an explicit restart/state-changed screen rather than silently resuming different questions.
  - Keep reload/reconnect restoring the exact screen/score when the list is unchanged.
  - Add tests: complete My-Words summary, add/remove saved word, reload summary URL → still completed summary or explicit restart, never silently question 2 of 2.
  - Verification: focused tone guesser tests; full tone guesser suite.

- [x] **3.3 [test] Remove flaky seed-difference assumption in restart test (Minor)** — Restart test now asserts cleared `picked`/`c` and unanswered reload.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFs` (`test/language_app_web/live/tone_guess_live_test.exs:387`)
  - Assert restart clears `picked` and `c` and reloaded question is unanswered.
  - If differing seed is a product requirement, enforce deterministically in generator/handler and test deterministically; otherwise do not require independent random draws to differ.
  - Verification: focused restart test.

---

## Phase 4 — Data integrity: word audio, migration, sentence context

- [x] **4.1 [ecto] Make seed-audio linking conditional in the SQL update (Minor)** — Seed-audio linking updates only blank `audio_url` rows and returns actual affected count.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFi` (`lib/language_app/content/word_audio.ex:257`)
  - Replace blanket `on_conflict: {:replace, [:audio_url]}` with a conditional update that only sets `audio_url` when the current column is null/blank.
  - Return/use actual affected-row counts so skipped entries are not reported as linked.
  - Add regression test for existing and concurrently-set URLs plus blank entries.
  - Verification: `mix test test/language_app/content/word_audio_test.exs test/language_app/release_test.exs`.

- [x] **4.2 [ecto][release] Do not publish unplayable standalone audio references (Review architecture finding)** — R2 linking deferred until successful seed asset sync; playback fallback and worker repair added; tests cover failure/success and playback fallback.
  - Source: PR #40 review summary architecture finding (not an inline thread)
  - Audit `LanguageApp.Release.seed!` / `WordAudio.link_seed_audio!/1` / Library & Flashcards resolution path.
  - Ensure references are only persisted/preferred when the playable object contract is satisfied (verify configured storage/object or fail closed), or guarantee playback falls back to legacy sentence audio when the standalone clip is missing.
  - Propagate/record background upload/link failures instead of treating the endpoint as healthy while references are unplayable; ensure `GenerateWordAudioWorker` can repair missing clips when appropriate.
  - Add regression tests for missing R2/upload object and successful fallback/recovery.
  - Verification: `mix test test/language_app/release_test.exs test/language_app/content/word_audio_test.exs test/language_app_web/live/flashcards_live_test.exs`.

- [x] **4.3 [ecto][liveview] Use sentence-context pronunciation for blank distractors (Minor)** — Sentence blank candidates use `Pinyin.syllables_from_text_and_pinyin/2` context; ambiguous tokens excluded; polyphonic test added.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFk` (`lib/language_app/vocabulary/sentence_rounds.ex:138`)
  - In sentence candidate/blank selection, resolve contextual pinyin from the sentence context (e.g. align `sentence.pinyin` by token/char offsets) before building base/tone signatures and distractors.
  - If contextual reading cannot be resolved for a polyphonic/ambiguous token, exclude that token from blank selection rather than teaching the wrong reading.
  - Add regression test with `下次我还来你家。` / `还` (`hái`, not `huán`) and ensure valid sentence rounds still generate.
  - Verification: `mix test test/language_app/vocabulary/sentence_rounds_test.exs`.

- [x] **4.4 [ecto] Preserve explicit continuous-reading opt-outs in migration (Major)** — Migration no-op preserves explicit `false`; regression test added.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFn` (`priv/repo/migrations/20261220000410_default_continuous_reading_true.exs:7`)
  - Remove the unconditional `UPDATE user_settings SET continuous_reading = 1`; rely on schema/defaults for users without settings rows.
  - Document why existing persisted `false` values remain unchanged.
  - Add migration regression test proving a saved `continuous_reading: false` remains false while a new/absent settings row defaults to true.
  - Verification: `mix test test/language_app/settings_test.exs` and migration-focused test.

---

## Phase 5 — Tone pool generator + committed data

- [x] **5.1 [data] Lowercase normalized pinyin before tone-mark lookup (Minor)** — `tones/1` lowercases NFC input; Python unit test covers `Éyǔ`; JSON regenerated.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFo` (`scripts/generate_tone_pools.py:60`)
  - Lowercase NFC-normalized pinyin inside `tones()` before `TONE_MAP` lookup so uppercase accented chars (e.g. `É`) are recognized.
  - Add/check generator test or assertion for `俄语` (`Éyǔ`) tones `(2, 3)`.
  - Regenerate `priv/data/tone_pools.json` via script.
  - Verification: generator run/check; `mix test test/language_app/vocabulary/tone_pools_test.exs`.

- [x] **5.2 [data] Enforce syllable-aware Expert pairing (Minor)** — `expert_pair/3` compares syllable-aware forms; Python + Elixir pool tests; JSON regenerated.
  - Thread: `PRRT_kwDOWW0Hzs7GmPFq` (`scripts/generate_tone_pools.py:361`)
  - Compare syllable-aware segmental forms (not just apostrophe-stripped/base strings) when accepting Expert pairs.
  - Reject `余额`/`曰` and `巨额`/`倔`-style mismatches; preserve valid neutral-tone pairs and Expert pool target counts.
  - Regenerate `priv/data/tone_pools.json` and add tests/assertions ensuring committed Expert pool contains no syllable-structure mismatches and still has 100 words/pool coverage.
  - Verification: generator run/check; tone pools/tone pairs tests.

---

## Phase 6 — Verification

- [x] **6.1 Run focused tests after each task** (`mix test test/...` for affected files; `mix assets.build` for JS changes; `node`/browser checks where no JS test runner exists). — Focused tests run after changes; `mix assets.build` + Python generator tests passed.
- [x] **6.2 Run full `mix precommit`** from the `fixes` worktree and resolve any warnings/format/test failures. — `mix precommit`: 909 tests, 0 failures (1 excluded); `mix assets.build` passed.
- [x] **6.3 Re-check every review thread against final code/diff** and confirm all 17 inline findings + architecture finding are fixed or explicitly deferred with approval. — All 17 threads and review-summary finding mapped to implemented fixes/tests.
- [x] **6.4 Verify no unrelated changes and no loss of main/fixes features.** — Diff reviewed; main/fixes features retained.

---

## Phase 7 — Respond to PR comments (gated by `phx-pr-review`)

- [x] **7.1 Prepare evidence packet per selected thread** — current code reference, exact patch/diff, focused test/build evidence, and disposition (fixed / not applicable / deferred). Outdated alone is not enough evidence. — Evidence packet prepared from implemented diffs and focused tests.
- [x] **7.2 Draft exact replies for each selected unresolved thread** plus a summary reply for the `COMMENTED` review body architecture findings. Do not post yet. — Replies drafted below (not posted; posting/resolution pending explicit approval).
- [ ] **7.3 Gate 2/3/4 approvals** — obtain explicit approval for edits, then separate explicit approval for posting replies, then separate explicit approval for resolving threads. Do not commit/push GitHub changes without explicit instruction. — Edit gate satisfied by current session instruction; posting/resolution gates pending confirmation. — pending explicit posting/resolution approval
- [ ] **7.4 Post approved replies** via GitHub API/connector to each root review comment, confirm post response, then resolve selected threads only after separate resolution approval; verify returned `isResolved` state. If posting/resolution is unsupported/fails, record `NOT POSTED` reason. — NOT POSTED/NOT RESOLVED — no GitHub mutations made in this session. — NOT POSTED/NOT RESOLVED until approval
- [ ] **7.5 If user asks to update the PR branch** — commit and push only after explicit instruction, then re-check PR review state. — No commit/push performed; PR branch update requires explicit instruction. — no commit/push; requires explicit instruction

---

## Risks / decisions

- **Thread 11 scope:** Stable session identity may touch URL schema and tone-guesser parsing; fallback acceptable behavior is explicit restart on changed list, but must not silently show a different question/summary.
- **Architecture finding 4.2:** Need to choose fail-closed linking vs playback fallback; recommended both verify availability before persisting link and retain legacy fallback for existing/missing objects.
- **JS tests:** No existing JS test runner; add small pure-helper tests where possible and document manual browser verification for MediaRecorder/getUserMedia/audio hooks.
- **Data regeneration:** Changing generator rules will reshape committed `tone_pools.json`; regenerate deterministically and preserve 100-word-per-level expectations.
- **Migration edit:** Migration not merged to `main` yet; edit in branch and test fresh migration path plus persisted-false scenario. If local DB already applied, use test DB migration run.

## Approval request

Reply with the thread IDs (or “all”) you want selected for the next Gate, and whether to proceed with fixes and later post/resolve comments. No edits or GitHub mutations have been made for this plan.
