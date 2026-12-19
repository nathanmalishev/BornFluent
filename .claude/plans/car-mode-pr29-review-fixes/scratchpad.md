# Scratchpad — PR #29 Review Fixes

Status: COMPLETE (plan written from PR review findings; review findings ARE the research)
Source: https://github.com/nathanmalishev/BornFluent/pull/29 (commit `199af70`), CodeRabbit review
Slug: `car-mode-pr29-review-fixes`
Depth: standard (multi-file LiveView/JS + Ecto/content + tests/docs)
Split decision: single plan; all findings touch Car Mode background audio/shadow implementation and English backfill, verified together.

## Concern-track checklist

- [x] All 13 unresolved inline threads triaged against current code
- [x] Actionable review-summary architecture findings captured
- [x] Unverified/minor review-summary notes captured
- [x] Dispositions chosen (fix vs explicit approach pushback)

## Evidence captured (verified against current code)

- `handle_params/3` uses `Map.take(params, @car_param_keys)` then `URI.encode_query(params)`; list-valued query params (`stories[]=1`) can reach `URI.encode_query` and raise.
- `car_playback_position` server handler validates chapter id but not the hook's applied `seek_request`; stale position events can overwrite a newer seek.
- `car_params_from_assigns` serializes `speed`/`pause` with `ReaderHelpers.format_speed/1` (2-decimal display rounding); `parse_speed/1` rejects `0.25` after `0.251` is rounded.
- Play URL stores `story` as playlist index; `apply_car_params` validates `stories` by filtering unavailable ids, so a saved index can point to a different story after filtering.
- `flushUrlPosition` only updates browser URL via `history.replaceState`; no local checkpoint reconciliation on LiveView socket rejoin (which can use LiveView's cached older URL).
- `setupMediaSession` play handler always calls `cancelShadowPause(false)` before `car_media_play`; during active shadow pause/English stage this kills the active stage while server `playing` is already true.
- Media Session pause/stop handlers only push server events; if the socket is down, both audio elements keep playing and shadow work is not cancelled locally.
- `updateMediaPositionState` reports the active element (English clip while it plays), while seek handlers use chapter time; scrubber and seek semantics diverge.
- `speakEnglish` timeout calls `finish(false)` without cancelling speech or invalidating utterance callbacks; delayed utterance can bleed into pause and later cancel is skipped because `englishActive` is false.
- `handleApproachingBoundary` treats anything within `max(200, lead*3)` ms of sentence end as ready; buffering at 1850ms for a 2000ms end can trigger early transition.
- English clip URLs are signed at story load (`resolve_audio_url`), default 1-hour TTL in `Storage.Local`/`Storage.R2`; hook has no refresh/retry on media error.
- `EnglishAudio.fallback_english_key` uses ordinal pipeline key without collision checks; `synthesize_and_store` uploads at key then unconditionally updates sentence; concurrent runs can overwrite another run's completed clip.
- `GenerateAudioWorker.attach_audio_with_fallback` recognizes only `{:speech_failed, ...}`/`tts_task_exited`, not `{:english_speech_failed, ...}`, and its fallback only replaces the Chinese voice key.
- `scripts/azure_tts_timing.py` hardcodes `zh-CN` in SDK `speech_synthesis_language` and WebSocket SSML `xml:lang` even for `en-US-*` voices.
- `endChapter` runs from audio `ended`; if a background-throttled boundary timer fires late at media end, final-sentence boundary/shadow handling could be skipped (unverified ordering).
- `test/language_app/content/speech_test.exs` asserts `Speech.english_voice([]) == "en-US-AriaNeural"` without isolating `AZURE_SPEECH_ENGLISH_VOICE`; test config loads `.env`.
- `docs/MANUAL_VERIFICATION.md` shadow checklist asks to change pause length during an active pause, but pause-length controls only exist on the options screen.

## Decisions

- **Thread 8 (Media Session timeline):** choose **chapter timeline throughout** (report chapter audio duration/position and keep all seeks in chapter time); do not route seeks to the English clip element. This keeps server `car_seek_to_ms` semantics and lock-screen controls coherent.
- **Checkpoint reconciliation:** scope local checkpoint by story/chapter identity + freshness; reconcile via validated server event on hook mount/update after reconnect, before older server position is applied; clear on chapter/story change.
- **Backfill ownership:** use collision-free candidate key and conditional DB publish (`UPDATE ... WHERE english_audio_url IS NULL`), delete uploaded object if another run already published; re-check reserved keys before upload.
- **English voice recovery:** worker retries English synthesis with default English voice when `{:english_speech_failed, ...}` occurs (and keeps Chinese fallback behavior for Chinese failures); Speech script derives SSML/SDK language from voice prefix.
- **Terminal boundary:** add verification + guard so final sentence boundary/shadow/English cycle is processed before advancing chapter on `ended` when needed.
- **PR posting/resolution:** not part of code implementation; after verification use `/skill:phx-pr-review` with explicit Gate 2/3/4 approvals.

## Dead ends / rejected approaches

- Routing Media Session seeking to English clip: rejected — would require separate server/client time domains and conflicts with chapter queue/URL persistence.
- Persisting only local checkpoint without server reconciliation: rejected — socket rejoin still re-applies cached server URL/seek.
- Backfill unconditional `Storage.put` at deterministic key + DB update: rejected — concurrent runs can overwrite each other's audible clip; conditional publish + unique key avoids data loss.
- Hardcoding English voice to default in pipeline: rejected — loses configurable English voice; recovery belongs in worker fallback/retry path.
- Deferring findings as "invalid": all reviewed findings are valid or defensive hardening; no finding is silently dropped. Thread 8 approach alternative is explicitly chosen (chapter timeline).
