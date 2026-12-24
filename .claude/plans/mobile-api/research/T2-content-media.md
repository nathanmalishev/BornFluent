# T2 — Content IDs, catalog/dictionary, media serving, media manifest

Read-only research for `docs/MOBILE_API.md` §3.2, §3.3, §4, §5, §6.5. No project code modified.

## 1. Seed data and manifest restore

### `priv/repo/seed_data/stories.json`
- Top-level keys: `attribution`, `generated_at`, `generator`, `schema_version` (=1), `stories`, `stories_by_level`, `story_count` (=123).
- `stories` has **123** entries, all `status: "published"`, all `source: "seed"`.
- Story keys (all stories): `cast`, `chapters`, `cover_image_url`, `description`, `generation`, `hsk_level`, `published_at`, `slug`, `source`, `status`, `title_en`, `title_zh`, `verification`, `verification_notes`, `verification_status`, `verified_at`, `word_audio`.
  - Story 1: `slug: "authored-hsk1-01"`, `title_zh: "你好！"`, `title_en: "Hello!"`, `cover_image_url: "seed/covers/authored-hsk1-01.svg"`, `published_at: "2026-12-21T07:15:56Z"`, `cast` includes `characters`, `genders`, `voices`.
  - **There is no `slug` column on the DB `stories` table** (see §2); slug lives only in the manifest and inside `cover_image_url` (`seed/covers/<slug>.svg`). API slug must come from the manifest or be derived from cover key.
  - `cover_image_url` values: 123 distinct `seed/covers/<slug>.svg` keys; all 123 files exist under `priv/static/uploads/`.
  - `(hsk_level, title_zh)` is **not unique**: 123 stories but only 120 distinct pairs (3 collisions). Do not rely on the fallback `(hsk_level, title_zh)` matching alone.
- Chapter keys: `audio_duration_ms`, `audio_url`, `position`, `sentences`, `title_en`, `title_zh`. Example: `seed/audio/authored-hsk1-01/chapter-1.mp3`, `audio_duration_ms: 36144`.
- Sentence keys: `audio_end_ms`, `audio_start_ms`, `audio_url`, `en_text`, `english_audio_url`, `pinyin`, `position`, `speaker`, `tokens`, `zh_text`.
- Token keys: `char_end`, `char_start`, `dictionary_pinyin`, `dictionary_simplified`, `end_ms`, `hsk_level`, `pinyin`, `position`, `start_ms`, `surface`.
- Totals verified from the file: **123 stories, 211 chapters, 1,783 sentences, 15,349 tokens**.
  - 256 tokens have `dictionary_simplified: null` and `dictionary_pinyin: null` (names/places like 思齐, 雪丽, 英国, 俄罗斯, 北京大学) → mobile `dictionaryEntryId: null`.
  - All 256 unmatched are absent (both fields nil); there are 0 tokens with a non-null dictionary pair missing from `hsk_words.json`.
- Every non-null manifest audio key (chapter, sentence, english sentence) exists on disk. Every manifest `word_audio` key (8,664 entries across stories) also exists on disk.
- ID ranges from this exact manifest order: chapters max `12303`; sentences max `12303006`.

### `priv/data/hsk_words.json`
- JSON array of **11,092** rows; unique `(simplified, pinyin || "")` = **11,008**; 82 duplicate keys, 84 extra rows.
- Row fields (union): `source_id`, `simplified`, `traditional`, `pinyin`, `definitions` (array of strings), `hsk_level`, `pos`, `frequency_rank`, plus optional `variants`, `traditional_variants` (39 / 34 rows; ignored by schema/import).
- First occurrences in file order (mobile dictionary IDs must use this order, 1-based, skip duplicate `(simplified, pinyin)`):
  - `你 / nǐ` → **271**
  - `谢谢 / xièxie` → **410**
  - `今天` 181, `老师` 209, `朋友` 284, `我们` 381, `学校` 421.
- Loaded by `LanguageApp.Content.HskImport` (`lib/language_app/content/hsk_import.ex`):
  - `read_json/1` reads list; `merge_records/1` groups by `{simplified, pinyin}`, merges duplicates (min hsk_level, min non-null frequency_rank, first non-empty traditional/pos by `{hsk_level, frequency_rank, source_id, simplified}`, union of definitions), then **sorts by `{hsk_level, simplified, pinyin}`** and upserts in batches of 100.
  - Because import sorts/reorders and duplicates merge definitions, **DB `dictionary_entries.id` order and merged definitions are not the same as file-order mobile IDs**. Build the mobile ID map by reading `priv/data/hsk_words.json` in file order (first occurrence), not from DB IDs.
  - `HskImport` doc notes 11,092 records → 11,008 unique pairs (82 duplicate keys).
- Also cached/read elsewhere: `ListeningGrader.load_pinyin_index/0` reads `priv/data/hsk_pinyin_index.etf` (fallback `priv/data/hsk_words.json`) into `:persistent_term` (see §6).

### `lib/language_app/content/seed_manifest.ex`
- `default_path/0` → `"priv/repo/seed_data/stories.json"`; `load/1`, `load!/1`, `load_or_empty/1`, `save!/2`, `sort_stories/1`, `count_by_level/1`, `schema_version/0`, `empty/1`.
- `restore!/2` (map or path): rebuilds **all** manifest stories, returns `%{stories, chapters, sentences, tokens}`. Idempotent; called by `priv/repo/seeds.exs`.
- `restore_missing!/2` (map or path): restores only stories not found in DB, returns `%{stories, chapters, sentences, tokens, skipped, existing}` (`skipped`/`existing` aliases). For an existing story it still calls `restore_word_audio_for_existing!/2` (updates dictionary `audio_url` from manifest `word_audio`) and leaves chapters/sentences/tokens untouched. Used by `LanguageApp.Release.sync/0` / production boot.
- `restore_story/2`: wraps transaction, upserts story + **deletes all chapters (`Repo.delete_all`) then recreates chapters/sentences/tokens**. Story row id stays stable; chapter/sentence/token DB ids change on re-restore. Missing dictionary pair on a token with non-nil fields calls `Repo.rollback` and raises loudly.
- Story matching `find_existing_story/1`: `Repo.get_by(Story, source: "seed", cover_image_url: cover)`, fallback `Repo.get_by(Story, source: "seed", hsk_level: hsk_level, title_zh: title_zh)`. Imports `story_attrs/1` explicitly force `source: "seed"`, default status `"published"`, verification_status `"passed"`, parse `published_at`/`verified_at` ISO8601 to UTC datetime, store `cast` map (including `genders` if present).
- `dictionary_entry_map/0` → `%{{simplified, pinyin} => db_dictionary_id}` from DB; used to link tokens and restore `word_audio` by `(simplified, pinyin)`.
- Word audio linking during seeding also done by `WordAudio.link_seed_audio!/1` (checks clip exists under seed root, updates only entries with nil/blank `audio_url`).

## 2. Schemas / DB columns

Migrations: `priv/repo/migrations/20261216233234_create_vocabulary_tables.exs`, `20261216233235_create_library_tables.exs`, `20261217101004_add_story_cast_and_sentence_speaker.exs`, `20261217204259_add_custom_stories.exs`, `20261218204530_add_english_audio_url_to_sentences.exs`, `20261223100517_add_hsk_level_to_sentences.exs`.

### `LanguageApp.Library.Story` (`lib/language_app/library/story.ex`, table `stories`)
- Fields: `belongs_to :author, User` (`author_id`, nullable, FK), `title_zh :string` (non-null), `title_en :string`, `description :text`, `hsk_level :integer` (non-null, 1..9), `cover_image_url :string` (**storage key, e.g. `seed/covers/<slug>.svg`**), `status :string` default `"draft"` (non-null), `source :string` default `"seed"` (non-null), `verification_status :string` default `"pending"` (non-null), `verification_notes :text`, `verified_at :utc_datetime`, `published_at :utc_datetime`, `cast :map` (migration added `add :cast, :map`), `has_many :chapters, Chapter`, timestamps `:utc_datetime`.
- Module constants: `statuses/0` → `~w(draft published)`; `sources/0` → `~w(seed generated custom)`; `verification_statuses/0` → `~w(pending passed failed)`.
- Changesets: `changeset/2` casts only content fields (`title_zh,title_en,description,hsk_level,cover_image_url`); `system_changeset/2` casts privileged fields too (author/status/source/verification/published_at/cast); `publish_changeset/2` casts `status,published_at`; `verification_changeset/2` casts verification fields. `validate_cast` accepts map with `characters` list + `voices` map (extra keys like `genders` retained).
- No `slug` column. No unique index on cover key/title. Indexes on `hsk_level`, `status`, `(hsk_level,status)`.

### `LanguageApp.Library.Chapter` (`lib/language_app/library/chapter.ex`, table `chapters`)
- `belongs_to :story` (on_delete delete_all), `position :integer` (non-null), `title_zh :string`, `title_en :string`, `audio_url :string` (storage key), `audio_duration_ms :integer`, `has_many :sentences`, timestamps. Unique index `(story_id, position)`. No ordering default in schema; queries must `order_by: position`.

### `LanguageApp.Library.Sentence` (`lib/language_app/library/sentence.ex`, table `sentences`)
- `belongs_to :chapter` (on_delete delete_all), `position :integer` (non-null), `hsk_level :integer` (nullable 1..9), `zh_text :text`, `pinyin :text`, `en_text :text`, `speaker :string` default `"narrator"` (non-null), `audio_url :string`, `english_audio_url :string`, `audio_start_ms :integer`, `audio_end_ms :integer`, `has_many :tokens`, timestamps. Unique index `(chapter_id, position)`.

### `LanguageApp.Library.Token` (`lib/language_app/library/token.ex`, table `tokens`)
- `belongs_to :sentence` (on_delete delete_all), `belongs_to :dictionary_entry` (`dictionary_entry_id`, FK `on_delete: :nilify_all`), `position :integer` (non-null), `surface :string` (non-null), `pinyin :string`, `hsk_level :integer`, `char_start :integer`, `char_end :integer`, `start_ms :integer`, `end_ms :integer`. **No timestamps.** Unique index `(sentence_id, position)`.
- Note: `char_start`/`char_end` and `start_ms`/`end_ms` validation in changeset only allows non-negative when present; timings are relative to sentence clip.

### `LanguageApp.Vocabulary.DictionaryEntry` (`lib/language_app/vocabulary/dictionary_entry.ex`, table `dictionary_entries`)
- Fields: `simplified :string` (non-null), `traditional :string`, `pinyin :string` default `""` (non-null), `definitions` custom `LanguageApp.Ecto.JSON` stored as **text JSON** default `"[]"` (schema default `[]`; exposes Elixir list/map), `hsk_level :integer`, `pos :string`, `frequency_rank :integer`, `audio_url :string` (storage key), timestamps. Unique index `(simplified, pinyin)`, indexes on simplified/hsk_level/frequency_rank.
- `LanguageApp.Ecto.JSON` (`lib/language_app/ecto/json.ex`): Ecto type storing arbitrary JSON in text column (`type :string`, Jason encode/decode).
- `Vocabulary.get_dictionary_entry_by_simplified/2` (`lib/language_app/vocabulary.ex`): with nil pinyin returns first row ordered by `d.id`; with pinyin uses `Repo.get_by(simplified: ..., pinyin: ...)`. For duplicate simplified forms prefer pinyin disambiguation, fallback lowest DB id (matching §4.2).
- `audio_url` may be nil in a fresh DB until `WordAudio.link_seed_audio!` / restore; API `audioKey` should use deterministic `WordAudio.key(simplified, pinyin, "seed")` so it always matches the committed clip.

### Mobile IDs vs DB IDs
- Mobile IDs are defined solely by manifest/dataset order (§4.1), not DB ids:
  - dict: 1-based index of first `(simplified, pinyin || "")` in `hsk_words.json` file order (11,008).
  - story: 1-based index in `stories.json` `stories` array (1..123; story 1 = `authored-hsk1-01`).
  - chapter: `story_mobile_id * 100 + chapter_array_index + 1`.
  - sentence: `chapter_mobile_id * 1000 + sentence_array_index + 1`.
  - token `dictionaryEntryId`: `(dictionary_simplified, dictionary_pinyin)` → mobile dict ID, null if absent/null.
- Match manifest → DB: story by `source: "seed"` + `cover_image_url` (fallback `(title_zh,hsk_level,source:"seed")`, ambiguous for 3 stories); chapters by `position` (manifest array index, values are 0-based); sentences by `position`; tokens by `position`; dictionary by `(simplified,pinyin)`. Cache reverse maps DB ↔ mobile in ETS/`:persistent_term`; note chapter/sentence DB ids can change after restore even while story id stays stable, so do not assume DB id stability.
- Built-in collision concern: `Library.list_published_stories/1` returns `source != "custom"` (so `generated` published stories would appear) but mobile story IDs only cover the 123 seed manifest entries. Decide whether catalog is seed-only or assign offset IDs to non-manifest stories; do not expose DB ids for seed content.

## 3. Word audio keys and local seed assets

### `LanguageApp.Content.WordAudio` (`lib/language_app/content/word_audio.ex`)
- `key(simplified, pinyin, prefix \\ nil)`:
```elixir
digest =
  :crypto.hash(:sha256, simplified <> <<0>> <> to_string(pinyin || ""))
  |> Base.encode16(case: :lower)
  |> binary_part(0, 24)

case normalize_prefix(prefix) do
  nil -> "audio/words/#{digest}.mp3"
  prefix -> "#{prefix}/audio/words/#{digest}.mp3"
end
```
- Example for `你 / nǐ`, prefix `"seed"` → `seed/audio/words/f3210ff9d7741c43e85747bd.mp3` (matches bundled dictionary and existing file).
- Seed prefix constant `@seed_prefix "seed"`. `synthesize_word/3` always uses default female voice (`Speech.default_voice/0`) and `Storage.put(key, audio, "audio/mpeg")`. `ensure_entries_for_record/2`, `ensure_entry_audio/2`, `put_audio_url/3`, `link_seed_audio!/1`, `find_entry/2`.
- `link_seed_audio!` scans entries with nil/blank `audio_url`, builds key, checks `seed_clip_exists?/3` under `SeedAssets.default_root()` (`<priv>/static/uploads/seed`), updates only blank rows.
- `Library.get_word_audio/1` prefers `dictionary_entries.audio_url` (returns `%{audio_key, start_ms: 0, end_ms: 0}`) and checks `Storage.exists?/1`; for Local adapter `Storage.exists?/1` returns `true` unconditionally because `Storage.Local` defines only `file_exists?/1`, not `exists?/2` (gotcha). Falls back to token sentence slice.

### Seed files on disk
- Root: `priv/static/uploads/seed/` (tracked in git via `.gitignore` exceptions).
- Total files under `seed`: **14,945** (`14,822` `.mp3` + `123` `.svg`), total size **226,284,397 bytes** (~226 MB; `du -sh` 234M).
  - `seed/audio/words/` has **11,008** mp3 files.
  - `seed/covers/` has **123** svg files.
  - Remaining mp3s: story chapter/sentence/en clips + `seed/audio/numbers/`.
- `priv/static/uploads` also contains untracked local files (`audio/words/*.mp3`, `practice/words/*.mp3`) not in seed; total non-seed files 3. `SeedAssets` only scans `seed/`.
- Cover files location: `priv/static/uploads/seed/covers/<slug>.svg` (key `seed/covers/<slug>.svg`), generated by `LanguageApp.Content.Cover.put/2` (`lib/language_app/content/cover.ex`, `cover_key/2`).
- Custom/generated stories use other key prefixes when generated: `Pipeline` default `@default_key_prefix "seed"`, custom worker defaults `key_prefix: "custom"`; `Cover.cover_key(slug, prefix)` → `"#{prefix}/covers/#{slug}.svg"`; audio keys via `Pipeline.chapter_audio_key/…`, `sentence_audio_key/…` (`<prefix>/audio/<slug>/...`). If media route only allows `seed/`, published custom story media will 404.

### Media manifest scan cost
- `LanguageApp.Content.SeedAssets.files/1` (`lib/language_app/content/seed_assets.ex`) recursively walks root with `File.ls/1`/`File.stat!`, returns sorted entries `%{key: "seed/<rel>", path, content_type, size}`. Content types map: `.svg => image/svg+xml`, `.mp3 => audio/mpeg`, `.png`, `.jpg/.jpeg`, `.webp`, `.gif`, `.wav`, `.m4a`, `.json`, `.txt`.
- Computing `{key, bytes, sha256}` for all 14,945 files requires reading ~226 MB → must be cached (`:persistent_term`/ETS), computed lazily/background once. No existing cache for this.
- Reference mock computes manifest lazily in process memory (`manifestCache`), sorted by key, sha256 full hex per file, version = first 16 hex of sha256 of `key:bytes:sha256\n...` lines (see §7).

## 4. Storage, upload controller, static serving

### `LanguageApp.Storage` (`lib/language_app/storage.ex`)
- Adapter selected by `config :language_app, LanguageApp.Storage, adapter: Module` (`adapter/0`, `config/0`); default `LanguageApp.Storage.Local`.
- API: `signed_get_url(key, opts)`, `signed_put_url(key, opts)`, `put(key, binary, content_type)`, `delete(key)`, `exists?(key, opts)`. All validate key via `validate_key!/1`.
- `validate_key!/1`: trims leading `/`, rejects empty, >1024 bytes, backslash, NUL/control chars, and any segment in `["", ".", ".."]`. **Gotcha: it strips leading slashes rather than rejecting them**; spec says media should reject leading `/`, so validate raw route key before calling.
- `signed_get_url` is for private browser URLs, **not** what mobile calls (`/api/v1/media/<raw key>` unauthenticated). No direct streaming/read callback in behaviour; media controller will need adapter-specific handling.

### `LanguageApp.Storage.Local` (`lib/language_app/storage/local.ex`)
- Config: `config :language_app, LanguageApp.Storage, local: [root: ..., url_prefix: "/uploads"]`; `config/config.exs` sets `root: Path.expand("../priv/static/uploads", __DIR__)`, `url_prefix: "/uploads"`.
- `root/0` defaults `Application.app_dir(:language_app, "priv/static/uploads")`; `path_for(key)` = `Path.join(root(), validate_key!(key))`; `url_prefix/0`; `ensure_root!/0` called on app start when adapter Local.
- `file_exists?/1` exists; no `exists?/2` (so `Storage.exists?/1` always true locally).
- Signed URLs: `/uploads/<uri-encoded key>?expires=<unix>&signature=<hmac>`; HMAC-SHA256 secret = local config `:secret` or endpoint `secret_key_base`; GET expiry quantized to next UTC day + `expires_in` (default 3600). `verify/4` checks signature/expiry/content_type.
- `put/3`: writes temp file then `File.rename`; `delete/1` idempotent.

### `LanguageApp.Storage.R2` (`lib/language_app/storage/r2.ex`)
- Config `config :language_app, LanguageApp.Storage, r2: [account_id, bucket, access_key_id, secret_access_key]` (from `R2_*` env in `config/runtime.exs`).
- `signed_get_url/2` returns SigV4 presigned GET URL (`https://<account>.r2.cloudflarestorage.com/<bucket>/<key>?...`) with signing time quantized to cache window (default 86400s). `signed_put_url/2`, `put/3` + `put/4` (uses Req; default cache-control `public, max-age=0, must-revalidate`, override `cache_control:`), `delete/1`.
- Also has `head/2` → `{:ok, %{etag, content_length}} | :missing | {:error, _}`; `exists?/2`; `get/2` → `{:ok, binary} | :missing | {:error, _}` (full body, not streaming/Range); `object_url/2`. **No Range/stream API in R2 module** — production media proxy would need to add Range or redirect to presigned URL (verify players follow redirects with Range).
- `Storage.R2` private bucket model differs from public media route.

### `LanguageAppWeb.UploadController` (`lib/language_app_web/controllers/upload_controller.ex`)
- Mounted in `lib/language_app_web/router.ex` outside browser pipeline:
```elixir
scope "/", LanguageAppWeb do
  get "/uploads/*path", UploadController, :show
  put "/uploads/*path", UploadController, :put
end
```
- `show/2`: only if `Storage.adapter() == Local`; joins `segments` with `/`; `Local.verify("GET", key, query_params, content_type: ...)` → `serve_local/2`; else 403; rescue `ArgumentError` → 400. Non-local adapter → 404.
- `serve_local/2`: `File.stat(path)` regular file; sets headers:
  - `accept-ranges: bytes`
  - `content-type: MIME.from_path(path)` (Mime dep has `.mp3 → audio/mpeg`, `.svg → image/svg+xml`, `.png`, etc.)
  - `cache-control: public, max-age=0, must-revalidate` (**not** `immutable`; new media route needs `public, max-age=31536000, immutable` for seed)
- `serve_file/3`: no `Range` → `send_file(200, path, 0, size)`. With one `range` header:
  - `parse_range("bytes=" <> spec, size)` supports `bytes=start-end`, `bytes=start-`, `bytes=-suffix`; clamps end to `size-1`; rejects `first >= size`, `last < first`, multiple ranges/malformed → `:error`.
  - valid: `put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")` then `send_file(206, path, first, length)`.
  - invalid: `put_resp_header("content-range", "bytes */#{size}")` then `send_resp(416, "")`.
  - `size == 0` always falls to `:error` → 416.
  - No `Content-Length` header explicitly (Plug `send_file` sets it); no explicit `HEAD` clause (only `get` route; new route must support HEAD per contract/spec).
- Traversal: invalid keys raise `ArgumentError` in `Storage.validate_key!` → 400. No `realpath`/symlink check (unlike reference mock). Encoded slashes: `*path` segments are decoded/joined; `..%2F..%2F...` produces invalid segments → 400.
- MIME `MIME.from_path/1` available via dependency `mime`; fallback for unknown ext may be `application/octet-stream`.

### Static serving config
- `lib/language_app_web/endpoint.ex` uses custom `LanguageAppWeb.Static` (`lib/language_app_web/plugs/static.ex`), which wraps `Plug.Static` and **skips any `request_path` equal to `/uploads` or starting with `/uploads/`** so uploads are never served as unauthenticated static files.
- `LanguageAppWeb.static_paths/0` (`lib/language_app_web.ex`) only includes `assets fonts images favicon...`, not `uploads`.
- `config/runtime.exs` live_reload pattern also excludes `priv/static/uploads/`.
- `Application.start/2` (`lib/language_app/application.ex`) ensures Local root exists; children include `Repo`, `PubSub`, `RateLimiter`, `Practice.Concurrency`, `Oban`, `Task.Supervisor` (`LanguageApp.TaskSupervisor`), `Endpoint`. No media manifest cache process. Boot can start `Release.sync_seed_assets_safely/0` in background if `:sync_seed_assets_on_boot` config is true.

## 5. Existing story tree queries and custom/community statuses

### `LanguageApp.Library` (`lib/language_app/library.ex`)
- `get_story_with_content/1` (id integer): nested ordered preloads:
```elixir
tokens_query = from t in Token, order_by: t.position, preload: [:dictionary_entry]
sentences_query = from s in Sentence, order_by: s.position, preload: [tokens: ^tokens_query]
chapters_query = from c in Chapter, order_by: c.position, preload: [sentences: ^sentences_query]
Story |> where([s], s.id == ^id) |> preload(chapters: ^chapters_query) |> Repo.one()
```
  - Returns drafts too; `get_published_story_with_content/1` filters `%Story{status: "published"}` only (does not exclude `source: "custom"`).
  - No N+1 within one story (Ecto preloads per level); but calling per story in a 123-story catalog loop = 5 queries/story (~615) → cache or batch/preload.
- `list_published_stories/1`: `where status == "published" and source != "custom"`, optional hsk filter, `order_by [asc: hsk_level, desc_nulls_last: published_at, desc: id]`, `preload(chapters: ^chapters_query)` (chapters ordered, **no sentences/tokens**). Order is NOT manifest/mobile-ID order; catalog must iterate manifest order/mapped mobile IDs.
- `list_hsk_levels/0`: distinct published non-custom hsk levels.
- `list_published_stories_for_sitemap/0`: selects id/updated_at/published_at where published (does not exclude custom).
- `search_story_matches/2`, `search dictionary` helpers not relevant to payload.
- `get_word_audio/1`, `get_sentence_audio/1` documented above.
- Story/chapter/sentence/token CRUD (`system_create_story`, `system_update_story`, `create_chapter`, `create_sentence`, `create_token`, etc.) used by restore/pipeline.
- Custom story statuses/source values: `Story.source` allowed `seed | generated | custom`; `Story.status` allowed `draft | published`. `CustomStories.list_community_stories/2` (`lib/language_app/custom_stories.ex`) filters `s.status == "published" and s.source == "custom"`, preloads `[:author, chapters: ^chapters_query]` (chapters only), then `decorate_community_stories/2` adds `word_list`, `upvotes_count`, `upvoted?` via aggregate queries for the batch. **Sentences/tokens are not preloaded** there → mobile serializer must fetch/join full tree; per-story `get_story_with_content` would N+1. Custom `Request` has statuses including `"queued"|"processing"|"published"|"failed"` (request status, distinct from story status); draft/failed custom story media must not be exposed.

## 6. Existing cache patterns and Endpoint URL config

- `:persistent_term`:
  - `LanguageApp.Content.ListeningGrader` (`lib/language_app/content/listening_grader.ex`): `@pinyin_index_key {__MODULE__, :pinyin_index}`; `pinyin_index/0` lazy `:persistent_term.get(@pinyin_index_key, nil)`, loads `priv/data/hsk_pinyin_index.etf` (fallback `hsk_words.json`), then `:persistent_term.put/2`. Good pattern for lazy static content maps/manifest caches.
- ETS:
  - `LanguageApp.RateLimiter` (`lib/language_app/rate_limiter.ex`) GenServer-owned named `:private` ETS table, cleanup timer; not a general cache.
- No ETS/`:persistent_term` currently used for stories/dictionary/media manifest. `Application` has no cache GenServer; add lazy cache (with `Task.Supervisor` for background warm if desired) for mobile ID maps, catalog/dictionary payload/version/ETag, media manifest.
- Endpoint URL config:
  - `config/config.exs`: `config :language_app, LanguageAppWeb.Endpoint, url: [host: "localhost"], ...`.
  - `config/dev.exs`: overrides `http: [ip: {127,0,0,1}]`, secret, watchers (no `url` change); dev port default 4000.
  - `config/test.exs`: `http: [ip: {127,0,0,1}, port: 4002], secret_key_base…, server: false` (no `url` override).
  - `config/runtime.exs` prod: `host = System.get_env("PHX_HOST") || "example.com"`; `config :language_app, LanguageAppWeb.Endpoint, url: [host: host, port: 443, scheme: "https"]`.
  - For absolute `coverUrl`, `Endpoint.url() <> "/api/v1/media/" <> cover_key`; verify port/host in dev/test because `url` config only sets host (no port/scheme for localhost) and `~p`/path helpers may escape `/` in storage keys. Spec recommends absolute URL for community/custom; catalog may also return absolute.

## 7. Reference mobile files expectations

### `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`
- Contract suite runs when `RUN_API_CONTRACT=1`, default base `http://127.0.0.1:8787`.
- Catalog + dictionary test:
```ts
const res = await fetch(apiUrl('/api/v1/catalog'));
expect(res.ok).toBe(true);
const etag = res.headers.get('etag');
const body = await res.json();
expect(body.stories.length).toBeGreaterThan(0);
expect(body.stories[0].chapters).toBeTruthy();
expect(body.version).toBeTruthy();
if (etag) {
  const notModified = await fetch(apiUrl('/api/v1/catalog'), { headers: { 'If-None-Match': etag } });
  expect(notModified.status).toBe(304);
}
const dict = await (await fetch(apiUrl('/api/v1/dictionary'))).json();
expect(dict.entries.length).toBeGreaterThan(1000);
expect(dict.entries[0].audioKey).toMatch(/^seed\/audio\/words\//);
```
- Media test:
```ts
const manifest = await (await fetch(apiUrl('/api/v1/media-manifest'))).json();
expect(manifest.keys.length).toBeGreaterThan(0);
const realKey = manifest.keys.find((k: any) => k.key.endsWith('.mp3'))?.key || key;
const full = await fetch(mediaUrl(realKey));
expect(full.ok).toBe(true);
expect(full.headers.get('accept-ranges')).toBe('bytes');
const total = Number(full.headers.get('content-length'));
expect(total).toBeGreaterThan(0);

const range = await fetch(mediaUrl(realKey), { headers: { Range: 'bytes=0-99' } });
expect(range.status).toBe(206);
expect(range.headers.get('content-range')).toMatch(/^bytes 0-99\//);
expect((await range.arrayBuffer()).byteLength).toBe(100);

const badRange = await fetch(mediaUrl(realKey), { headers: { Range: `bytes=${total + 10}-` } });
expect(badRange.status).toBe(416);

const traversal = await fetch(apiUrl('/api/v1/media/..%2F..%2Fpackage.json'));
expect([400, 403, 404]).toContain(traversal.status);
```
- Other contract tests consume catalog IDs: listening sends `catalog.stories[0].chapters[0].sentences[0].id` to `/listening/grade` and expects score/pass from `sentence.zhText`; practice picks first token with `dictionaryEntryId` from catalog and sends `target_id` (mobile dictionary ID) to `/practice/assess`; sync storyProgress must contain `storyId` 1 and wordProgress non-empty; community expects `story.story.id`, `author_username`, `word_list`; tests unauthenticated `/sync`/`/me` 401.
- `mediaUrl` in `/Users/nathan/coding/language_device/app/src/lib/api.ts`: `return \`${base}/api/v1/media/${key}\`;` (raw key appended, no auth header). No URL encoding added by client.

### `/Users/nathan/coding/language_device/api-mock/src/app.mjs`
- CORS: `Access-Control-Expose-Headers: Content-Range, ETag`; allows origins `capacitor://localhost`, localhost/127.0.0.1; methods GET/POST/PUT/DELETE/OPTIONS.
- `handleMedia(req,res,rawPath)`:
  - `decodeURIComponent(rawPath.slice('/api/v1/media/'.length))`; try/catch → 404 `media_not_found`.
  - Rejects empty, NUL, backslash; **only allows keys starting with `seed/`** (mock limitation); splits `/`, rejects `""`, `"."`, `".."`; resolves under `content/seed` and checks realpath prefix; stat must be regular file.
  - Range parsing via `parseRangeHeader(header,size)`: no header → null; must start `bytes=`; comma/malformed → invalid → 416 with `Content-Range: bytes */${size}`, `Accept-Ranges: bytes`; supports suffix `-n`, open `start-`, clamp end; start >= size invalid.
  - Base headers: `Content-Type: contentTypeFor(realPath)` (`CONTENT_TYPES` map `.mp3 audio/mpeg`, `.svg image/svg+xml`, `.png image/png`, `.jpg image/jpeg`, `.webp`, `.json application/json; charset=utf-8`, `.wav`, `.m4a`, `.ogg`, `.webm`), `Accept-Ranges: bytes`, `Cache-Control: public, max-age=31536000, immutable`.
  - 206: `Content-Range: bytes start-end/size`, `Content-Length` length; HEAD ends without body; 200: Content-Length size; streams file.
- `getManifest()`:
  - recursively walks `content.seed` (`/Users/nathan/coding/language_device/content/seed`), sorts relative paths; for each regular file reads buffer, computes sha256; pushes `{key: \`seed/${rel with forward slashes}\`, bytes: stat.size, sha256: sha256Hex(buffer)}`; keys sorted by key; `version = sha256Hex(keys.map(k => `${k.key}:${k.bytes}:${k.sha256}`).join('\n')).slice(0,16)`; caches in `manifestCache`.
  - `GET/HEAD /api/v1/media-manifest` returns JSON `{version, keys}` with 200; HEAD sets content-type/content-length and no body.
- `handleCatalog`:
  - If `If-None-Match` matches etag (`W/` stripped, supports comma list, `*`), returns 304 with `ETag` and `Cache-Control: public, max-age=300`, no body.
  - 200 sets `Content-Type: application/json; charset=utf-8`, `Content-Length`, `ETag`, `Cache-Control: public, max-age=300`; HEAD no body.
- Mock content files loaded from `/Users/nathan/coding/language_device/app/public/content/catalog.json` and `dictionary.json` (not Phoenix):
  - `dictionary.json` has `{schemaVersion, entries}` (no top-level version in file; mock adds version/etag). 11,008 entries; entries have `id, simplified, traditional, pinyin, definitions, hskLevel, pos, frequencyRank, audioKey`. Example `id 271 你` definitions `["you (informal, as opposed to courteous 您[nin2])"]`, `audioKey seed/audio/words/f3210ff9...`; `id 410 谢谢`.
  - `catalog.json` has `{schemaVersion, generatedAt, stories}`; 123 stories; story keys `id, slug, titleZh, titleEn, description, hskLevel, source, status, publishedAt, cast, coverKey, coverUrl, chapters`; chapter keys `id, position, titleZh, titleEn, audioKey, audioDurationMs, sentences`; sentence keys `id, position, zhText, pinyin, enText, speaker, audioKey, englishAudioKey, audioStartMs, audioEndMs, tokens`; token keys `position, surface, pinyin, hskLevel, charStart, charEnd, startMs, endMs, dictionaryEntryId`. Bundled `coverUrl` for catalog is relative `/covers/<slug>.svg`; Phoenix spec/Gotcha says API should return absolute media URL for community/custom (and may absolute for catalog).
- Mock only supports `seed/` media; real Phoenix spec explicitly requires public media for published custom stories too (keys generated under `custom/` by `GenerateStoryWorker`/`Pipeline`), so consider allowing safe keys beyond `seed/` when they are referenced by published content.

## Key risks / gotchas checklist

1. **Do not expose DB IDs** for seed content. Build `hsk_words.json` file-order mobile dict map (first occurrence, 11,008) and manifest-order mobile story/chapter/sentence maps; DB IDs differ unpredictably due import sort/upsert and generated/custom inserts.
2. **Manifest order ≠ DB query order.** `Library.list_published_stories/1` sorts hsk_level/published_at/desc id; catalog must output manifest order (or sorted by mapped mobile story ID) so IDs remain stable and contract expects story 1 = `authored-hsk1-01`.
3. **No `slug` DB column.** Derive API `slug` from manifest map (or cover key); do not expect `story.slug`.
4. **Story match ambiguity fallback**: cover key is reliable; `(hsk_level,title_zh)` has 3 collisions in the 123 stories. Match by `source:"seed"` + `cover_image_url` first.
5. **Restore wipes/rebuilds children**: chapter/sentence/token DB IDs change when `restore_story` runs; only story id stable. Cache reverse maps refreshed after restore (or map via manifest on request/mtime/version).
6. **Catalog/community query efficiency**: `get_story_with_content` per story = ~5 queries; 123 stories per catalog request too slow. Use nested preload/batched query or precomputed cached payload; custom community listing preloads only chapters and lacks sentences/tokens.
7. **Media manifest cost**: 14,945 files / 226 MB; computing sha256 per request unacceptable. Lazy cache in `:persistent_term`/ETS (background warm optional), stable version; don't scan non-seed local uploads. Manifest must include sorted keys with relative `seed/...` forward-slash keys, `bytes`, `sha256`.
8. **Public media route is unauthenticated**: serve `GET/HEAD /api/v1/media/*key` without auth (players can't send Bearer). Validate raw key strictly: reject `..`, leading `/` (note `Storage.validate_key!` strips leading slash), NUL, backslash, empty/`.` segments; encoded traversal must return 400/403/404. Current `UploadController` validates via `Local.verify` (requires signature) and sets `cache-control: max-age=0`; new MediaController must not reuse signed `/uploads` auth and must set immutable cache/`HEAD`/Range correctly.
9. **Content-Type / Range**: contract checks `Accept-Ranges: bytes`, `Content-Length`, `Range: bytes=0-99` → 206, `Content-Range` `^bytes 0-99/`, body 100 bytes, bad start > size → 416 with `Content-Range: bytes */size`. Existing `UploadController` parser is a good reference; add explicit HEAD and immutability. MIME.from_path handles `.mp3`/`.svg`.
10. **R2 production**: adapter only has `get/2` full-body and `head/2`; no streaming Range method. Need proxy Range (extend R2 request headers) or redirect to presigned GET URL and verify AVPlayer/ExoPlayer Range behavior. Local dev/test uses `priv/static/uploads`.
11. **Absolute `coverUrl`**: build from configured `Endpoint.url()`; in dev/test url config has host `localhost` only and no explicit port/scheme, so verify output/port for contract base `http://localhost:4010`; ensure storage key slashes are not escaped by verified routes (spec warning).
12. **Word audio key**: use `WordAudio.key(simplified, pinyin, "seed")` exactly (24 lowercase hex of sha256 of `simplified <> <<0>> <> pinyin`); all 11,008 files exist. Do not rely on DB `audio_url` being populated before `link_seed_audio!`/restore.
13. **Definitions shape**: `DictionaryEntry.definitions` is a JSON text column (Ecto custom JSON) exposed as list/map; `HskImport` merges duplicate-key definitions unions (may differ from first-occurrence file row). Ensure API `definitions` always array of strings (normalize map if any).
14. **Published story filter**: catalog spec published official = `status == "published"` and `source != "custom"`; beware published `source: "generated"` stories have no mobile manifest ID. Decide/filter or offset them; don't leak drafts/failed custom content or media.
15. **Media visibility**: published custom story media lives under `custom/...` (worker `key_prefix: "custom"`), not `seed/`; mock only serves `seed/`. If route restricts to `seed/` + manifest keys, custom audio/cover URLs will fail for the app; validate existence and optionally allow published-content-referenced keys while rejecting drafts/failed.
