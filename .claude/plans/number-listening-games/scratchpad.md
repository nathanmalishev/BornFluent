# Scratchpad — number-listening-games

## Decisions
- Numbers 0–99,999 use standard Mandarin readings plus colloquial (`两`, trailing shorthand) and digit-by-digit variants.
- Deterministic grading for numbers (no LLM): digits, Chinese characters, tone-less pinyin via `Numbers.matches?/2`.
- Number audio cached under `audio/numbers/<sha256>.mp3` with default Azure voice; fallback to browser SpeechSynthesis when audio URL unavailable.
- Both games are URL-param driven; Spot reload during `playing` restarts the same deterministic sequence from the start (ephemeral playback position allowed client-side).

## Dead-ends / gotchas
- Local Storage adapter did not implement `exists?/2`; adding it to the adapter broke existing tests that rely on `Storage.exists?/1` treating Local as available. Instead `NumberAudio` checks `Local.file_exists?/1` directly for Local and `Storage.exists?/1` for other adapters.
- `Numbers` unique/distractor pickers must thread the `:rand` state through retries; first version reused original RNG and dropped rounds on duplicates.

## Follow-up: pre-generated Azure number audio
- Replaced lazy runtime synthesis/browser fallback with pre-generated Azure clips under `seed/audio/numbers/<hash>.mp3` (667 clips generated with `mix content.generate_number_audio`, 8.2 MB).
- Removed browser SpeechSynthesis fallback from both number audio hooks; games now only play pre-generated clips.
- `Numbers.catalog/1` constrains selectable numbers to a deterministic catalog (Easy 1–99, Medium 120 sampled 100–999, Hard 150 sampled 1,000–99,999) so every possible spoken reading is covered by pre-generated files.
- Deleted fake test-generated clips from `priv/static/uploads/audio/numbers`; NumberAudio tests now use a temp Storage root.
