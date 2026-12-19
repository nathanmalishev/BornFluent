# PR #29 Review Fixes — Implementation Plan

Source: https://github.com/nathanmalishev/BornFluent/pull/29 (CodeRabbit review on commit `199af70`)
Depth: standard (LiveView/JS, Ecto/backfill, Speech/worker, tests/docs)
Split decision: single plan (all findings share Car Mode background-audio/shadow implementation)
Research: skipped by design — the PR review findings are the research; current code was spot-checked for each.
Scratchpad: `.claude/plans/car-mode-pr29-review-fixes/scratchpad.md`

## Traceability (every review finding mapped)

| Finding | Source | Covered by |
|---|---|---|
| Reject structured query values before encoding | `PRRT_kwDOWW0Hzs7GU9Jb` | P1-T1 |
| Keep valid speeds valid in canonical URL (+ custom pause precision) | `PRRT_kwDOWW0Hzs7GU9Jv` | P1-T1 |
| Restore active story by ID, not playlist index | `PRRT_kwDOWW0Hzs7GU9Jy` + architecture context | P1-T2 |
| Use flushed checkpoint on socket rejoin | `PRRT_kwDOWW0Hzs7GU9KH` | P1-T3 |
| Tag position samples with applied seek request | `PRRT_kwDOWW0Hzs7GU9Jl` | P1-T4 |
| Keep Media Session play idempotent during shadow playback | `PRRT_kwDOWW0Hzs7GU9J1` | P2-T1 |
| Pause audio locally from lock-screen pause and stop | `PRRT_kwDOWW0Hzs7GU9J6` | P2-T1 |
| Use same timeline for Media Session display and seeking | `PRRT_kwDOWW0Hzs7GU9J_` | P2-T2 |
| Media Session seek lacks chapter identity (architecture minor) | review summary | P2-T2 |
| Refresh English clip URLs before delayed playback | `PRRT_kwDOWW0Hzs7GU9Jq` + architecture context | P2-T3 |
| Cancel timed-out speech before starting shadow pause | `PRRT_kwDOWW0Hzs7GU9KN` | P2-T4 |
| Rearm boundary timer if audio has not reached target | `PRRT_kwDOWW0Hzs7GU9KU` | P2-T4 |
| Prevent fallback keys overwriting another sentence's clip | `PRRT_kwDOWW0Hzs7GU9Ke` | P3-T1 |
| Backfill concurrent runs overwrite same clip | review summary architecture minor | P3-T1 |
| English synthesis voice recovery in worker | review summary architecture minor | P3-T2 |
| WebSocket/SDK SSML language hardcoded `zh-CN` for English voice | review summary unverified minor | P3-T2 |
| Terminal sentence boundary vs `ended` ordering at chapter end | review summary unverified minor | P3-T3 |
| Isolate default English voice assertion from env | `PRRT_kwDOWW0Hzs7GU9Km` | P4-T1 |
| Pause-length mid-pause manual step not executable | review summary minor | P4-T1 |
| PR reply/resolution workflow | user request | P4-T2 |

---

## Phase 1 — URL params, restoration & position checkpointing `[DONE]`

- [x] **P1-T1 Harden params encoding and preserve full numeric precision** `[liveview]` — binary-only param filter; `:erlang.float_to_binary(..., [:short])` numeric serializer; tests for list params + 0.251/1.005 round-trip
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - In `handle_params/3` filter `Map.take(params, @car_param_keys)` to values where `is_binary(value)` before `URI.encode_query/1`; ignore/normalize list-valued `stories[]=1` so no exception and normal `stories=1` still reaches catalog validation.
  - Serialize `speed` and `pause` params with a precision-preserving numeric serializer (e.g. `Float.to_string(value * 1.0)` / `:erlang.float_to_binary(value, [:short])`) instead of `ReaderHelpers.format_speed/1` display rounding; keep display helpers unchanged.
  - Add tests: `?stories[]=1` does not raise and falls back safely; `speed=0.251` / custom pause `1.005` canonicalize to parseable values and restore in a fresh LiveView.
  - Verify: `mix format --check-formatted`, `mix compile --warnings-as-errors`, targeted `car_mode_live_test.exs`.

- [x] **P1-T2 Persist and restore active story by ID** `[liveview]` — `story_id` param + playlist lookup; invalid ID falls back to first playable story with playing=false/start position; tests for shrunk playlist + stale position
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Add active story identity param (e.g. `story_id=<current_story.id>`) serialized whenever `step == :play`; keep `story` index only as backwards-compatible legacy fallback when `story_id` is absent.
  - On `apply_car_params/2`: validate selected playlist; look up `story_id` in the validated playlist to derive index. If ID missing/unplayable, use existing fallback story selection **without** applying old chapter/sentence/time to the replacement story (reset position/playing as fallback).
  - Add tests: unpublish/remove first playlist entry, reload saved URL for second story, confirm correct story restored (not next index), and invalid story_id falls back without applying stale position.
  - Verify: targeted car mode tests + compile/format.

- [x] **P1-T3 Scope local checkpoint and reconcile on socket rejoin** `[liveview]` — localStorage checkpoint (chapter/story/sentence/time/playing/saved_at); `car_reconcile_checkpoint` validates chapter/story/freshness/range/newer saved_at; hook reconciles with fresh-navigation URL guard; tests added
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - In `.CarAudio` persist a scoped checkpoint (`chapter_id`, `story_id`, `sentence_id`, `time_ms`, `playing`, `saved_at`, maybe `seek_request`) to localStorage/sessionStorage on position flush/hide/pause. Key/validate by story+chapter identity; clear or ignore when playback source changes.
  - Add server event(s) (e.g. `car_reconcile_checkpoint`) validating current `step: :play`, chapter id (and story id when present), freshness, and time range; update `seek_ms`/`playing` and increment `seek_request` only when accepting a newer checkpoint. Hook calls reconcile on mount/updated after LiveView reconnects when local checkpoint matches current chapter and is newer than `data-seek-ms`, so cached rejoin URL cannot reset newer position.
  - Also expose reusable local pause intent helper for P2-T1 (checkpoint `playing=0`) so reconnect doesn't resume a lock-screen pause.
  - Add tests: server accepts matching/newer checkpoint, rejects wrong chapter/stale/malformed; URL sync updates `t`; JS syntax check.
  - Verify: targeted car mode tests + `node --check` + compile/format.

- [x] **P1-T4 Tag position samples with applied seek request** `[liveview]` — hook sends `seek_request: lastSeekRequest`; server rejects stale/future/missing; tests added
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Hook sends `seek_request: this.lastSeekRequest` with `car_playback_position`; server accepts only when `params["seek_request"]` matches `socket.assigns.seek_request` (keep backwards compatibility if absent? decide strict: reject stale/missing mismatches; tests update).
  - Ensure `car_sentence_changed`/position probes still work; update existing hook/test payloads.
  - Add tests: stale lower/higher seek_request position sample is ignored; current seek_request accepted and updates `t`.
  - Verify: targeted car mode tests + `node --check`.

---

## Phase 2 — Car Mode playback hook: Media Session, English URL retry, timers `[DONE]`

- [x] **P2-T1 Make Media Session play/pause/stop shadow-safe and immediate** `[liveview]` — play handler no longer cancels shadow while playing; `pausePlaybackLocally()` pauses both elements, cancels stage, writes checkpoint/URL playing=0; localPaused guard prevents resume race; reused in click path
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Play handler: do **not** call `cancelShadowPause` when `data-playing === "true"` (active shadow pause/English stage); only cancel shadow when queue is actually paused; push idempotent `car_media_play`.
  - Pause/stop handlers: add local pause helper (cancel shadow pause, cancel English clip/speech + reset stage, hide status, pause both audio elements, write `playing=0` to local checkpoint/URL) then push `car_media_pause`; reuse helper in `handleClick` pause path so behavior matches.
  - Add/adjust tests where server-observable (media pause/play/intent URL), JS syntax check; ensure reconnect checkpoint (P1-T3) preserves paused intent.
  - Verify: targeted car mode tests + `node --check`.

- [x] **P2-T2 Align Media Session timeline/seeking and include chapter identity** `[liveview]` — position state always chapter audio timeline; all seek events send chapter_id; server ignores missing/stale chapter; tests updated
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Decision: keep **chapter timeline** in Media Session throughout shadow/English playback: `updateMediaPositionState/0` always reports `this.audio` duration/position/rate (do not switch to English clip duration); playback state can still reflect active audible element.
  - Send `chapter_id: this.currentChapterId` with all media seek events (`car_seek_to_ms` from `seekto`/seekbackward/seekforward); server handler validates chapter_id matches current chapter before applying/updating URL, ignoring stale chapter seeks.
  - Tests: `car_seek_to_ms` with matching chapter id applies; stale/missing chapter id ignored; UI test for seek still passes.
  - Verify: targeted car mode tests + `node --check`.

- [x] **P2-T3 Refresh expired English clip URLs and preserve cycle on failure** `[liveview]` — raw `english_audio_key` carried; `car_english_audio_url` validates chapter/sentence/key and signs; clip error/timeout retries once with fresh URL; fallback tries speech then still replays Chinese before shadow pause; tests added
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Carry raw `english_audio_key` (or sentence id) in car sentence data alongside signed `english_audio_url`; add server `handle_event("car_english_audio_url", ...)` returning `{:reply, %{url: resolve_audio_url(key)}, socket}` with chapter/current sentence validation.
  - In `playEnglishClip`: on media `error`/timeout for an English clip, request fresh signed URL once via reply-capable `pushEvent`, retry playback once with fresh URL; only then take fallback.
  - On final English failure, do not silently skip Chinese replay: if visible and speech synthesis available use it, else skip English stage but still replay same Chinese sentence then open shadow pause (preserve documented cycle as far as possible).
  - Tests: server reply returns fresh signed URL for valid key/chapter, rejects invalid/missing; JS syntax check.
  - Verify: targeted car mode tests + `node --check`.

- [x] **P2-T4 Cancel timed-out speech and rearm early boundary timers** `[liveview]` — timeout clears utterance handlers, cancels synthesis, invalidates token, calls done(false); boundary timer compares target = max(start, end - lead) and rearms when early
  - Files: `lib/language_app_web/live/car_mode_live.ex`
  - `speakEnglish` timeout path: invalidate generation token/`finished`, clear `utterance.onend/onerror`, call `window.speechSynthesis.cancel()`, set `englishActive = false`, then `done(false)`; leave normal `onend` path unchanged.
  - `handleApproachingBoundary`: compare current `currentTimeMs()` with scheduled target `max(sentence.startMs, sentence.endMs - boundaryLeadMs())`; if still early, rearm/schedule again instead of transitioning. Only handle at/after target (and keep late fallback when `>= endMs`).
  - Verify: JS syntax check; targeted car mode tests unaffected.

---

## Phase 3 — English audio pipeline, backfill ownership, worker recovery `[DONE]`

- [x] **P3-T1 Collision-safe backfill keys and ownership-safe publish** `[ecto]` — precomputed owners/reserved keys with deterministic `-s<id>.mp3` collision suffix; conditional `update_all` publish + unreferenced-key cleanup; 3 new tests
  - Files: `lib/language_app/content/english_audio.ex`, `test/language_app/content/english_audio_test.exs`
  - Precompute reserved keys for each story: all existing `english_audio_url`s + English keys derived from Chinese `audio_url`s (+ any planned keys). For fallback key, if candidate collides with another sentence's reserved key, pick deterministic collision-free key (e.g. suffix with sentence id/hash, loop until free) and add to reserved.
  - Before upload/publish, generate a safe candidate key (never overwrite a key referenced by another sentence/run). After synthesis, perform conditional DB publish that only sets `english_audio_url` when still nil (e.g. `Repo.update_all` with `where: id == ^id and is_nil(english_audio_url)`), then reload/check rowcount; if another run published first, delete our uploaded object (only our key) and count as skipped; if update fails, cleanup/report failure.
  - Add tests: fallback collision case preserves existing clip; two-run simulation/conditional update does not overwrite first completed result; existing idempotency/dry-run/failure tests pass.
  - Verify: focused `english_audio_test.exs`, format, compile.

- [x] **P3-T2 English voice recovery + voice-derived SSML language** `[ecto]` — worker classifies `english_speech_failed` and retries default English voice (bounded 2 fallbacks, ordered Chinese then English); script `_voice_language`/`_build_ssml`; worker + Python stub tests added
  - Files: `lib/language_app/content/workers/generate_audio_worker.ex`, `lib/language_app/content/pipeline.ex` (if needed), `lib/language_app/content/speech.ex`, `scripts/azure_tts_timing.py`, `test/language_app/content/workers_test.exs`, `test/language_app/content/custom_story_workers_test.exs`, `test/language_app/content/speech_test.exs`
  - Update worker speech failure classification: recognize `{:english_speech_failed, chapter, sentence, reason}` and retry with fallback English voice (default `Speech.default_english_voice()`) when current configured English voice differs; keep Chinese voice fallback behavior separate and ordered (main voice fallback then English voice fallback or appropriate loop, bounded retries).
  - Add logs/tests: configured English voice failure retries with default English voice and publishes; persistent English failure still returns retryable error; Chinese voice fallback tests still pass.
  - In `scripts/azure_tts_timing.py`, derive language from voice prefix (e.g. `en-US-AriaNeural` → `en-US`, `zh-CN-*` → `zh-CN`) and use it for SDK `speech_synthesis_language` and WebSocket SSML root `xml:lang`; add/extend script-level speech tests (stubbed local script) or a focused test verifying generated SSML/language argument if practical.
  - Verify: focused worker/custom worker/pipeline/speech tests, format, compile.

- [x] **P3-T3 Harden final-sentence boundary before chapter `ended` advance** `[liveview]` — `pendingTerminalBoundary` guard in `endChapter`, `shadowCompletedIds` tracking, resets on seek/chapter load; test added
  - Files: `lib/language_app_web/live/car_mode_live.ex`, `test/language_app_web/live/car_mode_live_test.exs`
  - Verify/guard terminal ordering: in hook `endChapter` (audio `ended`), before pushing `car_chapter_ended`, detect an unhandled final-sentence boundary that needs action (shadow enabled or repeat pending and not already handled/ignored). If needed, run `handleSentenceBoundary`/English or shadow handling first instead of ending; ensure after replay/shadow completes the chapter can still end/advance (reset `endedPushed`/seek near end appropriately, avoid loops).
  - Add focused LiveView/hook-level test where possible (e.g. server events/chapter id); document JS behavior in manual verification. If code inspection/manual smoke confirms `ended` cannot precede terminal boundary handling in supported browsers, still keep defensive guard covered by a comment/test.
  - Verify: car mode tests + `node --check`.

---

## Phase 4 — Tests, docs, verification & PR follow-up `[DONE]`

- [x] **P4-T1 Fix env-isolated test and executable manual checklist** `[test][docs]` — env-isolated default English voice assertion; manual checklist split lock/unlock + second-run pause length + terminal-boundary check
  - Files: `test/language_app/content/speech_test.exs`, `docs/MANUAL_VERIFICATION.md`
  - In `SpeechTest`, use existing `with_env([AZURE_SPEECH_ENGLISH_VOICE: nil], fn -> ... end)` around default `Speech.english_voice([])` assertion; keep explicit override assertion.
  - Update `docs/MANUAL_VERIFICATION.md` shadow-pause checklist: keep lock/unlock countdown check in one run; instruct tester to start a second run with a different pause length and verify remaining time updates (do not ask to change pause length during active pause through options-only UI).
  - Verify: `speech_test.exs`, format.

- [x] **P4-T2 Full verification and PR review response handoff** `[verify][docs]` — focused suites (91 tests), node --check, mix precommit (638 tests, 0 failures); read-only PR triage of 13 unresolved threads mapped; replies drafted, posting/resolution awaiting explicit approval
  - Run focused tests for all touched suites (`car_mode_live_test`, `english_audio_test`, `workers_test`, `custom_story_workers_test`, `pipeline_test`, `speech_test`, `seed_manifest_test`) and `node --check` for `.CarAudio`.
  - Run `mix format` + full `mix precommit` (compile warnings-as-errors, deps.unlock --unused, format, full test suite); fix all failures/warnings.
  - Update `.claude/plans/car-mode-pr29-review-fixes/progress.md` with evidence per task.
  - After implementation, use `/skill:phx-pr-review 29` gates to inspect selected threads, propose/verify exact patches, then obtain separate posting/resolution approvals; draft per-thread replies mapping each fix and never post/resolve without explicit approval.

---

## Risks / Notes

- **Checkpoint reconnect design:** localStorage/sessionStorage checkpoint must be scoped to story+chapter and timestamped; avoid overriding an intentionally different URL on fresh navigation.
- **Conditional publish in backfill:** parallel test/runs must simulate race; ensure our uploaded object cleanup never deletes a key already referenced by another sentence/run.
- **English voice fallback:** do not mask configuration errors silently; log fallback and return retryable error if fallback exhausts.
- **SSML language change:** keep `zh-CN` behavior for Chinese voices unchanged; test both voice families.
- **Manual Android verification:** automated tests cannot prove lock-screen/background/audio-focus/terminal `ended` behavior; follow updated `docs/MANUAL_VERIFICATION.md` on a real device.
- **Pushback/decision record:** Thread 8 alternative (route seeks to English clip) explicitly rejected in favor of chapter timeline; all other findings are planned to fix, none silently deferred.
