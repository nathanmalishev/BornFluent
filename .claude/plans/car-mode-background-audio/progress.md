# Progress — Car Mode Android Background Audio

## P1-T1 Media Session metadata, position state, idempotent controls
Started: 2026-12-21
Completed: 2026-12-21
Verification: `mix format`, `mix compile --warnings-as-errors` (test), `mix test test/language_app_web/live/car_mode_live_test.exs` — 7 tests, 0 failures; `.CarAudio` extracted and `node --check` OK.
Notes: Added `data-media-*` player attrs, Media Session metadata/artwork/action handlers (play/pause/stop/prev/next/seek handlers), idempotent `car_media_play`/`car_media_pause` + `car_seek_to_ms` server events, `setPositionState` updates, visibilitychange/pagehide/freeze position flush via `maybePushPosition(true)` + `history.replaceState` URL `t`/`playing`, visible resync helper, destroyed listener cleanup order.

## P1-T2 Visibility/pagehide position sync + resume reconciliation
Started: 2026-12-21
Completed: 2026-12-21
Verification: same focused car mode run — 7 tests, 0 failures; JS syntax OK.
Notes: Single car-mode hook edit covered P1-T1/P1-T2; media pause test asserts `playing=0` and `t=1500` preserve position.

## P2-T1 Optional english_audio_url schema/manifest round-trip
Started: 2026-12-21
Completed: 2026-12-21
Verification: `mix ecto.migrate` (test) OK; `mix format`; `mix compile --warnings-as-errors`; seed_manifest_test.exs — 8 tests, 0 failures.
Notes: Migration `20261218204530_add_english_audio_url_to_sentences.exs`; Sentence field/cast; Pipeline.story_to_record/save_audio_to_db/build_record; SeedManifest restore + safe_atom.

## P2-T2 English sentence clip synthesis in Pipeline.attach_audio
Started: 2026-12-21
Completed: 2026-12-21
Verification: `mix format`; `mix compile --warnings-as-errors`; focused pipeline/workers/custom_story_workers/speech tests — 60 tests, 0 failures.
Notes: `Speech.english_voice/1` (env `AZURE_SPEECH_ENGLISH_VOICE`, default `en-US-AriaNeural`); `Pipeline.sentence_english_audio_key/4` (`sentence-<n>-en.mp3`); English synth inside `synthesize_sentence` after Chinese clip stored; error tuple `{:english_speech_failed, chapter, sentence, reason}`; tests updated to assert 24 calls / 12 Chinese + 12 English and English voice split.

## P2-T3 Backfill task for existing stories' English clips
Started: 2026-12-21
Completed: 2026-12-21
Verification: `mix format`; `mix compile --warnings-as-errors`; `test/language_app/content/english_audio_test.exs` — 3 tests, 0 failures.
Notes: Added `LanguageApp.Content.EnglishAudio` (backfill_all/backfill_story, dry-run, idempotent skip, per-sentence failures, key derived from Chinese audio_url with fallback) and `mix content.backfill_english_audio` (`--story-id`, `--limit`, `--dry-run`, `--english-voice`).

## P3-T1 English clips through media element in Car Mode
Started: 2026-12-21
Completed: 2026-12-21
Verification: `mix format`; `mix compile --warnings-as-errors`; car_mode_live_test.exs — 7 tests, 0 failures; hook `node --check` OK.
Notes: Car mode builds signed `english_audio_url`, sentence spans expose `data-en-audio-url`, `#car-english-audio` element plays clips via `playEnglishClip` (ended/error/timeout/token cleanup), speechSynthesis only as visible-foreground fallback, Media Session uses active media element.

## P3-T2 Background-safe shadow/boundary timing
Started: 2026-12-21
Completed: 2026-12-21
Verification: included in same car test / node syntax checks above.
Notes: Added `armShadowResumeTimer`/`onShadowResumeTimer`/`syncShadowPause` using Date.now remaining time; visibility resync handles shadow pause, English resume, main playback, and frame scheduling; hidden tabs skip rAF loop while timeupdate/boundary timer remain authoritative; late boundary timers fall back and reschedule; teardown clears English listeners.

## P4-T1 Focused tests and full precommit verification
Started: 2026-12-21
Completed: 2026-12-21
Verification: focused suite 78 tests, 0 failures; hook `node --check` OK; `mix format`; full `mix precommit` — 625 tests, 0 failures (1 excluded live_r2).
Notes: `MIX_DEPS_PATH=/Users/nathan/coding/language_app/language_app/deps` used because worktree has no local deps dir.

## P4-T2 Android background-audio manual verification docs
Started: 2026-12-21
Completed: 2026-12-21
Verification: docs updated in `docs/MANUAL_VERIFICATION.md`; reviewed against implemented IDs/attrs (`#car-english-audio`, `data-en-audio-url`, media attrs, `t`/`playing` URL params).
Notes: Manual device checklist added under Mobile viewport checks; automated tests cannot verify real Android lock-screen/background/audio-focus behavior.
