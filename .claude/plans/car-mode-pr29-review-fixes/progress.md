# Progress — car-mode-pr29-review-fixes

## Phase 1 — URL params, restoration & position checkpointing

- Started P1-T1 [liveview] Harden params encoding and preserve full numeric precision

- Completed P1-T1: binary-only params filter + precise numeric serialization. Verified: mix format --check-formatted, mix compile --warnings-as-errors, car_mode_live_test.exs (8 tests).
- Started P1-T2 [liveview] Persist and restore active story by ID
- Completed P1-T2: story_id param + playlist lookup; fallback resets playing/position. Verified: format, compile, car_mode_live_test.exs (10 tests).
- Started P1-T3 [liveview] Scope local checkpoint and reconcile on socket rejoin
- Completed P1-T3: localStorage checkpoint + car_reconcile_checkpoint validation; node --check JS OK; car_mode_live_test.exs (11 tests).
- Started P1-T4 [liveview] Tag position samples with applied seek request
- Completed P1-T4: seek_request tagged/validated strictly; car_mode_live_test.exs (12 tests); node --check JS OK.

## Phase 2 — Car Mode playback hook: Media Session, English URL retry, timers
- Phase 1 verified: mix compile --warnings-as-errors + targeted tests pass.

- Completed P2-T1: Media Session play/pause/stop shadow-safe with localPaused guard + pausePlaybackLocally; existing server-observable media tests pass; node --check JS OK.
- Completed P2-T2: Media Session position state uses chapter audio timeline; seek events carry chapter_id validated server-side; car_mode_live_test.exs (13 tests).
- Completed P2-T3: english_audio_key + car_english_audio_url handler/retry/fallback cycle; car_mode_live_test.exs (13 tests); node --check OK.
- Completed P2-T4: speech timeout cancellation + early boundary rearm; car_mode_live_test.exs (13 tests); node --check OK.

## Phase 3 — English audio pipeline, backfill ownership, worker recovery
- Started P3-T1 [ecto] Collision-safe backfill keys and ownership-safe publish
- Completed P3-T1: precomputed reserved/owner map, collision-free keys, conditional publish + cleanup. Verified english_audio_test.exs (6 tests), format, compile.
- Started P3-T2 [ecto] English voice recovery + voice-derived SSML language
- Completed P3-T2: worker bounded fallback chain (Chinese then English default), script derives language from voice prefix. Verified speech_test.exs/workers_test.exs/custom_story_workers_test.exs (51 tests), compile.
- Started P3-T3 [liveview] Harden final-sentence boundary before chapter ended advance
- Completed P3-T3: endChapter pending boundary guard; car_mode_live_test.exs (14 tests); node --check JS OK.

## Phase 4 — Tests, docs, verification & PR follow-up
- Completed P4-T1: SpeechTest env-isolated default English voice + MANUAL_VERIFICATION shadow checklist/terminal boundary steps. Verified speech_test.exs (13 tests).
- Completed P4-T2 verification: focused suites (car_mode_live, english_audio, workers, custom_story_workers, pipeline, speech, seed_manifest) = 91 tests, 0 failures; .CarAudio node --check OK; mix precommit = 638 tests, 0 failures (1 excluded). Read-only PR #29 triage: 13 unresolved inline threads fetched and mapped to fixes. No PR replies/resolutions posted (awaiting Gate 3/4 approval).
