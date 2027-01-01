# Scratchpad — Vocab Audio Pending Clear Fix

## Request
Plan the fix for the `phx-review` WARNING on commit `d2dde556`:
pending audio chip can remain visible after audio generation completes (race on
Oban `"executing"` state) and has no refresh on terminal job failure/discard.

## Input / source (planning from review — research skipped)
Iron Law #7: the review finding IS the research. No research tracks spawned.

Evidence from review + source inspection:

- `lib/language_app/content/word_audio.ex:40` treats `"executing"` as a pending
  job state.
- `lib/language_app/content/workers/generate_word_audio_worker.ex:40` broadcasts
  `WordLookup.broadcast_updated([updated.id])` inside `perform/1`, before Oban
  records the job as completed.
- `lib/language_app_web/live/vocab_live.ex:96-97,473-476` reloads on broadcast
  and re-queries `WordAudio.pending_entry_ids/1`; while the job is still
  `"executing"`, the entry stays pending and the chip remains.
- `test/language_app_web/live/vocab_live_test.exs:348-380` masks the ordering by
  marking the job `"completed"` before broadcasting.
- Oban verification in `deps/oban/lib/oban/queues/executor.ex:221-300`:
  - `ack_event/1` records completion/failure/discard in DB **first**:
    - success -> state `"completed"`
    - retryable failure -> state `"retryable"`
    - exhausted/final failure -> state `"discarded"`
  - `emit_event/1` then emits telemetry:
    - `[:oban, :job, :stop]` for success/cancelled/snoozed/discard (meta has
      `job`, `state`, `result`)
    - `[:oban, :job, :exception]` for failure/discard after a failure (meta has
      `job`, `state`, `error`, `result`)
- `Oban.Telemetry` docs (`deps/oban/lib/oban/telemetry.ex:20-26`) confirm `:stop`
  is emitted after success is recorded and `:exception` after failure is
  recorded. So a telemetry handler sees the post-transition job state.
- `WordLookup.broadcast_updated/1` publishes `{:word_definitions_updated, ids}`
  on `"word_definitions"`; `VocabLive` and `ReaderLive` already handle it.
- `Application.start/2` (`lib/language_app/application.ex`) is the natural place
  to attach a global telemetry handler after Oban/PubSub start.
- Skipped `GenerateWordAudioWorker` jobs return
  `{:ok, %{skipped: true, ...}}`; review/plan requirement: do not broadcast for
  skipped jobs.

## Decisions

1. **Replace in-perform broadcast with a post-outcome Oban telemetry handler.**
   New module `LanguageApp.Content.WordAudioJobNotifier` attaches to
   `[:oban, :job, :stop]` and `[:oban, :job, :exception]`, filters to
   `GenerateWordAudioWorker`, parses `dictionary_entry_id`, skips
   `{:ok, %{skipped: true}}` results, and calls `WordLookup.broadcast_updated/1`.
   - Success: job DB state is already `"completed"` -> pending helper excludes it
     -> chip clears deterministically.
   - Retryable failure: job state is `"retryable"` -> pending helper still
     includes it -> chip remains (accurate, retry queued).
   - Final failure/discard: job state is `"discarded"` -> pending helper excludes
     it -> chip clears.
   - Skipped: no broadcast, preserving previous no-noise rule.
2. **Remove `WordLookup.broadcast_updated` from `GenerateWordAudioWorker.perform/1`**
   and remove now-unused alias. Single source of truth is the telemetry handler.
3. **Wire attachment in `Application.start/2`** after supervisor starts; make
   `attach/0` idempotent by treating `{:error, :already_exists}` as `:ok`.
4. **Keep `WordAudio.pending_entry_ids/1` state list unchanged** (including
   `"executing"`); correctness now comes from emitting broadcast after the DB
   state transition, not from hiding executing jobs.
5. **Tests**:
   - New `test/language_app/content/word_audio_job_notifier_test.exs` covering
     non-skipped success, skipped success, retryable exception, terminal discard
     exception, unrelated worker, invalid args.
   - Update worker test in `word_audio_test.exs` to remove direct-broadcast
     expectations (perform no longer broadcasts directly).
   - Update LiveView pending chip test to simulate realistic lifecycle via
     `:telemetry.execute`, plus add discarded-job clearing and retryable-job
     remaining-pending assertions.

## Dead ends / rejected options

- **Excluding entries with `audio_url` in `pending_entry_ids/1`:** fixes the
  success race only; does not refresh the UI after terminal failure/discard
  because no broadcast occurs.
- **Dropping `"executing"` from pending states:** would hide the chip while TTS
  is actually running and still leaves discarded failures without a refresh.
- **Async/delayed broadcast after `perform/1` or polling timers:** racy or adds
  persistent polling; telemetry emits after Oban records the terminal state.
- **Custom Oban worker wrapper / new queue:** unnecessary; telemetry is built in.

## Open questions
None. Scope is the single review WARNING; all failure modes from the review
finding are covered.
