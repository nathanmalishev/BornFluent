# Progress — Vocab Audio Pending Clear Fix

## Phase 1 — Broadcast after Oban records job outcome

- [1.1] Started: Add `LanguageApp.Content.WordAudioJobNotifier` telemetry handler
- [1.2] Started: Wire notifier attachment and remove premature worker broadcast
- [1.3] Started: Add notifier unit tests and update worker broadcast test
- [1.1] Completed: added `lib/language_app/content/word_audio_job_notifier.ex` with `attach/0` and `handle_event/4` for `[:oban, :job, :stop]` / `:exception`; broadcasts integer/string entry ids, skips `{:ok, %{skipped: true}}`, ignores unrelated workers/malformed args.
- [1.2] Completed: `Application.start/2` attaches notifier after supervisor startup; removed `WordLookup` alias/broadcast from `GenerateWordAudioWorker.perform/1`.
- [1.3] Completed: added `test/language_app/content/word_audio_job_notifier_test.exs`; updated `word_audio_test.exs` worker test. Verified `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test test/language_app/content/word_audio_test.exs test/language_app/content/word_audio_job_notifier_test.exs` -> 15 tests, 0 failures.

## Phase 2 — LiveView chip lifecycle regression coverage

- [2.1] Started: Update pending audio LiveView tests to exercise real broadcast path
- [2.1] Completed: updated completion test to emit `[:oban, :job, :stop]` after job completed + audio_url write; added discarded (`:exception`, state `:discard`) clearing test and retryable (`:exception`, state `:failure`) chip-retained test; added `word_audio_job/1` test helper. Verified focused tests (word_audio_test, word_audio_job_notifier_test, vocab_live_test) -> 47 tests, 0 failures. `mix credo --strict` unavailable (task not installed in project).

## Phase 3 — Verification

- [3.1] Focused tests passed after final test tweak: `mix test test/language_app/content/word_audio_test.exs test/language_app/content/word_audio_job_notifier_test.exs test/language_app_web/live/vocab_live_test.exs` -> 47 tests, 0 failures.
- [3.2] `mix format && mix precommit` passed -> 1758 tests, 0 failures (1 excluded). `mix credo --strict` unavailable (no credo task in project).
- [3.3] Grep confirmed: `GenerateWordAudioWorker` has no `WordLookup`/broadcast; `Application.start/2` attaches `WordAudioJobNotifier`; handler broadcasts for integer/string ids, skips `{:ok, %{skipped: true}}`, ignores other workers/malformed args; LiveView tests cover executing/completed/discarded/retryable states. LiveView completion test now also sets job to `executing` before live and confirms chip renders, then transitions to completed + telemetry clears it.
