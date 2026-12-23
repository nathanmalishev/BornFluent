# Content and audio data

- Relevant schemas: `Story` (`status`, `source`, `hsk_level`), `Chapter` (`position`, `audio_url`), `Sentence` (`position`, `zh_text`, `pinyin`, `en_text`, `audio_url`, `audio_start_ms`, `audio_end_ms`), `Token` (`surface`, `pinyin`, `dictionary_entry_id`, `position`, `start_ms`/`end_ms`).
- Official published corpus convention: `Story.status == "published" and Story.source != "custom"` (see `Vocabulary.SentenceRounds.fetch_sentences/1` and `Library.list_published_stories/1`).
- `Library.get_sentence_audio(sentence_id)` already returns sentence audio metadata:
  - prefers `sentences.audio_url` as full clip (`start_ms: 0`, `end_ms: nil`);
  - falls back to parent `chapters.audio_url` with `audio_start_ms`/`audio_end_ms`;
  - returns `nil` when no audio exists, which allows browser speech synthesis fallback with `zh_text`.
- Resolve storage keys with `Storage.signed_get_url/1` using rescue guards as in `ToneGuessLive.storage_url/1`.
- `ToneGuessLive` resolves sentence audio from `sentence.audio_url` only, while `Library.get_sentence_audio/1` adds chapter-audio offset fallback; the listening game should use `Library.get_sentence_audio/1` and pass start/end offsets to its hook.
- `Sentence` fixtures default `zh_text: "你好。"`, `pinyin: "nǐ hǎo."`, `en_text: "Hello."`; tests can create published stories/chapters/sentences with distinct English text and optional `audio_url` values.
- `Vocabulary.SentenceRounds` shows the established deterministic-round pattern: `:seed`, `:limit`, `:hsk_level`, seeded RNG, `order_by` stable ids, and `question_key` derived from sentence/option ids.
