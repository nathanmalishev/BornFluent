# Car Mode Hook / URL Persistence — Code Findings

## Files

- `lib/language_app_web/live/car_mode_live.ex`
- `assets/js/app.js`
- `priv/static/site.webmanifest`
- `lib/language_app_web/components/layouts/root.html.heex`
- `test/language_app_web/live/car_mode_live_test.exs`

## Current architecture

- Car Mode is a single LiveView with steps `:select`, `:options`, `:play` (plus `@finished?`).
- URL persistence was added recently:
  - `@car_param_keys`: `step stories shadow pause custom repeat_sentence repeat_story repeat_count speed story story_play chapter sentence t playing finished`.
  - `handle_params/3` restores state; `sync_car_url/1` uses `push_patch(..., replace: true)`.
  - `car_playback_position` event updates `seek_ms` and URL; hook sends every ~3s and on pause.
  - `restore_playback`/`restore_chapter_position` rebuild chapters and seek position.
- Playback is managed by colocated hook `.CarAudio`:
  - Main audio element: `<audio id="car-audio" src={@chapter_audio_url} preload="auto" class="hidden">`.
  - Hook listeners: `timeupdate`, `play`, `pause`, `loadedmetadata`, `ended`, plus click handling for play button.
  - Shadow state: `shadowPaused`, `shadowPausedBoundaryId`, `shadowStage` (`english`/`replay`/`paused`), timers `shadowResumeTimer`, `shadowCountdownTimer`, `boundaryTimer`, `raf`.
  - Boundary scheduling: `scheduleBoundaryCheck` uses `setTimeout` target `endMs - lead`, fallback `maybeHandleSentenceBoundary` via rAF/timeupdate. Lead = `max(20, round(25 * playbackRate))` to prevent next-sentence bleed.
  - English shadow stage currently uses `speakEnglish` with `SpeechSynthesisUtterance` (lang `en-US`, picked English voice, rate clamped 0.75–1.5, fallback timeout and `onend`/`onerror`).
  - `maybePushPosition` called from `updatePlaybackUI` (rAF/timeupdate) and on pause; skips when `shadowPaused` or English stage.

## Gaps for Android background audio

1. No Media Session metadata/action handlers/position state; lockscreen controls rely on browser defaults and can desync from LiveView `@playing?`.
2. `requestAnimationFrame` stops when hidden → UI/boundary fallback and `maybePushPosition` stop; periodic URL position updates depend on `timeupdate`/rAF paths.
3. Shadow pause/resume uses `setTimeout` wall-clock; hidden background throttling can delay resume/finish; needs resync on `visibilitychange` and timer-fire time checks.
4. English shadow step uses `speechSynthesis` (unreliable background).
5. No `visibilitychange`/`pagehide` handling to flush position before lock/close/reconnect.
6. `destroyed()` pauses audio; LiveView reconnect remount may recreate DOM/hook. URL restoration exists, but hook should resume/seek robustly without losing position or restarting playback unexpectedly.

## Test harness facts

- LiveView tests exist for URL persistence (select/options/play restoration, sentence/position params).
- No JS unit tests configured; use `node --check` on extracted hook.
- `test/language_app_web/live/car_mode_live_test.exs` uses `assert_patch(view)` to inspect URL updates.
- `mix precommit` runs compile warnings-as-errors + format + full test suite.
