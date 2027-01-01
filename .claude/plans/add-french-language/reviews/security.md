# Security Review: French (`fr`) language support (uncommitted, branch `french`)

## Verdict
**PASS WITH WARNINGS** — no BLOCKER/MAJOR findings. 1 MINOR, 1 NIT.

## Findings

### MINOR — Language-agnostic word-audio key can mix French/Spanish voices (lazy/imported word clips)
- **Severity**: MINOR (data integrity / voice-pinning isolation, not unauthorized access)
- **Location**: `lib/language_app/content/word_audio.ex:54-65` (`key/3`), called without `:key_prefix` from `lib/language_app/content/workers/generate_word_audio_worker.ex:37`; imported entries created with `pinyin: ""` at `lib/language_app/vocabulary.ex:1403-1418`
- **Evidence**:
  - `WordAudio.key/3` builds `"audio/words/<sha256(simplified <> 0 <> pinyin)[0..24]>.mp3"` when `prefix` is nil; it does not include `language_code`. `GenerateWordAudioWorker` calls `WordAudio.ensure_entry_audio(entry, force: ...)` without `key_prefix`, so French and Spanish entries with the same `(simplified, pinyin)` resolve to the same object key.
  - Bundled datasets overlap on 10 `(simplified, pinyin)` pairs: `bien, café, de, en, gris, que, si, tu, un, y` (`priv/data/fr/words.json` vs `priv/data/es/words.json`); user-imported words are created with `pinyin: ""` in any language, so arbitrary shared tokens collide too.
  - `synthesize_word/3` always updates the shared key with `Speech.default_voice(language)` (`fr-FR-DeniseNeural` vs `es-ES-ElviraNeural`), overwriting the other language's clip; both `dictionary_entries.audio_url` values then point at the same clip. A French entry can play the Spanish voice (or vice versa), and regenerating one language breaks the other's audio. Seed clips are unaffected because they live under distinct `fr/seed` / `es/seed` prefixes (all 520 fr words have seed clips); this affects the lazy worker/import path only.
- **Fix**: Include language in the key hash (e.g. `language <> <<0>> <> simplified <> <<0>> <> pinyin`) or default the prefix to `"#{language}/audio/words"` when `:key_prefix` is nil (pass `language` into `key/3`/`key/4`); update `GenerateWordAudioWorker.perform/1` to pass the entry's language. Consider relinking existing `audio/words/*.mp3` rows for affected entries.

### NIT — `String.to_atom/1` in new `Prompts.French.fetch_any/2`
- **Severity**: NIT
- **Location**: `lib/language_app/content/prompts/french.ex:615-620` (line 618)
- **Evidence**: `fetch_any(source, "title" | "narrator_gender" | "characters" | "sentences")` calls `String.to_atom(key)` on miss. All current call sites are compile-time string literals (lines 249-252), so it is not client-reachable today; the file mirrors pre-existing Spanish/Russian patterns. Still violates the "no `String.to_atom`" hygiene rule for new code and would become an atom-exhaustion risk if a caller ever passes a dynamic key.
- **Fix**: Use `Map.get(map, String.to_existing_atom(key))` (as in `lib/language_app/content/french_import.ex:538`) or explicit atom fallbacks (`Map.get(map, :title)`).

## Focus Areas Verified
- **Mobile `language=fr` param**: `MobileLanguage` normalizes via `Languages.normalize/1` (`lib/language_app/languages.ex:62-93`), rejects unknown values with 422 before auth, stores normalized code in `ContentIds.put_language/1` (`lib/language_app_web/plugs/mobile_language.ex:29-37`, `lib/language_app/mobile_api/content_ids.ex:51-61`). Mobile endpoints scope queries/IDs to `ContentIds.current_language()` (community, custom requests, listening, sync, catalog, media manifest, word validation). No atom creation; no cross-language ID mapping. No session/auth bypass.
- **Word-list validation (Latin/French)**: `@latin_only` (`lib/language_app/mobile_api/word_list_validation.ex:16`) allows apostrophe/curly-apostrophe/hyphen inside anchored Latin tokens; character classes are disjoint, no ReDoS; `"fr" -> @latin_only` at line 122. `WordPool` fr paths (`lib/language_app/custom_stories/word_pool.ex:133-150`) use parameterized `^words` queries filtered by `language_code`; tokenizer lookup is literal.
- **Custom stories language/voice**: `Request` accepts `fr` (`lib/language_app/custom_stories/request.ex:122`); `validate_voice/1` uses language-scoped `Speech.valid_voice?/2` (`lib/language_app/content/speech.ex:201-217`) and module-configured voices (`request.ex:180-196`). Cross-language voices are rejected; French default is `fr-FR-DeniseNeural` (`lib/language_app/languages/french.ex:71-84`, `lib/language_app/custom_stories.ex:143-154`). Mobile/LiveView controllers overwrite user-supplied `language_code` with the active language.
- **Media controller public key/cache-control**: `ensure_public_key("fr/seed/" <> _)` (`lib/language_app_web/controllers/mobile/media_controller.ex:103`) and immutable cache-control (`:334`) mirror `es/ru/seed`. `validate_key/2` runs first and rejects `..`, `%2e/%2f/%5c/%00`, backslash, NUL/control, empty segments, plus `Storage.validate_key!/1`. French custom-story media uses `fr/custom` and falls through to `published_media_key?` (draft/failed stays private).
- **Routing/admin prefix reservation**: `:language_fr` pipeline (`lib/language_app_web/router.ex:42-44`); literal `/fr/...` routes (`router.ex:205-236`) are declared before the dynamic admin `/:admin_prefix` scope; `live_session` atoms come from a compile-time literal list. `@reserved_prefixes ~w(zh ru es fr)` (`lib/language_app_web/admin_routes.ex:12`) and `config/runtime.exs:35` calls `AdminRoutes.validate_prefix!`, so `ADMIN_PREFIX=fr` fails at boot.
- **Seed manifest restore scoping**: `SeedManifest.default_path("fr")` (`lib/language_app/content/seed_manifest.ex:52-53`); `find_existing_story/2` scopes cover and fallback matches to `s.language_code == ^language` (`:634-666`); entry maps are per language; chapter deletion is by matched story id only. French manifest has top-level and per-story `"language": "fr"`, so `priv/repo/seeds.exs` and `Release.sync/1` resolve `fr` and cannot overwrite/delete zh/ru/es stories.
- **`scripts/fr_generate_audio.py` path traversal**: `local_path/1` (`scripts/fr_generate_audio.py:60-68`) strips `fr/seed/`, resolves against `UPLOAD_ROOT`, and rejects unless the resolved path is inside the resolved root (blocks `..`, absolute keys, symlink escapes; raises on NUL). Story slugs match `re.fullmatch(r"[a-z0-9-]+")` (line 415) before key construction; `--numbers-json` keys are constrained by `local_path/1`.
- **Data exposure/secrets**: No secrets/API keys added in `priv/data/fr/*`, `priv/repo/seed_data/fr/*`, `scripts/fr_*.py`, or config. `.gitignore`/`.dockerignore` only add `priv/static/uploads/fr/seed/**`. Story cast voices are all in the allowed French pool (`Denise`, `Eloise`, `Henri`).
- **Voice pinning (Iron Law)**: French default is `fr-FR-DeniseNeural` consistently (`lib/language_app/content/speech.ex:39`, `lib/language_app/languages/french.ex`). Word clips: `WordAudio.build_speech_opts/2` (`word_audio.ex:407-415`) deletes `:main_voice` and overwrites `:voice` with `Speech.default_voice(language)`; `ensure_entry_audio/2` derives language from `entry.language_code`. Number clips: `NumberAudio.generate_clip/2` (`number_audio.ex:126`) pins `Speech.default_voice(language)`; keys hash the voice and `ensure_url/2` never synthesizes. `Practice.WordAudio.resolve_voice/2` ignores configured voice and uses `word_voice(language)`; SSML locale is `fr-FR` (`practice/word_audio.ex:61-67`). Python generator uses `WORD_VOICE = "fr-FR-DeniseNeural"` for word/number clips; story narration uses cast voices only.

## Recommendations
1. Fix the word-audio key language scoping (MINOR).
2. Replace `String.to_atom` in `Prompts.French.fetch_any/2` (NIT).

## Tools to Recommend (manual; no Bash in this review)
- `mix sobelow --exit medium`
- `mix deps.audit`
- `mix hex.audit`
