# Spanish (`es`) — Games, Listening & Practice Feature Research

Read-only analysis of listening game, number listening, Spot Your Number, tone guesser, practice/assessment, flashcard/vocab listening, hover dictionary. Lines from `5dc8b8db` (spanish branch).

## 0. Summary & recommended Spanish feature map

| Feature | Flag | Spanish | Reason |
|---|---|---|---|
| Listening game | `listening_game` | **true** | Sentence audio + typed answer works once rounds/grader/labels are language-scoped |
| Number listening | `number_games` | **true** | Ranges/round logic neutral; needs Spanish number words + language-scoped audio |
| Spot Your Number | `number_games` | **true** | Same; tap/offset judge is language-neutral |
| Tone guesser | `tone_guesser` | **false** | Pinyin tone-pair / HSK tone data is Mandarin-only (section 5) |
| `tones`, `tone_colors` | — | **false** | No lexical tones |
| Practice/assessment | `assessment` | **false** | TonePerfect is Mandarin syllable/tone-only (section 6) |
| `reading_aid` | — | **false** (recommended) | No pinyin/stress overlay; hides reading-aid toggle |

```elixir
%{
  code: "es", label: "Spanish", locale: "es-ES",
  reading_aid: false, reading_aid_label: nil, reading_aid_modes: ~w(off smart full),
  tones: false, tone_colors: false, tone_guesser: false,
  number_games: true, listening_game: true,
  custom_stories: true, car_mode: true, assessment: false
}
```

Cross-cutting hazards:
1. Gated LiveViews block ONLY `language_code: "ru"` in the first `mount/3` clause: `listening_game_live.ex:52`, `numbers_listen_live.ex:23`, `number_spot_live.ex:24`, `tone_guess_live.ex:42`, `practice_live.ex:35`, `practice_setup_live.ex:22`. `"es"` does NOT match, so `/es` routes fall through into Chinese code unless gated on `Languages.feature?/2`.
2. Flags are only read for links/nav: `library_live.ex:995,1004`; `vocab_live.ex:958,978`; `listening_game_live.ex:345` (`number_games` hub); `layouts.ex:171` (`assessment`); `settings_live.ex:456,492`. Direct URLs are not flag-gated for `es`.
3. Prefix/path helpers hardcode `zh`/`ru`: `listening_game_live.ex:1238` and `tone_guess_live.ex:1583` hardcode `"zh"`; `language_helpers.ex:81` (`route_language_path` guard `/zh`,`/ru`), `:131` (`route_prefix`), `:16` (`language_prefix` only `/ru`), `:116` (`strip_language_prefix`).
4. `Story` rejects languages besides `zh`/`ru` (`story.ex:147`); `SeedAssets.default_root/1` only special-cases `ru` (`seed_assets.ex:94`); `Speech.default_voice/1` only special-cases `ru` (`speech.ex:112-114`).

## 1. Cross-cutting changes required by games

- **Language module/registry**: `languages.ex:31` `@modules %{"zh"=>Chinese, "ru"=>Russian}`; `normalize/1:68-82`; callbacks `19-30`. Add `Languages.Spanish` (CEFR 1..6 A1..C2), registry entry, normalize `"es"|"es-es"|"spanish"`.
- **Router**: `router.ex:30-37` pipelines only `:language_zh`/`:language_ru`; route loop `197-244` only `{"zh",...},{"ru",...}`; game routes at `149-195,208-243` (`/vocab/tone-guess`, `/vocab/listen`, `/vocab/listen/numbers`, `/vocab/listen/numbers/spot`, `/practice`, `/practice/setup`). Add `:language_es` `PutLanguageSession "es"` and `{"es", :language_es}`.
- **URL helpers** (`language_helpers.ex`): `language_prefix/1:14-22` (only `/ru`; used by `language_hook.ex:102`), `language_path/2:61-72` (already prefixes non-zh), `route_language_path/3:81-89`, `strip_language_prefix/1:116`, `route_prefix/1:131`, `language_switch_label/1:142`, `other_language/1:108` (2-language cycle). Add `/es`; verify push_patch stays in `/es` session.
- **Data model**: `story.ex:147` add `"es"` to `~w(zh ru)`; `sentence.ex:59` allows 1..9 (covers CEFR 1..6). Follow Russian convention (`priv/repo/seed_data/ru/stories.json`): `sentences.zh_text` = target Spanish text, `sentences.pinyin` = accented reading or blank, `sentences.en_text` = English; dictionary entries `simplified` = word, `pinyin` = reading, `language_code: "es"`.
- **Speech** (`content/speech.ex`): defaults `36-38`, `default_voice/1:112-114` (only ru), `valid_voice?/2:150-168`, `voices/1:243-280`, `voices_for_gender/2:225`; language configs `languages/chinese.ex:88-99`, `languages/russian.ex:75-92`. Add Spanish default female voice (e.g. `es-ES-ElviraNeural`; Iron Law: standalone word/number clips use this single voice via `default_voice/0` or `default_voice("es")`), `voices("es")`, gender lists, validity checks.
- **Prompts**: `deepseek/client.ex:292-294` selects `Languages.prompt_pack(language)`; Russian non-Chinese rubric model is `prompts/russian.ex:393-431`. Spanish prompt pack needs `grade_answer_messages/2` (Spanish target + English, untrusted `learner_answer`, JSON `{"score": n}`) plus story/verify/lookup prompts.
- **Seed assets**: `seed_assets.ex:84-98`; add `default_root("es")` (e.g. `priv/static/uploads/es/seed`) so Spanish story/number clips sync/deploy.

## 2. Listening game (`/vocab/listen`)

Files: `listening_game_live.ex`, `content/listening_grader.ex`, `library/listening_rounds.ex`, `library/listening_history.ex`, `library/listening_misses.ex`.

(a) **What it does**: Auth-only. Setup picks level; 10 published sentences (`listening_game_live.ex:39-42`). Plays `sentences.audio_url` (else chapter audio trimmed by `audio_start_ms/end_ms` via `Library.get_sentence_audio/1:582-601`; browser speechSynthesis fallback). Learner types answer; `ListeningGrader.grade/3` asks DeepSeek for 0..100, pass >=80 with server caps/leniency. URL state (`level,seed,q,a,s,r,m,o`) via `handle_params/3`, reload/reconnect restores; misses feed focus rounds (`ListeningMisses`), recency (`ListeningHistory`) prefers unseen. Setup links number games gated by `@language_features[:number_games]` (`345`).

(b) **Language assumptions**:
- Mount blocks only `"ru"` (`52-57`). Levels hardcoded 1..9: `@levels` (`41`), `parse_level` (`1253-1268`), "HSK" copy (`262,286,319,400,413,442,526`), counts keys 1..9 (`listening_rounds.ex:132-152`), `ListeningMisses @levels 1..9` (`listening_misses.ex:32`) / `missed_counts` keys 1..9 (`180,183`), `ListeningHistory.filter_hsk_level 1..9` (`listening_history.ex:75`). Setup iterates LiveView `@levels`, so `/es` would show HSK 7-9 unless fixed.
- Rounds have **no language filter**: `listening_rounds.ex:91-127,155-172` filters only published/non-custom + level, never `story.language_code`. `usable_sentence?/1:282-286` requires >=3 Han chars (`@minimum_listening_han 3`, `56`) and Chinese greeting/trivial filters (`58-79,288-297`). Spanish stories have zero Han chars -> empty rounds/all-zero counts; Chinese stories can leak into `/es` if only level-filtered.
- LiveView calls: `available_counts()` with no language (`listening_game_live.ex:923`); `missed_counts(user_id, language:)` (`925-928`); `load_focus_ids`/`load_all_miss_ids` pass `language:` (`1353-1364`, `1305-1322`); `load_last_seen` (`1366+`) and both `list_rounds` calls (`fresh_sentence_ids` ~`1289`, `apply_session_params` ~`966`) do not pass language.
- Grader is Mandarin-centric: `listening_grader.ex:85-113` branches only `language == "ru"` (`101-102`); every other language runs Chinese homophone/pinyin/typo/phonetic leniency (`119-189,265-356`) and Han-only `apply_script_score_cap/2:496-501` (caps answers without Han chars at 90). Correct Spanish answers would be capped at 90; Chinese prompt pack (`prompts.ex:674-741`) is Mandarin; `load_pinyin_index/0:350+` loads HSK data.
- UI/audio: rubric copy says English/Chinese/pinyin (`290,599,1463`); shows `sentence.zh_text` and `sentence.pinyin` row (~`700-712`); `audio_text` uses `sentence.zh_text` (language-neutral field, works for es); colocated `.ListeningSentenceAudio` hardcodes `utterance.lang = "zh-CN"` and `startsWith("zh")` (`862-869`).
- Path bug: `listening_path/2:1231-1239` passes literal `"zh"` to `route_language_path/3`; on `/es` this drops the `/es` prefix. `route_prefix/1` returns `""` for `/es`.
- Mobile: `mobile/listening_controller.ex:56-99` already passes `ContentIds.current_language()` and `Languages.levels(language)`; covered once grader/prompt/rounds are language-aware.

(c) **Can Spanish support it? Yes** (`listening_game: true`):
1. Spanish module + `Story` `"es"` inclusion + Spanish seed stories (Spanish in `zh_text`, optional reading in `pinyin`, English in `en_text`).
2. `ListeningRounds`: add `:language` (default `"zh"` for existing tests) to `list_rounds/1` and filter `story.language_code == ^language` in `fetch_sentences/1`; make `available_counts` take language/levels and key by `Languages.levels(language)` (1..6 for es); make usable-sentence filter language-aware — keep Han>=3 + Chinese greetings for zh; for es require non-blank target/en and meaningful length (e.g. >=3 words/8 letters) plus Spanish trivial/greeting exclusions (`hola`, `gracias`, `adiós`, `sí`, `no`, `buenos días`, `por favor`, …). Prefer a language-module predicate over inline branches. `normalize_hsk_level` must accept the language range (1..6).
3. `ListeningGameLive`: replace `"ru"` mount clause with feature check (`Languages.feature?(language, :listening_game)`), so ru redirects and es enters; derive `@levels` from `Languages.levels(language)`, validate with `Languages.parse_level/2`; label categories/summaries via `Languages.level_label/2` (A1.. not HSK) at lines above; pass `language:` to `available_counts`, `fresh_sentence_ids`/`list_rounds`, session `list_rounds`; optionally language-filter `ListeningHistory`. Fix `listening_path/2:1238` to current language and add `/es` to `route_language_path`/`route_prefix`/`language_prefix`. `ListeningMisses` language filters already exist; narrow count map to 1..6 if desired.
4. Grader + Spanish prompt pack: add Spanish `grade_answer_messages/2` (mirror `prompts/russian.ex:393-431`: 100 for correct Spanish, English cap 90, untrusted learner answer, JSON score). In `ListeningGrader.grade/3` add `"es"` branch skipping Chinese leniency and NOT calling Han-only `apply_script_score_cap/2`. Spanish/English share Latin script, so server cannot script-detect; recommended: pass model score through and server-cap only exact/near normalized matches of `en_text` at 90, otherwise trust the Spanish rubric prompt (test Spanish=100, English=90). Payload keys stay `zh_text` (Spanish), `pinyin` (empty/reading), `en_text`.
5. UI/hook: language-aware answer copy/error (`290,599,1463`); hide `pinyin` row when no reading aid; add `data-audio-lang={@language.locale()}` to `#listening-question` and use it in `.ListeningSentenceAudio.speak` instead of hardcoded `zh-CN`/`startsWith("zh")` (`862-869`). Update `test/language_app_web/hook_lifecycle_test.exs:260-310` if hook assertions change. Browser speech is fallback only; seed Spanish sentence clips with Spanish voices.

(d) **Flags**: `listening_game: true`, `number_games: true`.

## 3. Number listening (`/vocab/listen/numbers`)

Files: `numbers_listen_live.ex`, `lib/language_app/numbers.ex`, `content/number_audio.ex`, `lib/mix/tasks/content.generate_number_audio.ex`.

(a) **What it does**: Auth-only. Pick `easy` 1-99 / `medium` 100-999 / `hard` 1,000-99,999 (`numbers.ex:12,64,97-103`); 10 deterministic seeded rounds (`list_rounds/3:253-274`); plays pre-generated clip only (`NumberAudio.ensure_url/2:39-64`, never runtime TTS); learner types digits/Chinese/pinyin; deterministic grade via `Numbers.matches?/2:234-249`. URL state (`level,seed,q,a,s,r,o,e`), reload restores.

(b) **Language assumptions**:
- Mount blocks only `"ru"` (`numbers_listen_live.ex:23-28`). `Numbers` is entirely Mandarin: tables (`numbers.ex:18-56`), `to_chinese/1:129-145`, `colloquial/1`, `digit_by_digit/1`, `to_pinyin/1:184`, `variants/1:168-181`, `parse_answer/1:206-225` (digits or Han), `matches?/2:234-249`, `list_rounds/3:253-274`, `build_round/3:276-299` (`%{id,index,value,chinese,zh_text,pinyin,variants,pinyin_variants}`), `spoken_texts/1:105`, `pregen_texts/0:116`, `normalize_text/1:641-646` (Han/L/digits). Values/ranges/selection are neutral; readings/parsing/matching are Chinese-specific.
- `NumberAudio` is Mandarin: `@key_prefix "seed/audio/numbers"` (`number_audio.ex:18`), `key/2:22-28` hashes `voice <> text`, `ensure_url/2:39-64`, `generate_clip/2:66-97` hardcodes `Speech.default_voice()` (`82`, Chinese). Task `content.generate_number_audio.ex:29-75` iterates `Numbers.pregen_texts()` only; committed clips live under `priv/static/uploads/seed/audio/numbers/*.mp3`.
- UI assumes Chinese (`numbers_listen_live.ex:231,374,433-441`, `font-cjk`); `audio_url_for/1:684-692` reads `%{zh_text: zh_text}` and calls `NumberAudio.ensure_url(zh_text)` without language. `numbers_path` uses `scoped_path` (process language from `LanguageHook`), so `/es` paths work once `language_path`/prefix helpers do.

(c) **Can Spanish support it? Yes** (`number_games: true`):
1. Generalize `Numbers` with language parameter or language strategy modules (Mandarin/Spanish), keeping catalogs/ranges/RNG. Implement Spanish 0..99,999: `cero..nueve`, teens, `veintiuno/veintiún`, `treinta y uno`, `cien/ciento`, `mil`/`veintiún mil`, etc.; produce accepted `variants` (standard + common alternative spellings; digits always accepted via `parse_answer`). Return spoken text in `zh_text` (legacy, language-neutral) and reading in `pinyin` (or add neutral keys + update UI). For es `parse_answer`/`matches?`: accept ASCII digits + Spanish words normalized accent-insensitively (strip accents/diacritics/punctuation/hyphens/case, compare to `variants(number)`), not Han-only. Neutralize `spot_round` target label fields (`target_chinese`/`target_pinyin`).
2. `NumberAudio`: accept `:language` (default `"zh"`) in `key/ensure_url/generate_clip`; language-scoped key prefix (`seed/audio/numbers` zh, `es/seed/audio/numbers` es; include language/voice in hash); synthesize with `Speech.default_voice(language)` (Iron Law pinned default female voice, no per-request voice override for number clips). Extend `content.generate_number_audio` with `--language es` (or loop supported languages), generating Spanish `pregen_texts` into `priv/static/uploads/es/seed/audio/numbers/`; commit clips and ensure `SeedAssets.default_root("es")` sync/deploy.
3. `NumbersListenLive`: replace `"ru"` mount clause with `:number_games` feature guard; pass `language_code` into `Numbers` and `NumberAudio.ensure_url(text, language: lang)`; update copy/placeholder/correct-answer labels for es (remove Chinese/pinyin wording, keep digits/words); `audio_url_for/1` accepts language. Keep easy/medium/hard range labels (neutral).
4. Tests: `numbers_test.exs` Spanish readings/parsing/matching/variants/determinism; `number_audio_test.exs` assert es key prefix + `Speech.default_voice("es")` and unchanged zh prefix/voice; `numbers_listen_live_test.exs` add `/es/vocab/listen/numbers` flow, Spanish grading, reload restore; clips are pre-generated so tests need `NumberAudio.generate_clip(text, language: "es")` via `SpeechFake` + storage.

(d) **Flags**: `number_games: true` (only UI read is `listening_game_live.ex:345`; route guard must be added in mount).

## 4. Spot Your Number (`/vocab/listen/numbers/spot`)

File: `number_spot_live.ex`.

(a) **What it does**: Auth-only bingo: shows target number, plays deterministic 8-number sequence (`Numbers.spot_round(level, seed, total: 8, target_count: 1)`), tap only while target plays; `Numbers.judge_spot/2:375-399` checks clip index + offset (`hit_window_ms:609`); 3 lives, 5 rounds; URL state (`level,seed,r,lives,phase,result`).
(b) **Language assumptions**: `"ru"`-only mount guard (`24`); sequence from `Numbers.spot_round/3:301-372` (`target_chinese`, `target_pinyin`, items `zh_text`/`pinyin`/`variants`); `build_clips_json/1:713-732` calls `NumberAudio.ensure_url(item.zh_text, assume_remote_exists: true)` with no language; template shows digits + `target_chinese` (`363-371`, `font-cjk`); `judge_spot` and `estimate_duration_ms` (`numbers.ex:611`) are neutral.
(c) **Can Spanish support it? Yes**: once `Numbers`/`NumberAudio` are language-aware (section 3), pass language into `spot_round`, `build_clips_json`/`ensure_url`, show Spanish target words instead of Chinese (neutral/language-specific target field, drop or condition `font-cjk`); replace `"ru"` mount guard with `:number_games` feature guard. Tests: extend `number_spot_live_test.exs` with `/es/vocab/listen/numbers/spot`, Spanish clips/URLs/target labels, reload/playing restore, tap judging.
(d) **Flags**: `number_games: true`.

## 5. Tone guesser (`/vocab/tone-guess`) — Mandarin-only

Files: `tone_guess_live.ex`, `vocabulary/tone_pairs.ex`, `vocabulary/tone_pools.ex`, `vocabulary/sentence_rounds.ex`.

(a) **What it does**: Auth-only. Setup picks curated Easy/Medium/Hard/Expert pool, own saved words, or sentence mode at HSK level 1..9 (`@levels 1..9:37`). Word mode pairs dictionary entries with same segmental pinyin but different tones (`TonePairs.list_rounds/1`, `tone_pairs.ex:109-168`, pairing on `base_pinyin`/`tone_signature` `203-214`), asks which audio was heard. Sentence mode blanks words in an HSK sentence with tone-contrasting substitutes (`SentenceRounds.list_rounds/1`; `Pinyin` alignment + sentence pinyin `sentence_rounds.ex:166-197`). Audio uses stored word/sentence `audio_url` with browser speech fallback hardcoded `zh-CN`/`startsWith("zh")` (`tone_guess_live.ex:1117-1133,1230-1246`). Up to 20 rounds; URL state (`set,level,seed,q,picked,ans,c,words`); `tone_guess_path/2` hardcodes `"zh"` (`1576-1584`).

(b) **Language assumptions**: Mandarin-only: `TonePools` curated HSK pools from `priv/data/hsk_words.json` (`tone_pools.ex:1-56`); `TonePairs` pinyin tone stripping/pairing with NO language filter in `fetch_entries/1` (`tone_pairs.ex:180-188`); `SentenceRounds` requires Han tokens + pinyin alignment, no language filter (`sentence_rounds.ex:93-140`); HSK labels/copy (`tone_guess_live.ex:239,329,1634-1688`); zh-only speech fallback. Mount blocks only `"ru"` (`42`), so `/es/vocab/tone-guess` would mount and could mix Spanish entries (accented readings in `pinyin`; `base_pinyin` strips Spanish accents too) unless gated.

(c) **Can Spanish support it? No directly** — Spanish has no tones. Recommended: `tone_guesser: false` and gate `ToneGuessLive.mount` on `Languages.feature?(language, :tone_guesser)` (flash + redirect like Russian); links already hidden via flags (`library_live.ex:995`, `vocab_live.ex:958`). If a Spanish non-tone mode is later wanted:
- **Accent/stress or sound-alike pairs (closest reuse)**: generalize `TonePairs`/`TonePools` with `:language`/`language_code` filter and CEFR 1..6. Spanish dictionary must store accented reading in `pinyin` and distinct words in `simplified` (e.g. `papa/papá`, `el/él`, `mas/más`) so `base_pinyin` grouping can pair stress contrasts — better, add explicit Spanish pairs/pools instead of HSK `TonePools`. Needs Spanish word audio via `Speech.default_voice("es")` only (Iron Law; never story/cast voices for standalone words), new copy (no "tone"), CEFR labels, fix `tone_guess_path/2` literal `"zh"`, locale-aware browser fallback. Sentence mode additionally needs `SentenceRounds` language filter + Spanish tokenizer/token matching without pinyin — large overlap with listening game; defer.
- **Minimal-pair phoneme game** (`perro/pero`, `casa/caza`): needs Spanish phonetic data + curated pools + tests; separate feature.
At launch: false flag + route feature guard + redirect tests suffice.

(d) **Flags**: `tone_guesser: false`, `tones: false`, `tone_colors: false`.

## 6. Practice / pronunciation assessment (`/practice`, `/practice/setup`)

Files: `practice_live.ex`, `practice_setup_live.ex`, `practice.ex`, `practice/assessment*.ex`, `practice/pinyin.ex`, `practice/policy.ex`, `practice/tone_targets.ex`.

(a) **What it does**: Auth-only word/sentence pronunciation practice; browser records via `.PitchRecorder`, `POST /practice/assess` calls `Practice.Assessment` (TonePerfect) returning per-syllable initial/final/tone scores; `Practice.Policy` maps decisions; pitch/tone chart rendered by `PracticeComponents`. Item selection (words/sentences, HSK level 1..9) is URL-driven. Model word audio uses `Practice.resolve_item_audio`/`WordAudio` (language-aware via dictionary entry `language_code`).

(b) **Language assumptions**: TonePerfect is Mandarin syllable/tone API (`practice/assessment.ex:1-105`; `assessment/tone_perfect.ex:1-60`; syllable `hanzi/pinyin/initial/final/tone`); `Practice.Policy`, `ToneTargets`, `ReferenceContour`, `Sandhi`, `Practice.Pinyin` are Mandarin-only (`practice/pinyin.ex:1-80`). `Practice.assessment_enabled?/0:520-543` checks global config/adapter/key, not language. Desktop `PracticeLive`/`PracticeSetupLive` mount only block `"ru"` (`practice_live.ex:35`, `practice_setup_live.ex:22`) and never check `feature?(:assessment)`; nav hidden by `layouts.ex:171`, but direct `/es/practice` would mount Mandarin practice. Mobile practice controller checks `feature?(:assessment)` (`mobile/practice_controller.ex:68,235`); desktop `practice_controller.ex:66` checks only `assessment_enabled?`. Levels hardcoded 1..9 (`practice_live.ex:31`, `practice_setup_live.ex:18,676-685`). `Practice.list_practice_words/1:72-80` and `list_practice_sentences/1:101-122` do NOT filter `language_code` (would mix Chinese/Spanish entries).

(c) **Can Spanish support it? Not now — recommendation: `assessment: false`**. Gate `PracticeLive`/`PracticeSetupLive` mounts on `Languages.feature?(language, :assessment)` (replace `"ru"` clause) and add language-feature check in desktop `practice_controller.assess/2`. Future Spanish practice requires a non-tone pronunciation assessment adapter, language-dispatched policy/chart (stress/phoneme not tone), language-filtered `list_practice_words`/`list_practice_sentences`, CEFR 1..6 levels/copy.

(d) **Flags**: `assessment: false`.

## 7. Vocabulary / flashcard listening & hover dictionary

- **Flashcards listening mode** (`flashcards_live.ex`): already language-scoped (`language_code` queries `94-171,578-582`, `in_language_scope?/2:652-657`); `read/listen/both` modes (`54,1073-1082`) play word audio via `Library.get_word_audio/1` (`995-1008`, `library.ex:516-532`) or reference sentence audio (`1010-1031`). Spanish needs dictionary entries + word audio generated with `Speech.default_voice("es")` (`content/word_audio.ex:85-91,122,375-382`) — no game-specific change beyond Speech/Languages/dictionary seed; verify Reading/pinyin display handles blank `pinyin` (`reader_helpers.ex:164-185`).
- **Vocab listening links** (`vocab_live.ex:958-995`): gated by `:tone_guesser`/`:listening_game`; navigate via `route_language_path(@route_prefix, @language, ~p"/vocab/listen")`; helpers must recognize `/es` so links stay `/es/vocab/listen`.
- **Sentence link/reference** (`Vocabulary` `reference_sentence_id`: `vocabulary.ex:863-972,1209-1226`; `StoryLinker:1-125`; mobile `sync.ex:441-445`): language-agnostic; works once Spanish sentences/tokens/dictionary exist.
- **Reader hover dictionary** (`reader_live.ex:189,1223-1238` passes `story.language_code` to `WordBreakdown.build_cards/2`; `content/word_breakdown.ex:82,92,469` defaults `"zh"` and hardcodes `where d.language_code == "zh"` fallback; cards via `reader_components.ex:544-570`; `ReaderHelpers` pinyin helpers `reader_helpers.ex:164-185`). Needs Spanish tokenizer + Spanish dictionary/seed stories, parameterize hardcoded zh chunk query, avoid pinyin-only display when `reading_aid` false. `Content.WordLookup` already groups by `language_code` (`word_lookup.ex:132,255-267`) and passes `language:` to DeepSeek lookup, covered by Spanish prompt pack.

## 8. Tests & fixtures checklist

Existing tests default to Chinese fixtures (`test/support/fixtures.ex:100` story, `:157-174` sentence `zh_text: "你好。"`/`pinyin`/`en_text`) and unprefixed `/vocab/...` URLs.
- `test/language_app_web/live/listening_game_live_test.exs`: add Spanish fixtures (`story_fixture(%{language_code: "es", hsk_level: 1})`, Spanish `zh_text`/`en_text`); test 6 CEFR categories A1..C2 (no HSK), `/es` patch prefix stays `/es`, reload/reconnect restores sentence, language-scoped misses/history, Spanish 100 / English 90 grading.
- `test/language_app/library/listening_rounds_test.exs`: language filter isolation, non-Han usable filter, CEFR level range.
- `test/language_app/library/listening_misses_test.exs`: already has zh/ru isolation (`~58-83`); add es.
- `test/language_app/content/listening_grader_test.exs`, `russian_content_test.exs:209-262`: add Spanish prompt-pack rubric + cap tests with a fake adapter (`FakeSpanishDeepSeek` or generalize `FakeRussianDeepSeek`).
- `test/language_app_web/live/numbers_listen_live_test.exs`, `number_spot_live_test.exs`: use `SpeechFake` + pre-generated clips (`NumberAudio.generate_clip(text, language: "es")` with local storage); test `/es/vocab/listen/numbers` and `/spot` setup/play/grade/reload; keep `/ru` redirect tests.
- `test/language_app/content/number_audio_test.exs`: es key prefix (`es/seed/audio/numbers/`) + `Speech.default_voice("es")`; zh unchanged.
- `test/language_app/numbers_test.exs`: Spanish conversion/parse/match/variants/determinism/spot window.
- `test/language_app_web/live/language_switching_test.exs:293-336`: currently asserts `/ru` hides links and `/ru/vocab/listen` redirects; add es assertions (listening/numbers links visible, `/es/vocab/listen` works, tone-guess/practice links absent and direct routes redirect); check `/zh` prefix tests.
- `test/language_app/languages_test.exs`: Spanish features/levels/labels/speech assertions.
- `test/language_app_web/hook_lifecycle_test.exs:260-310` inspects `.ListeningSentenceAudio` source; update if locale changes assertions.
- Audio fixtures: zh number clips at `priv/static/uploads/seed/audio/numbers/*.mp3`; es clips belong at `priv/static/uploads/es/seed/audio/numbers/*.mp3` and sync via `SeedAssets`/deploy. Spanish story sentence clips come from Spanish seed manifest (`Sentence.audio_url`/chapter clips). Standalone Spanish word clips use only the single default female Spanish voice (`default_voice("es")`), never story/cast voices.

## 9. Suggested implementation order

1. Spanish language module/registry/router/helpers + `Speech` Spanish voice + `Story` language inclusion + `SeedAssets.default_root("es")`.
2. `ListeningRounds`/`ListeningMisses` language+levels, Spanish prompt pack, `ListeningGrader` `"es"` branch (grading tests first).
3. `ListeningGameLive` feature gate, levels/labels, paths, copy, hook locale; enable `listening_game: true`.
4. `Numbers`/`NumberAudio` language abstraction + Spanish number words/audio task; update `NumbersListenLive`/`NumberSpotLive` gates, copy, paths, audio calls; enable `number_games: true`.
5. `ToneGuessLive`/`PracticeLive`/`PracticeSetupLive`/desktop practice controller feature guards (keep `tone_guesser: false`, `assessment: false`); update tests.
6. Targeted `mix test`, then `mix precommit`.
