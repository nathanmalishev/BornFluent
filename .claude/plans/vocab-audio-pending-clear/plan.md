# Vocab Audio Pending Clear Fix — Implementation Plan

Source: `/skill:phx-review` finding (WARNING) on commit `d2dde556`:
pending audio chip can remain visible after generation completes / on terminal
job failure.

Scope: single finding; no schema migration; no new dependencies.

## Traceability

| Finding | Severity | Covered by |
|---|---|---|
| Pending audio chip can stay visible because broadcast fires while Oban job is still `executing`, and terminal failures/discards never broadcast | WARNING | Phase 1 (post-completion telemetry broadcast), Phase 2 (LiveView lifecycle tests) |

## Requirements coverage

- **Requirement 1:** Pending audio jobs are surfaced on eligible vocab cards
  (`#vocab-audio-loading-<entry_id>`).
- **Requirement 2:** Chip clears live when generation completes (after job is
  recorded completed and entry has `audio_url`).
- **Requirement 3:** Chip clears live when the job reaches a terminal failure
  (`discarded`) and remains while a retryable job is still pending.
- **Requirement 4:** Skipped `GenerateWordAudioWorker` jobs do not broadcast.
- **Requirement 5:** Existing vocabulary/streams/audio behavior remains intact.

---

## Phase 1 — Broadcast after Oban records job outcome `[oban][test]`

- [x] **1.1 Add `LanguageApp.Content.WordAudioJobNotifier` telemetry handler** `[oban]` — module + idempotent `attach/0` + stop/exception handler with skipped/invalid filters
  - New file: `lib/language_app/content/word_audio_job_notifier.ex`
  - Attach to `[[:oban, :job, :stop], [:oban, :job, :exception]]` with a stable
    handler id (e.g. `"language-app-word-audio-job-events"`).
  - Implement `attach/0` idempotently:
    ```elixir
    @handler_id "language-app-word-audio-job-events"
    @events [[:oban, :job, :stop], [:oban, :job, :exception]]

    @spec attach() :: :ok
    def attach do
      case :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, nil) do
        :ok -> :ok
        {:error, :already_exists} -> :ok
      end
    end
    ```
  - In `handle_event/4`, read `meta.job`; only handle jobs where
    `job.worker == inspect(GenerateWordAudioWorker)`.
  - Parse `job.args["dictionary_entry_id"]` for integer or numeric-string values
    (mirror `GenerateWordAudioWorker`'s accepted arg forms); ignore invalid args.
  - Do not broadcast when `meta.result` is `{:ok, %{skipped: true}}`.
  - Otherwise call `_ = WordLookup.broadcast_updated([entry_id])` and return
    `:ok`. Because Oban emits these events after the job state is persisted
    (`completed`, `retryable`, or `discarded`), `VocabLive` reloads against the
    final job state.
  - Include `@moduledoc`, `@doc`, `@spec`.

- [x] **1.2 Wire notifier attachment and remove premature worker broadcast** `[oban]` — attached from `Application.start/2`; worker no longer broadcasts or aliases `WordLookup`
  - File: `lib/language_app/content/workers/generate_word_audio_worker.ex`
    - Remove `alias LanguageApp.Content.WordLookup` and remove
      `_ = WordLookup.broadcast_updated([updated.id])` from `perform/1`.
    - Keep success result shape and skipped-branch behavior unchanged.
  - File: `lib/language_app/application.ex`
    - After the supervision tree starts successfully (or before returning), call
      `LanguageApp.Content.WordAudioJobNotifier.attach()`; no-op-safe if called
      again.
  - Confirm no other callers depend on `GenerateWordAudioWorker.perform/1`
    broadcasting directly.

- [x] **1.3 Add notifier unit tests and update worker broadcast test** `[test]` — new notifier test (success/skipped/retryable/discard/ignored/invalid) + worker test updated
  - New file: `test/language_app/content/word_audio_job_notifier_test.exs`
    - Subscribe with `WordLookup.subscribe()`.
    - Emit `[:oban, :job, :stop]` for a `GenerateWordAudioWorker` job with
      `result: {:ok, %{skipped: false}}`; assert
      `assert_receive {:word_definitions_updated, [entry_id]}`.
    - Emit skipped success `{:ok, %{skipped: true}}`; assert no broadcast
      (`refute_receive`).
    - Emit `[:oban, :job, :exception]` with `state: :failure` (retryable) and
      assert broadcast; emit with `state: :discard` (terminal) and assert
      broadcast.
    - Emit events for an unrelated worker and for malformed args; assert no
      broadcast.
  - File: `test/language_app/content/word_audio_test.exs`
    - Remove `WordLookup.subscribe()` / `assert_receive` /
      `refute_receive` from the worker `perform/1` test now that the worker no
      longer broadcasts directly; keep behavior assertions for generation,
      skip, and cancel.

---

## Phase 2 — LiveView chip lifecycle regression coverage `[liveview][test]`

- [x] **2.1 Update pending audio LiveView tests to exercise real broadcast path** `[test]` — completion/discard/retryable tests emit Oban telemetry hooks, realistic job states
  - File: `test/language_app_web/live/vocab_live_test.exs`
  - In existing `"shows a pending audio indicator..."` test:
    - Keep enqueue + chip render assertion.
    - Replace manual `WordLookup.broadcast_updated/1` with realistic telemetry:
      1. update entry `audio_url`,
      2. update Oban job state to `"completed"`,
      3. `:telemetry.execute([:oban, :job, :stop], %{}, %{job: worker_job_meta, state: :success, result: {:ok, %{skipped: false}}})`.
    - Assert chip disappears. Add a comment that telemetry is emitted after Oban
      records the completed state.
  - Add test for terminal failure:
    - Enqueue job, live at `/vocab`, assert chip renders.
    - Set job state `"discarded"`, emit `[:oban, :job, :exception]` with
      `state: :discard`, assert chip disappears.
  - Add/retain retryable case:
    - Enqueue job, live at `/vocab`, assert chip renders.
    - Set job state `"retryable"`, emit `[:oban, :job, :exception]` with
      `state: :failure`; assert chip remains (job still pending retry).
  - Ensure tests use `Oban.Job` metadata matching
    `%{worker: inspect(GenerateWordAudioWorker), args: %{"dictionary_entry_id" => entry.id}}`.

---

## Phase 3 — Verification `[verify]`

- [x] **3.1 Focused tests** — passed: 47 tests, 0 failures (word_audio_test, word_audio_job_notifier_test, vocab_live_test). Command:
  ```bash
  mix test test/language_app/content/word_audio_test.exs \
           test/language_app/content/word_audio_job_notifier_test.exs \
           test/language_app_web/live/vocab_live_test.exs
  ```
  Confirm 0 failures, including new notifier/lifecycle tests.

- [x] **3.2 Full precommit** — `mix format && mix precommit` passed: 1758 tests, 0 failures (1 excluded). Command:
  ```bash
  mix format
  mix precommit
  ```
  Confirm compile warnings-as-errors, format, and full suite pass.

- [x] **3.3 Manual verification grep** — verified worker has no broadcast, Application attaches notifier, handler filters skipped/worker/args, and LiveView tests cover executing/completed/discarded/retryable states.
  - `GenerateWordAudioWorker.perform/1` no longer calls
    `WordLookup.broadcast_updated`.
  - `Application` attaches `WordAudioJobNotifier` once/idempotently.
  - Handler skips `{:ok, %{skipped: true}}`, ignores unrelated workers, and
    broadcasts on success and failure/exception events.
  - LiveView tests simulate `"executing"`/`"completed"`/`"discarded"`/
    `"retryable"` job states and assert chip behavior.

---

## Risks / assumptions

1. **Oban telemetry timing:** `[:oban, :job, :stop]` and `:exception` are emitted
   after the job state DB write (`complete_job`/`discard_job`/`error_job` in
   `deps/oban/lib/oban/queues/executor.ex`), so `VocabLive` reads the terminal
   state. No polling or timers needed.
2. **Existing `ReaderLive` subscriber:** still receives
   `{:word_definitions_updated, [id]}` on audio completion; it already handles
   arbitrary dictionary entry ids and reloads safely.
3. **Skipped jobs:** telemetry `:stop` events for skipped jobs are filtered so
   the previous "no broadcast for skipped" rule remains.
4. **No schema/API changes:** only telemetry wiring, worker cleanup, and tests.

## Deferred findings

None. The single WARNING finding is covered by Phases 1–2.
