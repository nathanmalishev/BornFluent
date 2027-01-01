# Code Review: French (`fr`) language support (uncommitted, branch `french`)

## Summary
- **Status**: ⚠️ Changes Requested (PASS WITH WARNINGS — no BLOCKER, 2 MAJOR)
- **Issues Found**: 15 (2 MAJOR, 0 BLOCKER, 9 MINOR, 4 NIT)

Verified good (no action): `Languages.French` parity with Spanish (CEFR 1..6, `reading_aid: false`, tones/tone_guesser/assessment false, number_games/listening_game/custom_stories/car_mode true, `fr/seed` storage prefix, `fr-FR-DeniseNeural`); dictionary 520 entries / 4685 forms with 0 unresolved tokens across all seed sentences; 19 stories in CEFR-level order matching `test/fixtures/legacy_mobile_story_order.json["fr"]`, 3 chapters × 5 sentences each; all 1535 committed seed assets present and non-empty (19 covers, 627 story clips, 520 word clips, 369 number clips) with durations consistent with `audio_duration_ms`; number/word audio key hashes recomputed from `NumberAudio.key/2` and `WordAudio.key/3` match the committed filenames 1:1 (pinned Denise voice); French tokenizer/validator/import/prompt pack are faithful copies of the Spanish ones with no leftover es/HSK strings; `/fr` routes + `language_fr` pipeline, mobile `?language=fr` via `Languages.normalize/1`, and capability-gated reader/settings/flashcards/car-mode/listening overlays are wired and tested.

## Critical Issues
None.

## Warnings

1. **MAJOR** — `lib/language_app/content/word_audio.ex:66-75` (with `lib/language_app/content/workers/generate_word_audio_worker.ex:37`)
   Lazy word-audio keys are language-independent: `key/3` hashes only `simplified` + `pinyin`, and `synthesize_word/3` uses `key_prefix: nil` → `audio/words/<digest>.mp3`. Adding French introduces real collisions with Spanish. Verified on the shipped data — 10 identical `(simplified, pinyin)` pairs exist in both `priv/data/fr/words.json` and `priv/data/es/words.json`:
   `de, que, y, en, un, si, bien, tu, café, gris` (e.g. `WordAudio.key("de", "de") == "audio/words/cc1c48415e2afeb68d92c69b.mp3"` for both languages). Whichever language generates last wins, so the other language's dictionary entry plays audio in the wrong voice (Elvira `es-ES` vs Denise `fr-FR`), and the DB keeps an `audio_url` pointing at the other language's clip. Seed clips are unaffected (they live under `fr/seed/` / `es/seed/`); this hits the `GenerateWordAudioWorker` path (imported/marked vocabulary).
   ```elixir
   # Suggested: scope the default prefix (or the digest) by language
   defp default_prefix(language), do: LanguageApp.Languages.data(language)[:storage_prefix]
   # ensure_entry_audio/2:
   opts = Keyword.put_new_lazy(opts, :key_prefix, fn -> default_prefix(language) end)
   ```

2. **MAJOR** — `lib/language_app/content/word_audio.ex:305-325` (`find_entry/3`) and `:241-281` (`link_seed_audio!/1`)
   The new cross-language isolation compares the raw argument to `d.language_code` and silently degrades:
   ```elixir
   query = if is_binary(language) and language != "" do
     from d in query, where: d.language_code == ^language
   else
     query            # atom/alias silently drops the language filter
   end
   ```
   - `find_entry(s, p, :fr)` → filter dropped → **unscoped** lookup over all languages, exactly the cross-language clobber the new docstring (`:195-199`) claims to prevent (fr/es share 17 headwords: `bien, café, de, en, entre, si, simple, tu, un, venir, y, …`).
   - `find_entry(s, p, "fr-FR")` / `"french"` → scoped query matches nothing → `:missing`, so `put_audio_url/4` silently no-ops (`pipeline.ex:633-637` treats non-error returns as `:ok`) and the word audio link is dropped.
   Current callers pass canonical strings (`pipeline.ex:630`, `seeds.exs:222`), so this is latent, not active — but it is a public API with a stated guarantee.
   Fix: normalize at the boundary and reject unknown languages instead of unscoping:
   ```elixir
   defp scoped_language(language) when is_nil(language), do: nil
   defp scoped_language(language), do: LanguageApp.Languages.normalize(language) || raise(ArgumentError, ...)
   ```
   (apply the same treatment to `link_seed_audio!/1`'s two `is_binary(language)` guards).

## Minor

3. `lib/language_app_web/components/vocab_components.ex:52` — reading-aid bypass on the Vocabulary page. `vocab_word_card/1` renders `@entry.pinyin` unconditionally, and **all 520** French entries have `pinyin == simplified` (verified), so every French row renders the word twice ("maison maison") while the reader/flashcards/car-mode/listening screens correctly hide it via `@language_features[:reading_aid]`. Fix: gate the span like the reader does, e.g. `:if={@entry.pinyin not in [nil, ""] and @entry.pinyin != @entry.simplified}` or thread `Languages.feature?(entry.language_code, :reading_aid)`.

4. `lib/language_app/content/prompts/french.ex:12` vs `priv/repo/seed_data/fr/stories.json` (`generation.prompt_version`) / `scripts/fr_build_content.py:2595,2950` — the manifest records `"fr-story-gen-v7"` and the generator script pins/asserts that value, while the prompt module declares `"fr-story-gen-v1"`. Manifest metadata points at a prompt version that does not exist in code (Spanish is genuinely v7). Fix: align to `"fr-story-gen-v1"` in the script + regenerate `stories.json`, or bump the module to v7.

5. `lib/language_app/content/speech.ex:119-150`, `:300-330`, `:466-492` — the same alias guard lists are copy-pasted three times (`"fr", :fr, "fr-FR", "fr-fr", "french", "French", "français", "Français", "francais"`, plus the 9-term Spanish list and the Russian list). Adding one alias requires a 3-way edit; drift would make `default_voice("x")` return the Chinese default while `voices("x")` returns French. Fix: normalize once — `def default_voice(language), do: default_voice_for_code(normalize_language(language))` and the same for `voices/1`.

6. `lib/language_app_languages`-dimension lists — hardcoded `["zh", "ru", "es", "fr"]` now lives in ~10 places: `lib/language_app/mobile_api/catalog_cache.ex:24`, `content_ids.ex:42`, `media_manifest.ex:17`, `lib/language_app/release.ex:74,110,344`, `components/layouts.ex:216`, `controllers/marketing_controller.ex:196`, `language_helpers.ex:113`, plus the per-language clauses in `controllers/mobile/media_controller.ex:100-103,331-334` and `mobile_api/media_manifest.ex:47-67`. `Languages.all() |> Enum.map(& &1.code())` is the registry of truth; adding a 5th language otherwise touches 10 files. Suggest deriving at least the cache/prefix/release lists from the registry.

7. `lib/language_app/custom_stories/request.ex:180-196` — new `valid_voice_for_language?/2` + `configured_language_voice?/2` exist only per the comment "even if `Content.Speech` has not added a language-specific clause yet", but `Speech` now supports all four languages. It creates a second source of truth for valid voices (`Languages.*.speech()[:voices]`, itself a third hardcoded copy of the same 3 French voice ids declared in `Speech.@french_*`). Fix: drop the fallback now that `Speech.valid_voice?/2` covers `fr`, or make `Speech` read the voice pool from `Languages.speech/1`.

8. `lib/language_app_web/live/number_spot_live.ex:340` and `lib/language_app_web/live/numbers_listen_live.ex:316` — the newly added `data-audio-lang={@language.locale()}` is never read: only `listening_game_live.ex:535/893` consumes `this.el.dataset.audioLang`; the two number LiveViews' hooks never reference it. Dead attribute — wire it into the hook or delete it.

9. `lib/language_app/library/listening_rounds.ex:381-404` — `listening_content?(text, "fr")` sits in front of a catch-all `listening_content?(text, _language)` that applies the **Spanish** filters. Every entry point normalizes today, but any future caller passing `"fr-FR"`, `:fr` or a module atom silently gets Spanish greeting/exclusion rules for French text. Fix: normalize inside `listening_content?/2` (or add an explicit `"es"` clause and make the fallback `"zh"`), matching how `usable_sentence?/2` is already language-normalized.

10. `test/language_app/content/french_content_test.exs` (651 lines) and `test/language_app/content/french_tokenizer_validator_test.exs` (550 lines) — same `describe "Tokenizer.French"` / `describe "Validator.French"` blocks with near-identical test names (e.g. "normalizes forms case-insensitively while preserving accents and NFC", "accepts French readings equal to the target text and rejects Cyrillic/Han readings", "checks structure, cast, speakers, and genders"). ~1200 lines covering the same two modules; consolidate to avoid double maintenance when one assertion changes.

11. **Content data** — `priv/data/fr/words.json` has **zero** entries or forms containing `'` or `-`, and `lib/language_app/content/tokenizer/french.ex` treats apostrophes/hyphens as separators, so several of the most frequent French words can never resolve:
    - `aujourd'hui` → `["aujourd", "hui"]` (both unknown; neither exists in the dictionary),
    - `quelqu'un` → `["quelqu", "un"]` (`quelqu` unknown),
    - `peut-être` → `["peut", "être"]` (the compound is unresolvable; `peut-être` itself is absent),
    - `d'accord` → `["d", "accord"]` (`accord` absent).
    The 19 curated stories avoid all of them (0 occurrences of "aujourd" in `stories.json`), so seed content is clean — but generated/custom French stories will contain them, get `unknown_word` validation entries (tolerated under the 100-word cap), and render as non-tappable text with no dictionary card in the reader. Fix: add `aujourd'hui`, `peut-être`, `quelqu'un`, `d'accord`/`accord` to the curated dataset (headword or forms), or teach the tokenizer to keep a hyphenated/apostrophized compound whole when it matches the index (Spanish already does this via `joiner?/1` at `tokenizer/spanish.ex:212-217`).

## Suggestions / Nits

12. `lib/language_app_web/live/numbers_listen_live.ex:838-846` — `numbers_example/1` special-cases `"fr" -> "cent cinq"` / `"es" -> "ciento cinco"` while the `_` fallback already calls `Numbers.to_words(105, language)`, which returns the identical strings. Collapse to `Numbers.to_words(105, language)`.

13. `lib/language_app_web/live/flashcards_live.ex:63` — `mode_options(socket.assigns[:language])` reads the `:language` module assign, whereas the rest of the module consistently uses `socket.assigns.language_code` (lines 94, 107, 345, 523). If `:language` is ever absent the copy silently falls back to "Show the Mandarin characters". Use `socket.assigns.language_code` (or `socket.assigns[:language_code] || "zh"`).

14. `lib/language_app_web/live/custom_story_live.ex:775-779` — the title placeholder `case` handles only `"fr"`; Spanish and Russian users still see `"My trip to Beijing / 我的旅行"` even though every other copy branch in this file handles `ru`/`es`/`fr`. Extend the case (e.g. `"es" -> "Mi viaje a Madrid / Mi viaje"`, `"ru" -> "Моя поездка в Москву"`).

15. `lib/language_app/custom_stories/word_pool.ex:132-134` — `defp tokenizer("fr"), do: Languages.tokenizer("fr")` uses the registry while the `"ru"`/`"es"` clauses hardcode `LanguageApp.Content.Tokenizer.*`. One style only (registry is preferable; note `Languages.tokenizer/1` needs a canonical code, so pair it with `Languages.code_or_default/1`).
