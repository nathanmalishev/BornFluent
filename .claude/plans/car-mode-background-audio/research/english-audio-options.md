# English Audio — Pipeline / Persistence Findings

## Relevant files

- `lib/language_app/content/pipeline.ex`
- `lib/language_app/content/speech.ex`
- `lib/language_app/content/speech/azure.ex`
- `lib/language_app/content/speech/fake.ex`
- `lib/language_app/content/seed_manifest.ex`
- `lib/language_app/library/sentence.ex`
- `lib/language_app/library/chapter.ex`
- `lib/language_app/library.ex`
- `lib/language_app/storage.ex`
- `priv/repo/migrations/*`
- `test/language_app/content/workers_test.exs`

## Existing audio pipeline

- `Pipeline.attach_audio(record, opts)`:
  - Per chapter: `attach_chapter_audio/7` runs `Task.async_stream` over sentences.
  - `synthesize_sentence/7` calls `Speech.synthesize(zh_text, speech_opts)` with per-speaker voice from cast.
  - Stores Chinese sentence MP3 at `sentence_audio_key(slug, chapter_number, sentence_number, prefix)` = `<prefix>/audio/<slug>/chapter-<n>/sentence-<m>.mp3`.
  - Stores concatenated chapter MP3 at `chapter_audio_key/3`.
  - Sets `sentence.audio_url`, `audio_start_ms`, `audio_end_ms`, token timings; chapter `audio_url`, `audio_duration_ms`.
- `Pipeline.story_to_record/1`, `save_audio_to_db/2`, `audio_complete?/1`, and seed/publish paths explicitly list sentence/chapter audio fields -> any new field needs additions there.
- `SeedManifest` restore maps explicit sentence attrs (`audio_url`, `audio_start_ms`, `audio_end_ms`) and safe_atom list; manifest save likely preserves record maps (verify during implementation).
- `Sentence` schema: `zh_text`, `pinyin`, `en_text`, `speaker`, `audio_url`, `audio_start_ms`, `audio_end_ms`; changeset casts explicit fields.
- `Speech` adapters:
  - `Speech.synthesize(text, opts)` delegates to configured adapter (Azure default; Fake in tests).
  - Azure wakes `scripts/azure_tts_timing.py` with `--voice`; passes `Keyword.get(opts, :voice)` -> English voice (`en-US-*`) can use same adapter.
  - Fake returns deterministic MP3-like bytes for any text and 100ms per Han char; English text has 0 Han chars -> duration 500ms, `words: []`.
- `Storage` puts arbitrary keys/binaries and signs GET URLs; Car Mode resolves signed URL via `resolve_audio_url/1`.

## Options considered

1. **Server-side pre-generated English sentence clips (chosen)**
   - Add optional `english_audio_url` (or `audio_en_url`) to `sentences`, nullable for backwards compatibility.
   - Extend `attach_chapter_audio`/`synthesize_sentence` to also synthesize `en_text` with English voice and store at `<prefix>/audio/<slug>/chapter-<n>/sentence-<m>-en.mp3`.
   - Update `story_to_record`, `save_audio_to_db`, `SeedManifest`, and `audio_complete?` (treat English optional so old stories stay complete).
   - Add idempotent backfill mix task/worker for existing published stories missing English clips.
   - Car Mode loads signed English URL and plays it with a dedicated `<audio>` element during shadow cycle.
   - Pros: real media element, Android audio focus/background safe, cacheable, matches existing architecture. Cons: migration + backfill + more TTS cost/time.

2. **Runtime on-demand server TTS endpoint**
   - Endpoint synthesizes on first request and caches in Storage.
   - Pros: no upfront backfill; Cons: latency on first play, requires Azure credentials/runtime call at request time, failure handling during playback, harder to test/rate-limit; rejected for primary approach.

3. **Client browser `speechSynthesis`**
   - Existing implementation; rejected for background reliability on Android.

## Compatibility / fallback

- Existing stories and custom stories generated before this change lack English clips.
- `Car Mode` should treat `english_audio_url` as optional: if present play English clip; otherwise keep current behavior (foreground `speechSynthesis`) or skip English in hidden/background context. Do not block playback.
- `audio_complete?` should remain true for stories without English clips to avoid breaking seed/publish pipelines.

## Test targets

- `test/language_app/content/workers_test.exs` (Pipeline.attach_audio usage; update expectations for extra Speech calls / Storage keys).
- `test/language_app/content/pipeline_test.exs` / seed manifest tests (verify record/manifest round-trip of optional English field).
- `test/language_app_web/live/car_mode_live_test.exs` (assert `data-en-audio-url` rendered when fixture sentence has English audio URL).
- `Speech.Fake` call recording can assert English voice option/order; watch out for async_stream order.
