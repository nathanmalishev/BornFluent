# Scratchpad — Car Mode Android Background Audio

Status: COMPLETE (plan written)
Slug: `car-mode-background-audio`
Depth: standard (cross-domain: LiveView/JS hook, URL persistence, content pipeline/Ecto, manual Android verification)
Split decision: single plan — all phases serve one user outcome: Car Mode continuing reliably with screen locked/backgrounded on Android.

## Concern-track checklist

- [x] Android web background-audio constraints and Media Session behavior
- [x] Current `.CarAudio` hook lifecycle, shadow state machine, timers/rAF, position sync
- [x] Car Mode URL/session persistence and reconnect behavior
- [x] English audio options in existing content pipeline/schema/storage
- [x] Verification and manual Android test plan

## Evidence captured

- `.CarAudio` colocated hook in `lib/language_app_web/live/car_mode_live.ex`:
  - Main media element is `<audio id="car-audio" preload="auto" class="hidden">`; background playback of the chapter element is feasible on Android Chrome after a user gesture.
  - No `navigator.mediaSession` usage anywhere in the app (`assets/js/app.js` only configures LiveSocket/topbar).
  - English shadow step currently uses `window.speechSynthesis` / `SpeechSynthesisUtterance` in `speakEnglish/2`, not a media element.
  - Boundary detection uses both `requestAnimationFrame` (`scheduleFrame`) and `setTimeout` (`scheduleBoundaryCheck`); position pushes use `maybePushPosition` called from rAF/`timeupdate`/pause.
  - `handle_params/3` already restores step, selected stories, options, story/chapter/sentence, `t` (ms), `playing`, and `finished` from URL params; URL sync uses `push_patch(..., replace: true)`.
- Content/audio pipeline:
  - `LanguageApp.Content.Pipeline.attach_audio/2` synthesizes Chinese sentence clips via `LanguageApp.Content.Speech.synthesize/2`, stores them with `Storage.put/3`, and concatenates chapter audio.
  - `LanguageApp.Library.Sentence` has `zh_text`, `pinyin`, `en_text`, `speaker`, `audio_url`, `audio_start_ms`, `audio_end_ms`; no English audio field.
  - `SeedManifest` and `Pipeline.story_to_record/1`, `save_audio_to_db/2`, `audio_complete?/1` all enumerate sentence audio fields explicitly; adding a field requires updates in each.
  - `Storage` supports arbitrary audio keys and signed URLs; existing key convention: `<prefix>/audio/<slug>/chapter-<n>/sentence-<m>.mp3`.
  - `Speech` adapter defaults to Azure (`zh-CN-*`); Azure adapter accepts `:voice` option, so English voice synthesis is possible with the same adapter.
- Platform research captured in `research/android-background-audio.md`:
  - Audible `<audio>` tab is exempt from Chrome Android background timer throttling; rAF is suspended when hidden; `speechSynthesis` is unreliable/blocked in background; Media Session needs no service worker; wake lock does not survive hidden state.

## Decisions

- **Media Session:** add metadata/action handlers/position state in `.CarAudio`; use idempotent server events for media play/pause (do not reuse toggle for lockscreen play/pause).
- **Position sync:** keep URL params as source of truth; flush position on `visibilitychange`/`pagehide`/pause; rely on `timeupdate` while playing; do not depend on rAF when hidden.
- **Shadow timing:** make shadow/repeat/English transitions resync from audio clock + `Date.now()` on timer fire and visibility change; keep preemptive boundary timer but make it tolerant of background throttling (1s) and remove rAF from correctness path.
- **English audio:** generate/cache per-sentence English MP3 clips in the existing content pipeline and Storage, store an optional sentence field; play via a dedicated `<audio>` element. Missing English audio falls back gracefully (no background speechSynthesis dependency).
- **Backwards compatibility:** existing published stories may lack English audio; keep the field nullable and allow Car Mode to continue without English until backfill runs (or run mix backfill task).
- **One plan:** phase order keeps core background playback independent of the larger English-audio pipeline work.

## Dead ends / rejected approaches

- Keep `speechSynthesis` for background shadow English: rejected — Chrome Android does not grant audio focus/media notification and background/lock behavior is unreliable.
- Use Web Audio API only for English: rejected — Web Audio graphs do not request Android audio focus; media element should own playback.
- Store full playback state only in localStorage: rejected as primary mechanism — URL params already work for screens/options/position; localStorage could be an optional fallback only.
- Wake Lock as background-audio substitute: rejected — Screen Wake Lock is released when hidden.
- Persisting search/page params: not required for "where you are up to" playback; keep scope to playback/screens/options.

## Verification notes

- Harness has no JS unit test runner; verify JS syntax by extracting colocated hook and `node --check`.
- `mix precommit` runs compile warnings-as-errors, deps.unlock --unused, format, full test suite (requires deps path in this worktree: `MIX_DEPS_PATH=/Users/nathan/coding/language_app/language_app/deps`).
- Manual Android verification remains required for screen lock, background tab, notification/lock-screen controls, OEM battery optimization, and audio-focus interruption (phone call/other audio app).
