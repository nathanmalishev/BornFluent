# Adding Russian as a second language (with a language switcher)

**Status:** research only (no code changes). Researched 2026-12-29.
**Question:** How would we make BornFluent a two-language app (Mandarin + Russian) with a switcher, keeping stories generated separately, revisiting the provider APIs and the Fly.io volume?

## Summary

Feasible, and Russian content should be **generated independently** rather than translated from Chinese. BornFluent is currently monolingual in three layers: data (`stories.hsk_level`, `sentences.zh_text/pinyin/en_text`, `dictionary_entries.simplified/pinyin`, `tokens.surface/hsk_level`), pipeline (`Prompts`, `Validator`, `Tokenizer`, `HskImport`, `SeedManifest`, `ContentIds`), and UI/features (pinyin, tone colors, tone guesser, number listening, TonePerfect). The hard part is **not** Russian audio — Azure has mature ru-RU voices — it is **Russian morphology** (inflected words must map to dictionary lemmas), the **vocabulary/level dataset** (no verified Russian-native CEFR list; licensing is CC BY-SA), and extracting Chinese-specific prompts/validators/features behind a per-language module. The Fly volume holds only SQLite; Russian media lives in the image and R2, so 1 GB is still likely enough today, but 2 GB + offsite SQLite backups is the safer call.

## 1. How language switching should work

### URL is the source of truth
Follow the repo's Iron Law: resumable UI state must round-trip through the URL.
- Canonical language prefix: `/zh/...` and `/ru/...` (e.g. `/ru`, `/ru/stories/123`, `/ru/vocab`). Keep `/` redirecting to the default language (`zh`) or the user's saved preference, and keep legacy `/stories/:id` redirecting to `/zh/stories/:id` so existing links/mobile clients do not break.
- Add a language switcher in the header that patches/navigates to the equivalent route in the other language (preserving current story/screen when it exists in that language; otherwise the language library).
- Store `user_settings.default_language` only as a convenience default for `/` redirects. Do it in `handle_params/3` so refresh, LiveView reconnect, and back/forward restore the language (and write a reload/param test, per AGENTS.md).
- Mobile API: add an optional `language` query parameter (`/api/v1/catalog?language=ru`, `/api/v1/dictionary?language=ru`), defaulting to `zh`. Include `language` in catalog/dictionary/story payloads and custom-story creation. Existing mobile clients keep working unchanged.

### Data model
Add `language_code` (`"zh"`, `"ru"`, ISO 639-1) everywhere content is language-owned:
- `stories.language_code` (default `"zh"`, backfill existing rows)
- `dictionary_entries.language_code` (default `"zh"`) — **unique index must become `(language_code, headword, reading)`**, not `(simplified, pinyin)`
- `custom_story_requests.language_code`
- Progress tables (`user_word_progress`, `user_story_progress`, etc.) already point at dictionary-entry/story IDs, so they inherit language; filter vocabulary/library views by joining on the content row. A learner can learn both languages, so don't collapse progress to one global language.
- `user_settings`: `pinyin_mode` and `tone_colors` are Mandarin-specific. Either add generic `reading_aid_mode` / `reading_aid_enabled` fields per language or gate the existing ones on language. Add `default_language`.
- `stories.level` / `dictionary_entries.level`: HSK 1–9 only fits Chinese. Recommend a language-neutral `level` integer (or `level_code` string) mapped by each language module: Chinese `1..9` = HSK 1–9; Russian `1..6` = A1, A2, B1, B2, C1, C2 (or frequency bands). Update validators/prompts/forms to use the language's level list instead of hardcoded `1..9`.
- Naming: the quickest migration keeps `zh_text`/`pinyin`/`hsk_level`/`simplified` columns and adds `language_code`, but that is confusing for Russian. Prefer an additive migration to generic names (`text`, `reading`, `translation`, `headword`, `reading`, `level`) with a backfill and compatibility reader; do it before Russian data lands. Existing Chinese rows/manifest can be normalized in code. `stories.cast` is already JSON and can stay, but its gender role lists in `Content.Cast` are Mandarin-only.

### Per-language behaviour module
Introduce `LanguageApp.Languages` with modules `Languages.Chinese` and `Languages.Russian`, selected by the route/manifest. Callbacks roughly:

```elixir
@callback code() :: String.t()              # "zh", "ru"
@callback locale() :: String.t()            # "zh-CN", "ru-RU"
@callback level_guidance() :: %{integer() => map()}
@callback tokenize(String.t(), term()) :: [token()]
@callback validate_text(String.t()) :: :ok | {:error, term()}
@callback prompt_messages(operation, level, opts) :: [message()]
@callback speech() :: %{default_word_voice: String.t(), voices: [String.t()], ...}
@callback features() :: %{tones?: boolean(), pinyin?: boolean(), number_game?: boolean(),
                          pronunciation_assessment: :toneperfect | :azure_pa | false}
@callback assessment_adapter() :: module() | nil
```

Chinese delegates to today's `Prompts`, `Validator`, `Tokenizer`, `Speech`, `Cast`, `Numbers`, `TonePools`. Russian implements its own. Features become capability-driven so Russian hides tone/pinyin/number-game UI instead of faking them.

**Storage keys and manifests must include language** to avoid collisions and cross-language mixing:
- Preserve existing Chinese keys (`seed/covers/...`, `seed/audio/...`, `seed/audio/words/...`) for backward compatibility; use `ru/seed/...` (or `seed/ru/...`) for Russian covers/audio/word clips. `WordAudio.key/3` hashes `headword + reading`; prefix with language so identical headwords don't collide.
- Separate manifests: `priv/repo/seed_data/zh/stories.json` (current file can stay at its path and be read as zh) and `priv/repo/seed_data/ru/stories.json`; dictionaries `priv/data/zh/hsk_words.json` and `priv/data/ru/...`.
- `SeedManifest` currently matches existing stories by `source: "seed"` + `cover_image_url`, falling back to `(hsk_level, title_zh)`. Include language in the match key so a Russian story can never overwrite a Chinese one. `Release.setup/0` imports the dictionary only when `dictionary_entries` is empty; change it to check **per language** so adding Russian imports Russian without re-importing Chinese.
- `ContentIds` (mobile deterministic IDs) currently reads one `hsk_words.json` + one `stories.json`, with DB offsets for custom rows. Make it per-language (preserve all existing Chinese ID ranges exactly; give Russian its own range or namespace under `language`). `CatalogCache` and `MediaManifest` caches are global; key them by language and avoid one giant manifest for both languages (mobile shouldn't download Russian media to read Chinese).

## 2. Stories / content pipeline must be language-specific

Yes — generate Russian stories separately. Do **not** machine-translate Chinese stories: HSK vocabulary/grammar constraints, pinyin, Chinese punctuation, role nouns, and grammar checks are all Chinese-specific.

What changes:
- **Prompts** (`lib/language_app/content/prompts.ex` is hardcoded Mandarin/HSK/pinyin/zh_text/en_text and role nouns): split into language prompt packs. Russian prompts need CEFR/level guidance, Cyrillic-only rules, Russian punctuation, Russian role/name guidance, and likely a reading aid (stress marks/ё) instead of pinyin. Keep JSON schema shape but make target text/reading/translation language-neutral.
- **Validator** (`content/validator.ex` hardcodes `\p{Han}`, Chinese punctuation, pinyin regex, HSK levels, Mandarin role nouns): implement a Russian validator checking Cyrillic text, punctuation, tokenization/lemmatization coverage, level bounds, speaker/cast integrity, and translation. Keep `pinyin`/reading validation optional or stress-mark-specific.
- **Tokenizer** (`content/tokenizer.ex` is Han longest-match): Russian needs whitespace/punctuation tokenization plus lemmatization (`pymorphy3` MIT, `Natasha`/`razdel` MIT) so inflected surface forms resolve to dictionary lemmas. Store both `surface` and `lemma`/dictionary link; character offsets still let `Content.Timing` map Azure word boundaries onto tokens (verify with actual Russian WordBoundary events).
- **Dictionary import**: write a Russian importer analogous to `HskImport`; import fields include headword, stress/reading, English glosses, POS/gender/aspect, frequency rank, level. Source/licensing in §4.
- **TTS**: `scripts/azure_tts_timing.py` already derives `xml:lang` from the voice name (`ru-RU-...` → `ru-RU`), so the script itself is close to reusable. `Content.Speech` hardcodes `@default_voice "zh-CN-XiaoxiaoNeural"`, Chinese voice pools, and `default_voice/0`; `Practice.WordAudio.build_ssml/2` hardcodes `xml:lang='zh-CN'`. Make voice + locale + default word voice language-configured. **Iron Law update needed:** the repo rule pins every standalone word/tone clip to `zh-CN-XiaoxiaoNeural` via `Speech.default_voice/0`; for Russian, amend it to “one single default female voice per language” and pin e.g. `ru-RU-SvetlanaNeural` (or `ru-RU-DariyaNeural`) for all Russian word clips; never use story/character voices for word audio.
- **Cast/gender**: `Content.Cast` has Mandarin role-noun gender maps; Russian needs its own or rely on model-declared character genders and validate consistency. Azure Russian voices include limited female/male pairs (Svetlana/Dariya female, Dmitry male; newer MAI-Voice-2.x Lev/Masha/etc.), so multi-voice stories are possible but the pool is smaller than Mandarin.
- **Seed generation**: `SeedGenerator`/`Pipeline`/workers key off `hsk_level` and slug (`hsk1-...`); parameterize language, level, slug prefix (`ru-a1-...`), manifest path, and deepseek prompt pack. Add `mix content.import_ru` / `--language ru` flags to generation/publish tasks; keep `--language zh` default.
- **Custom stories, community, credits**: `CustomStories` validates word lists against the HSK dictionary and charges per Chinese word token. Scope requests/stories/word pools by language; tokenize/credit per language; validate against that language's dictionary; scope community browser/upvotes levels to language; voice options per language.
- **Vocabulary import/definition lookup/listening grader**: `Vocabulary` word import and `WordLookup` prompts are Chinese-form specific; `ListeningGrader` loads `priv/data/hsk_words.json` directly (line ~343) — parameterize by language. Vocab search already matches `zh_text`/pinyin/English; generalize to target text/reading/translation and lemmatized tokens.

## 3. APIs used — revisited for Russian

| Provider | Current use | Russian assessment |
|---|---|---|
| **DeepSeek** | OpenAI-compatible `/chat/completions`, JSON mode, `deepseek-flash` generation and `deepseek-v4-pro` verifier; lookup/grading | Models are multilingual in practice, but DeepSeek docs make **no Russian coverage claim**, document token ratios only for English/Chinese, and JSON mode can return whitespace content when JSON is unparseable. JSON mode also requires the word “json” + example in the prompt (already effectively present). Context 1M / max output 384K, concurrency limits 2500 flash / 500 pro, documented pricing. **Action:** run a small Russian pilot per level, measure Cyrillic token inflation with the offline tokenizer, budget `max_tokens` accordingly, and ensure the client retries whitespace/blank content as invalid JSON. Provider is behind a behaviour, so a different OpenAI-compatible model is a config/adapter swap if Russian quality is weak. |
| **Azure AI Speech TTS** | `scripts/azure_tts_timing.py` (SDK or WebSocket) for MP3 + WordBoundary timings; `Practice.WordAudio` via REST; zh-CN voice pools | `ru-RU` is a supported TTS locale with neural voices: **Svetlana (F)**, **Dariya (F)**, **Dmitry (M)**, plus newer MAI-Voice-2/2.1 voices (Lev/Masha/Grant/Harper). WordBoundary, SSML `xml:lang`, and 24 kHz/48 kbps mono MP3 are global TTS capabilities, not locale-gated, but verify Russian timing output end-to-end before relying on it (agent could not re-fetch the word-boundary/audio-format pages this session). |
| **TonePerfect** | Mandarin pronunciation assessment (syllables/initial/final/tone) | Now has **experimental ru-RU** at word/phoneme level: `pronunciation` + `completeness` only; **no lexical stress, tone, or intonation**; max 320 words / 120 s. Not equivalent to Chinese tone feedback. Current `Practice.Assessment` result contract (`initial`/`final`/`tone`) is Mandarin-shaped and would need a Russian contract or feature-gate. |
| **Azure Pronunciation Assessment** | not currently used | Supports `ru-RU` (per Azure language support table, 33 locales) and can score accuracy/fluency/prosody; a viable optional Russian Practice adapter later if TonePerfect's beta detail is insufficient. |
| **Cloudflare R2** | private media storage, SigV4 presigned URLs | Adding Russian roughly doubles seed media (~234 MB → ~450–500 MB, ~15k → ~30k objects). Well inside R2 free tier (10 GB-month, 1M Class A, 10M Class B, free egress) and object count is unlimited. Keep boot `SeedAssets.sync!`, but split media manifests per language so the 512 MB machine doesn't hash/serve one giant combined manifest. |

## 4. Russian vocabulary, morphology, stress, licensing

- **No verified Russian-native CEFR word list.** Machine-readable option found: `propush/sloveli-wordlist` (~6k meanings, A1–C2, CC BY-SA 4.0) but levels are inherited from English CEFR sources and the project is small. Better: derive your own level bands from permissively licensed frequency lists — Leipzig Corpora (CC BY 4.0), Leeds/Sharoff lists (CC BY 2.5), or DetCorpus children's frequency lists (CC0) — cross-check against Sloveli, and keep your own `level` column.
- **Dictionary data:** OpenRussian CSVs (CC BY-SA 4.0; Wiktionary-derived) and/or Kaikki/Wiktextract Russian (Wikimedia/Wiktionary, CC BY-SA; JSONL is huge, extract needed fields). Both are share-alike; isolate derived data, ship attribution, and revisit the missing in-app attribution/licensing screen.
- **Morphology/tokenization:** `pymorphy3` (MIT, OpenCorpora dictionary, lemmatisation, ё support) is the pragmatic offline pipeline choice; `Natasha`/`razdel` (MIT) for tokenisation. Avoid UD Russian-SynTagRus/UDPipe models (CC BY-NC-SA 4.0 — non-commercial) and verify any spaCy Russian model license before using it.
- **Stress marks (pinyin analogue):** `RUAccent` (MIT code, ONNX CPU offline; weights downloaded/cached — check weights license too) restores `ё` and inserts `+` before stressed vowels; monosyllables usually unmarked. Store an explicit stress position/reading, not just generated text.
- **Graded-reader corpora:** MeloLingua has 10 Russian stories (A1/A2) but its data is CC BY-NC 4.0 — use only as a format/QA reference; generate your own stories.

## 5. Fly.io volume / single-node check

**Current shape:** 1 GB volume `data` mounted at `/data`, SQLite (`ecto_sqlite3`, WAL) + Oban SQLite, one `shared-cpu-1x` 512 MB machine, `--ha=false`, `auto_stop_machines=off`, `min_machines_running=1`; media in R2, not on the volume.

**Facts (Fly.io docs):**
- A volume attaches to **exactly one Machine**; it cannot be shared across machines. It lives on local NVMe in one region, with no automatic replication. Max size 500 GB; can be extended, **cannot be shrunk**.
- Daily block snapshots, default retention **5 days** (configurable 1–60); snapshots are incremental; docs say snapshots shouldn't be your primary backup method.
- Fly's own guidance warns a single Machine + single volume means **downtime on every deploy and on host/network failure**, acceptable only with a custom backup procedure. Multi-machine SQLite requires LiteFS (beta) or moving to Postgres.
- Pricing: volume ~$0.15/GB-month, snapshots $0.08/GB-month (first 10 GB free), shared-cpu-1x 512 MB ~$3.69/month (verify current pricing page).
- R2 Standard free tier: 10 GB-month, 1M Class A, 10M Class B ops/month, free egress; unlimited objects. Standard storage $0.0185/GB-month after the Jan 2027 price change; billing rounds up.

**Assessment:**
- Media growth is **not** a volume concern: Russian covers/audio stay in the Docker image and R2. It does increase image size (~+200–250 MB) and boot sync time, and R2 stays comfortably free.
- SQLite content growth is small: estimate ~15–50 MB total for ~22k dictionary rows + 40 stories/sentences/tokens; WAL can temporarily grow during imports. **Per-user progress dominates** (rough estimate: 1,000 users × 2,000 tracked words × ~80 B ≈ 160 MB; 10k users ≈ 1.6 GB). So 1 GB will probably survive Russian, but headroom depends on user count.
- **Recommendation:** extend the volume to **2 GB** (about $0.30/month) before/with the Russian launch as cheap headroom, and enable auto-extend; keep `VACUUM INTO`/`.backup` SQLite copies uploaded to private R2 on a schedule (WAL-safe) instead of relying only on Fly snapshots; raise `snapshot_retention` to 14–30 days. Never plan to shrink. Stay single-node SQLite for now, but treat it as an explicit single-point-of-failure decision; a second machine would require Litestream/Prometheus-style replication or Postgres, plus revisiting singleton `RateLimiter` ETS and `PersistentTerm` caches.
- **512 MB RAM watch-item:** `MediaManifest` scans/hashes every seed file and stores the full key list in `:persistent_term`; doubling to ~30k files and two languages could pressure 512 MB and adds boot CPU. Split the manifest per language, cache lazily, and/or precompute the seed manifest at build time so boot sync doesn't walk every file.

## 6. Suggested delivery order

1. **Abstraction first (no behavior change):** introduce `Languages` behaviour/registry, wrap Chinese prompts/validator/tokenizer/voices/features, add language prefix routing + switcher with URL-driven state and tests.
2. **Schema + storage namespacing:** add `language_code`/generic content fields with migrations/backfill, language-aware unique indexes, per-language manifests/keys/`ContentIds`/mobile API params (preserve Chinese IDs and old URLs).
3. **Russian data:** pick frequency list + OpenRussian/Kaikki dictionary, build importer + pymorphy3/razdel pipeline + stress reading, add attribution.
4. **Russian generation:** Russian prompt pack, validator, Azure Russian voices/default word voice, seed manifest/publish tasks; pilot one story per level and manually QA grammar/stress/translations.
5. **Feature gating + custom stories:** hide tone/pinyin/number/tone-guesser for Russian or add Russian equivalents; scope custom stories/community/credits/progress by language; optionally add TonePerfect ru-RU or Azure Pronunciation Assessment adapter (new result contract).
6. **Infra:** grow volume to 2 GB, snapshot retention + offsite SQLite backup, split media manifest per language, verify R2 sync and mobile media manifest with Russian keys.

## Sources

- Azure AI Speech language/voice support (TTS + pronunciation assessment): https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-support?tabs=tts
- Azure Pronunciation Assessment: https://learn.microsoft.com/en-us/azure/ai-services/speech-service/how-to-pronunciation-assessment
- DeepSeek pricing/models: https://api-docs.deepseek.com/quick_start/pricing
- DeepSeek rate limits: https://api-docs.deepseek.com/quick_start/rate_limit
- DeepSeek JSON mode: https://api-docs.deepseek.com/guides/json_mode
- DeepSeek token usage: https://api-docs.deepseek.com/quick_start/token_usage
- TonePerfect capabilities/API: https://api.toneperfect.app/v1/capabilities , https://api.toneperfect.app/docs
- OpenRussian dictionary data (CC BY-SA 4.0): https://github.com/Badestrand/russian-dictionary
- Wiktionary Russian frequency lists: https://en.wiktionary.org/wiki/Wiktionary:Frequency_lists/Russian
- Leipzig Corpora: https://wortschatz.uni-leipzig.de/en/download/Russian (CC BY 4.0; via Wiktionary list)
- DetCorpus Russian frequency lists (CC0): https://github.com/Digital-Pushkin-Lab/Russian-Word-Frequency-Lists-for-Children
- Sloveli CEFR wordlist (CC BY-SA 4.0): https://github.com/propush/sloveli-wordlist
- pymorphy3 (MIT): https://pymorphy3.readthedocs.io/en/latest/
- Natasha (MIT): https://github.com/natasha/natasha
- RUAccent (MIT code): https://github.com/Den4ikAI/ruaccent
- Kaikki Russian (Wiktextract/Wiktionary, CC BY-SA): https://kaikki.org/dictionary/Russian/index.html
- MeloLingua language stories (data CC BY-NC 4.0): https://github.com/MeloLingua/melolingua-language-stories-dataset
- Fly volumes overview: https://fly.io/docs/volumes/overview/
- Fly volume snapshots: https://fly.io/docs/volumes/snapshots/
- Fly volume manage/extend: https://fly.io/docs/volumes/volume-manage/
- Fly pricing: https://fly.io/docs/about/pricing/
- Fly Elixir SQLite guide: https://fly.io/docs/elixir/advanced-guides/sqlite3/
- Cloudflare R2 pricing: https://developers.cloudflare.com/r2/pricing/
- Cloudflare R2 limits: https://developers.cloudflare.com/r2/platform/limits/
