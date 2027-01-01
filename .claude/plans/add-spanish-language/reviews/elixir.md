# Code Review: Spanish ("es") language support (uncommitted)

## Summary
- **Status**: ⚠️ Changes Requested (no blockers; 4 warnings, 5 suggestions)
- **Issues Found**: 9 (0 critical, 4 warnings, 5 suggestions)

## Critical Issues
None.

## Warnings

1. **`lib/language_app/mobile_api/word_list_validation.ex:16,116-126` — Spanish punctuation rejects valid word-list tokens**
   `@latin_only ~r/^[\p{Latin}]+(?:[ -][\p{Latin}]+)*$/u` is applied to tokens split only on ASCII/Chinese punctuation (`~r/[\s,，、;；!?！？.。:：()（）\[\]【】"'\x{201c}\x{201d}]+/u`).
   Spanish `¿ ¡ « » … — –` are not split, so `"¿Dónde está?"` → `"¿Dónde"` → rejected as invalid; `"año"` sent as NFD (`n` + combining tilde) also fails because `\p{M}` is not allowed. This is the mobile custom-story word-list path, so Spanish mobile users cannot include interrogative/exclamatory words or guillemets.
   ```elixir
   # Current
   ~r/[\s,，、;；!?！？.。:：()（）\[\]【】"'\x{201c}\x{201d}]+/u
   @latin_only ~r/^[\p{Latin}]+(?:[ -][\p{Latin}]+)*$/u
   # Suggested: add ¿¡«»…—– to the split class and allow combining marks
   @latin_only ~r/^[\p{Latin}\p{M}]+(?:[ -][\p{Latin}\p{M}]+)*$/u
   ```
   Add a Spanish case to `word_list_validation` tests with `"¿Dónde?, «hola», mañana"`.

2. **`lib/language_app/numbers.ex:416,469,719` — Spot Your Number hit window is ~2.6× too long for Spanish**
   `estimate_duration_ms/1` is Chinese-character based (`180 * String.length(spoken) + 350`) and is used unchanged for Spanish text. Measured against the committed seed clips (`mp3_size / 6`, same formula as `scripts/es_generate_audio.py`): `"treinta y cuatro mil cuatrocientos cuarenta y cinco"` (51 chars) is a 3.6 s clip but estimates at 9 530 ms. `judge_spot/2` accepts `offset <= hit_window_ms(item.duration_ms)`, so with the 800–2000 ms `gap_ms`, a tap anywhere in the gap after the target clip ended is always `:correct` for Spanish (Chinese long numbers get `:too_slow` once offset > 3 s). Gameplay is materially more lenient than zh.
   ```elixir
   defp estimate_duration_ms(spoken, "es"), do: max(700, 62 * String.length(spoken) + 350)
   defp estimate_duration_ms(spoken, _language), do: max(700, 180 * String.length(spoken) + 350)
   ```
   Thread `language` from `spot_round/3` into `estimate_duration_ms` (or derive from word/syllable count).

3. **`lib/language_app/release.ex:101,115` — `sync_seed_assets(root: ...)` syncs one root but links word audio from another**
   `explicit_root?` is true for either `:seed_audio_root` or `:root`, but `root` is computed as `Keyword.get(opts, :seed_audio_root) || SeedAssets.default_root(language)`. If a caller passes `root: tmp_dir, language: "es"` (a supported combination — `seed_asset_opts/1` forwards `:root` and `SeedAssets.sync!` uploads from it), `WordAudio.link_seed_audio!/1` is called with `SeedAssets.default_root("es")`, so no entries get linked even though the clips were just synced.
   ```elixir
   root =
     Keyword.get(opts, :seed_audio_root) || Keyword.get(opts, :root) ||
       SeedAssets.default_root(language)
   ```

4. **`lib/language_app/library/listening_history.ex:68-92` — arity-2 catch-all was dropped**
   The old `def last_seen_by_sentence_id(_user_id, _hsk_level), do: %{}` was replaced by an arity-3 fallback only. `last_seen_by_sentence_id("x", 1)` or `last_seen_by_sentence_id(1, "1")` now raise `FunctionClauseError`; and `last_seen_by_sentence_id(user_id, "es")` matches `when is_integer(user_id)` and returns the **unfiltered** history (level `"es"` is ignored by `filter_sentence_scope/3`) instead of filtering or failing.
   ```elixir
   def last_seen_by_sentence_id(user_id, language) when is_binary(language) or is_atom(language),
     do: last_seen_by_sentence_id(user_id, nil, language: language)
   def last_seen_by_sentence_id(_user_id, _level), do: %{}
   ```

## Suggestions

5. **`lib/language_app/numbers/spanish.ex:166` — digit cleaning accepts decimal separators as digits**
   `digits_only = String.replace(raw, ~r/[,\s。.、，!?！？]/u, "")` turns `"1,5"` and `"1.5"` into `15` (and `"10,05"` into `1005`). A learner typing `1,5` would be marked correct for target 15. Only strip thousands separators, e.g. `Regex.replace(~r/(?<=\d)[.](?=\d{3}\b)/, raw, "")`, and treat remaining `,`/`.` as invalid.

6. **`lib/language_app/vocabulary.ex:1392-1399` — Spanish import regex is unanchored**
   `"es" -> ~r/[\p{Latin}]+/u` with `Regex.match?/2` accepts any token containing one Latin letter (e.g. `"hola123"`, `"abc你好"`). Use `~r/^[\p{Latin}]+$/u` (or `\A\p{Latin}+\z`) for parity with `WordListValidation`.

7. **`lib/language_app_web/live/library_live.ex:571-582` — level parser still hard-coded to 1..9**
   `parse_level/1` accepts `1..9` only, so `/es?level=7` is not canonicalized away and renders an empty library, and `/es?level=A1` is rejected even though `Languages.parse_level("es", "A1")` works. Use `Languages.parse_level(socket.assigns.language, params["level"])` (or reject values outside `Languages.levels/1`).

8. **`lib/language_app/content/spanish_import.ex:486,533` — O(n²) accumulation and `String.to_atom/1`**
   `acc ++ form_rows` inside `Enum.reduce_while` is quadratic over ~3 k forms; accumulate with `[form_rows | acc]` and reverse (or `Enum.flat_map`). `fetch/2` uses `String.to_atom(key)`; safe today only because callers pass literals — prefer `Map.get(map, Atom.to_string(key)) || map[key]` with a fixed key list.

9. **`lib/language_app/languages/spanish.ex:48` / `lib/language_app/content/number_audio.ex:157` — minor allocation/redundancy**
   `level_from_string/1` rebuilds `Map.new(@labels, fn {k, v} -> {v, k} end)` on every call; precompute `@label_to_level` at compile time. `NumberAudio.language_for_voice/1`'s first clause (`voice in ["es-ES-ElviraNeural"]`) is dead weight given the `"es-"` prefix clause below it.

## Verification performed (static + project VM)
- `Numbers.Spanish` round-trip `to_words` → `parse_answer`/`matches?` for `0..99_999`: 0 failures.
- `Numbers.pregen_texts("es")` (369 texts) → all 369 expected keys exist under `priv/static/uploads/es/seed/audio/numbers/`.
- All 549 `priv/data/es/words.json` entries have word mp3 files at `WordAudio.key/3` paths; manifest (19 stories, levels 1–6, language `"es"`) references 304 story/cover/sentence + 285 English-audio keys, all present on disk.
- Iron Law: `Speech.default_voice("es") == "es-ES-ElviraNeural"`; `NumberAudio.generate_clip/2` pins the default voice and ignores `speech_opts[:voice]`; tests added in `number_audio_test.exs`, `speech_test.exs`, `languages_test.exs`, `custom_stories_test.exs`.
- URL-driven state: number games use `scoped_path/1` (LanguageHook process dict) and ListeningGame uses `route_language_path/3` with the `/es` literal prefix; Spanish listening tests cover reload/grade/isolation.
