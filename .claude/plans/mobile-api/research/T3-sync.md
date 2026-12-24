# T3 — Sync persistence: settings, word progress/categories, story progress, listening misses

Read-only evidence for `GET/POST /api/v1/sync` and the mobile settings/user serializer per
`docs/MOBILE_API.md` §2.3, §3.8, §5, §6.8, Appendices B/C.
No project code was changed (only this evidence file).

---

## 1. Settings (`Settings` / `UserSettings`)

### Paths
- `lib/language_app/settings.ex` — `LanguageApp.Settings`
- `lib/language_app/settings/user_settings.ex` — `LanguageApp.Settings.UserSettings`
- `test/language_app/settings_test.exs`

### Schema / fields / defaults (`user_settings`)

`UserSettings` schema (`lib/language_app/settings/user_settings.ex`):

```elixir
schema "user_settings" do
  belongs_to :user, LanguageApp.Accounts.User
  field :pinyin_mode, :string, default: "smart"
  field :show_english, :boolean, default: false
  field :tone_colors, :boolean, default: true
  field :theme, :string, default: "dark"
  field :font_size, :string, default: "medium"
  field :playback_speed, :float, default: 1.0
  field :auto_scroll, :boolean, default: true
  field :continuous_reading, :boolean, default: true
  field :flashcard_mode, :string, default: "read"
  field :shadow_reading, :boolean, default: false
  field :shadow_pause_seconds, :float, default: 3.0
  field :repeat_sentence, :boolean, default: false
  field :repeat_pause_seconds, :float, default: 3.0
  timestamps(type: :utc_datetime)
end
```

Allowed values / ranges (module attrs and validations):

- `@pinyin_modes ~w(off smart full)`
- `@themes ~w(dark light warm)`
- `@font_sizes ~w(small medium large xlarge)`
- `@flashcard_modes ~w(read listen both)`
- `playback_speed`: float, `greater_than: 0.25`, `less_than_or_equal_to: 3.0`
- `shadow_pause_seconds`: `greater_than_or_equal_to: 1.0`, `less_than_or_equal_to: 30.0`
- `repeat_pause_seconds`: `greater_than_or_equal_to: 1.0`, `less_than_or_equal_to: 30.0`
- `@defaults` map exactly matches the schema defaults above.
- `defaults/0`, `pinyin_modes/0`, `themes/0`, `font_sizes/0`, `flashcard_modes/0`,
  `default_for/1` (`%__MODULE__{user_id: user_id}`, unsaved, defaults populated).

`UserSettings.changeset/2`:

```elixir
settings
|> cast(attrs, [
  :pinyin_mode, :show_english, :tone_colors, :theme, :font_size, :playback_speed,
  :auto_scroll, :continuous_reading, :flashcard_mode, :shadow_reading,
  :shadow_pause_seconds, :repeat_sentence, :repeat_pause_seconds
])
|> validate_required([ ...all 13 fields... ])
|> validate_inclusion(:pinyin_mode, @pinyin_modes)
|> validate_inclusion(:theme, @themes)
|> validate_inclusion(:font_size, @font_sizes)
|> validate_inclusion(:flashcard_mode, @flashcard_modes)
|> validate_number(:playback_speed, greater_than: 0.25, less_than_or_equal_to: 3.0)
|> validate_number(:shadow_pause_seconds, greater_than_or_equal_to: 1.0, less_than_or_equal_to: 30.0)
|> validate_number(:repeat_pause_seconds, greater_than_or_equal_to: 1.0, less_than_or_equal_to: 30.0)
|> unique_constraint(:user_id)
```

Important cast behavior:
- `user_id` is **not castable**; set on struct/context.
- Unknown keys are ignored by Ecto `cast/3` (including camelCase keys — must map
  camelCase → snake_case before calling).
- Invalid enum/number value makes the whole changeset invalid; values are **not**
  dropped/clamped. `update_user_settings/2` returns `{:error, changeset}` and writes
  nothing. Sync must pre-filter/normalize invalid fields per spec §3.8/§6.8 if it
  wants "ignore invalid fields or clamp rather than failing the whole sync."
- `cast/3` accepts string or atom keys for allowed fields, and casts JSON integers
  to floats (`Ecto.Type.cast(:float, 1) == {:ok, 1.0}`), `"true"` to boolean true.
- `timestamps(type: :utc_datetime)`; `updated_at`/`inserted_at` not castable.

### Context functions (`lib/language_app/settings.ex`)

```elixir
def defaults/0
def get_user_settings(user_id) when is_integer(user_id)
  # Repo.get_by(UserSettings, user_id: user_id) || UserSettings.default_for(user_id)
  # NEVER writes. Returns unsaved struct (id nil) with defaults when no row.
def change_user_settings(settings_or_user_id, attrs \\ %{})   # /1 and /2
  # struct -> UserSettings.changeset(settings, attrs)
  # integer -> UserSettings.changeset(get_user_settings(id), attrs)
  # Does not persist.
def update_user_settings(user_id, attrs) when is_integer(user_id) and is_map(attrs)
  # Repo.get_by(...) || %UserSettings{user_id: user_id}
  # |> UserSettings.changeset(attrs)
  # |> ensure_user_exists(user_id)   # explicit check; adds "does not exist" error on :user_id
  # |> Repo.insert_or_update()
def ensure_user_settings(user_id) when is_integer(user_id)
  # existing -> {:ok, row}; missing -> insert defaults with ensure_user_exists
```

SQLite FKs are ON (`config/config.exs` `foreign_keys: :on`), and context functions
explicitly check the user because SQLite does not report the violated FK name.

### Settings tests (`test/language_app/settings_test.exs`)

Covers:
- `defaults/0` exact 13-key map.
- `get_user_settings/1` returns defaults without writing (`Repo.aggregate(UserSettings, :count, :id) == 0`, `is_nil(settings.id)`).
- `update_user_settings/2` creates with overrides, updates without duplicating, keeps
  omitted values, validates enums (`theme`, `pinyin_mode`, `font_size`,
  `flashcard_mode`), bounds for `playback_speed` / `shadow_pause_seconds` /
  `repeat_pause_seconds`, unknown user error (`"does not exist"` on `:user_id`).
- `ensure_user_settings/1` inserts once; `change_user_settings/2` doesn't persist.
- Deleting user cascades settings (`on_delete: :delete_all`).
- Migration `20261220000410_default_continuous_reading_true.exs` test confirms
  persisted `continuous_reading: false` opt-out is preserved (migration is a no-op).

### Settings migration history / defaults caveat

- Base `priv/repo/migrations/20261216233236_create_user_progress_and_settings.exs`:
  `pinyin_mode "smart"`, `show_english false`, `tone_colors true`, `theme "dark"`,
  `font_size "medium"`, `playback_speed 1.0`; all `null: false`; unique index `[:user_id]`.
- `20261217095924_add_auto_scroll_to_user_settings.exs`: `auto_scroll` boolean not null default true.
- `20261217212552_add_shadow_reading_to_user_settings.exs`: `shadow_reading` false, `shadow_pause_seconds` 3.0.
- `20261217213305_add_flashcard_mode_to_user_settings.exs`: `flashcard_mode` "read".
- `20261217213349_add_continuous_reading_to_user_settings.exs`:
  **DB column default was false**. `20261220000410_default_continuous_reading_true.exs`
  is intentionally a no-op (`up/down` -> `:ok`); app schema/changeset defaults now use
  `true` for users without a row. Existing rows may have `false` (explicit opt-out).
- `20261222005547_add_repeat_sentence_to_user_settings.exs`: `repeat_sentence` false.
- `20261222012501_add_repeat_pause_seconds_to_user_settings.exs`: `repeat_pause_seconds` 3.0.

Spec mapping is Appendix B (13 camelCase keys ↔ 13 Ecto fields). Serializer must
emit all 13 keys with camelCase names, convert floats (`1.0` etc.), and null-safety
is not needed because DB columns are non-null with defaults; `get_user_settings/1`
returns defaults for no row.

---

## 2. Vocabulary (`Vocabulary` / `UserWordProgress` / `Category` / `DictionaryEntry`)

### Paths
- `lib/language_app/vocabulary.ex`
- `lib/language_app/vocabulary/user_word_progress.ex`
- `lib/language_app/vocabulary/category.ex`
- `lib/language_app/vocabulary/dictionary_entry.ex`
- `lib/language_app/vocabulary/srs.ex`
- `test/language_app/vocabulary_test.exs`

### Dictionary lookup

`dictionary_entries` schema fields (`DictionaryEntry`):
`simplified` (required string 1..16), `traditional` (max 16), `pinyin` (default `""`,
max 128), `definitions` (`LanguageApp.Ecto.JSON`, default `[]`), `hsk_level` (optional
1..9), `pos` (max 32), `frequency_rank` (optional >=1), `audio_url`, timestamps
`type: :utc_datetime`. Unique index `[:simplified, :pinyin]`.

Functions:

```elixir
def get_dictionary_entry(id) when is_integer(id)       # Repo.get(DictionaryEntry, id); non-int -> nil
def get_dictionary_entry!(id)                          # Repo.get!
def get_dictionary_entry_by_simplified(simplified, pinyin \\ nil)  # /1 and /2
  # pinyin nil: Repo.one where simplified == ^simplified, order_by id, limit 1
  # pinyin string: Repo.get_by(DictionaryEntry, simplified: simplified, pinyin: pinyin)
  #   (exact pinyin match; no trimming/normalization)
def search_dictionary_entries(query, opts \\ [])       # /1 and /2
  # LIKE %query% on simplified/traditional/pinyin/definitions; ESCAPE '\'
  # case-insensitive ASCII, diacritic-sensitive for pinyin; hsk_level filter;
  # order hsk_level nulls last, frequency_rank nulls last, id; limit/offset opts
def get_or_create_dictionary_entry(attrs)              # lookup by exact simplified+pinyin (pinyin default "")
```

There is **no pinyin-only lookup** helper. By-simplified returns first row by id when
pinyin omitted. For mobile sync, `dictionaryEntryId` is the mobile dictionary ID and
must be translated via `ContentIds.mobile_dict_to_db_entry/1` per spec §6.8 (no
`LanguageApp.Content.ContentIds` module exists in the repo yet — grep found none).

### `UserWordProgress` schema / columns

`lib/language_app/vocabulary/user_word_progress.ex`:

```elixir
@statuses ~w(new saved learning known needs_practice)

schema "user_word_progress" do
  belongs_to :user, LanguageApp.Accounts.User
  belongs_to :dictionary_entry, DictionaryEntry
  belongs_to :category, Category, foreign_key: :category_id
  belongs_to :reference_sentence, Sentence

  field :status, :string, default: "new"
  field :due_at, :utc_datetime
  field :interval_days, :float, default: 0.0
  field :ease_factor, :float, default: 2.5
  field :reps, :integer, default: 0
  field :lapses, :integer, default: 0
  field :known_streak, :integer, default: 0
  field :last_reviewed_at, :utc_datetime

  timestamps(type: :utc_datetime)
end

def statuses/0   # @statuses
```

DB columns from `priv/repo/migrations/20261216233236_create_user_progress_and_settings.exs`
plus later migrations:
- `user_id` references users `on_delete: :delete_all`, `null: false`
- `dictionary_entry_id` references dictionary_entries `on_delete: :delete_all`, `null: false`
- `status` string not null default `"new"`
- `due_at` utc_datetime nullable
- `interval_days` float not null default `0.0`
- `ease_factor` float not null default `2.5`
- `reps` integer not null default `0`
- `lapses` integer not null default `0`
- `last_reviewed_at` utc_datetime nullable
- `inserted_at`/`updated_at` utc_datetime
- `known_streak` added by `20261220121018_add_known_streak_to_user_word_progress.exs`:
  integer not null default `0`
- `category_id` added by `20261217223636_create_vocab_categories.exs`: references
  vocab_categories `on_delete: :nilify_all`, nullable, indexed
- `reference_sentence_id` added by `20261218210139_add_word_audio_and_reference_sentence.exs`:
  references sentences `on_delete: :nilify_all`, nullable, indexed
- Unique index `[:user_id, :dictionary_entry_id]`; indexes `[:user_id]`,
  `[:user_id, :due_at]`, `[:user_id, :status]`, `[:category_id]`,
  `[:reference_sentence_id]`.

`UserWordProgress.changeset/2` (exact cast list):

```elixir
def changeset(progress, attrs) do
  progress
  |> cast(attrs, [
    :status, :due_at, :interval_days, :ease_factor, :reps, :lapses,
    :known_streak, :last_reviewed_at, :reference_sentence_id
  ])
  |> validate_required([:status, :interval_days, :ease_factor, :reps, :lapses, :known_streak])
  |> validate_inclusion(:status, @statuses)
  |> validate_number(:interval_days, greater_than_or_equal_to: 0.0)
  |> validate_number(:ease_factor, greater_than_or_equal_to: 1.3, less_than_or_equal_to: 3.0)
  |> validate_number(:reps, greater_than_or_equal_to: 0)
  |> validate_number(:lapses, greater_than_or_equal_to: 0)
  |> validate_number(:known_streak, greater_than_or_equal_to: 0)
  |> unique_constraint(:dictionary_entry_id, name: :user_word_progress_user_id_dictionary_entry_id_index)
end
```

**Critical gaps for sync:**
- `user_id`, `dictionary_entry_id`, and **`category_id` are NOT castable** by the
  changeset. `reference_sentence_id` is castable.
- There is no changeset validation that `reference_sentence_id` exists; SQLite FK
  enforcement will raise on invalid FK. Existing `mark_word` checks it explicitly in
  `put_reference_sentence/2`.
- `category_id` is assigned elsewhere via
  `Ecto.Changeset.change(progress, category_id: category_id) |> Repo.update()`
  (`Vocabulary.set_progress_category/2` in `lib/language_app/vocabulary.ex`).
- Changesets do not cast `updated_at`/`inserted_at`; timestamps are autogenerated by
  Ecto writes. To persist client `updatedAt`, use an explicit change/direct update
  and verify timestamp handling (or accept server `updated_at`).

Context functions:

```elixir
def get_user_progress(user_id)       # all rows, order updated_at desc, id desc,
                                     # preload [:dictionary_entry, :category]
def get_user_progress(user_id, dictionary_entry_id)  # single row, preload
                                                     # [:dictionary_entry, :category, :reference_sentence]
def mark_word(user_id, dictionary_entry_id, status \\ "learning", opts \\ []) # /3 and /4
def review_word(user_id, dictionary_entry_id, rating, opts \\ [])             # /4 (and /3? actual default only opts)
def update_srs(progress, rating, opts \\ [])                                 # /2 and /3
def list_saved_words(user_id, opts \\ [])                                    # /1 and /2
def due_words(user_id, opts \\ []) / count_due_words(user_id, opts \\ [])
```

`mark_word/4` behavior (do not use for sync): sets `status` and resets
`known_streak: 0`; for `learning`/`needs_practice` sets `due_at` to now when nil or in
the future; for `new`/`saved` clears `due_at`; leaves other SRS fields untouched; does
not set category; validates reference sentence exists. `review_word/4`/`update_srs`
recompute SRS via `LanguageApp.Vocabulary.SRS.review/3`. Spec §6.8 explicitly says
write final SRS fields directly, not via `mark_word/review_word`.

Direct upsert feasibility: yes with `Repo.insert_or_update/1` on
`%UserWordProgress{user_id: user_id, dictionary_entry_id: db_id}` + changeset for
castable fields, plus `Ecto.Changeset.change(category_id: ...)` (or direct struct
assignment before insert), then explicit checks for user/dictionary entry/sentence.
Use `Repo.transaction/1`; unique constraint on `dictionary_entry_id` maps to the
unique index. A direct SQL `ON CONFLICT (user_id, dictionary_entry_id) DO UPDATE`
would also work but bypasses Ecto validations/timestamps unless built carefully.

### `VocabCategory` (`LanguageApp.Vocabulary.Category`)

`lib/language_app/vocabulary/category.ex`:

```elixir
schema "vocab_categories" do
  belongs_to :user, User
  has_many :word_progress, UserWordProgress, foreign_key: :category_id, on_delete: :nilify_all
  field :name, :string
  timestamps(type: :utc_datetime)
end

def changeset(category, attrs) do
  category
  |> cast(attrs, [:name])              # user_id NOT castable
  |> update_change(:name, &clean_name/1) # String.trim
  |> validate_required([:name])
  |> validate_length(:name, min: 1, max: 40)
  |> unique_constraint(:name, name: :vocab_categories_user_id_name_index)
end
```

Migration `20261217223636_create_vocab_categories.exs`:
- `user_id` references users `on_delete: :delete_all`, not null
- `name` string not null
- unique index `[:user_id, :name]`; index `[:user_id]`
- category ownership is per-user; names trimmed and unique per user

Context functions:

```elixir
def list_categories(user_id)          # order name asc, id asc
def get_category(user_id, category_id) # get_by id + user_id; non-int/non-owned -> nil
def create_category(user_id, name)    # {:ok, category} | {:error, changeset}
def get_or_create_category(user_id, name) # trim; get_by(user_id, name) or create with unique-race refetch
def change_category(category, attrs \\ %{})
```

Spec §6.8 recommends ownership-safe name-based mapping per user
(`(user_id, name)` find/create, maintain client-id → server-id map) rather than
reusing client IDs directly, because category PKs are global. `wordProgress.categoryId`
may reference a client category ID; resolve after upserting categories in same request,
unknown → `nil`. Note `get_or_create_category/2` trims and enforces 1..40 chars; invalid
names return changeset error and should be skipped/nulled.

### `DictionaryEntry.changeset/2` note

Exact cast list: `[:simplified, :traditional, :pinyin, :definitions, :hsk_level, :pos,
:frequency_rank, :audio_url]`; required `:simplified`; lengths; `hsk_level` 1..9 when
present; `frequency_rank >= 1`; unique index `[:simplified, :pinyin]`; `ensure_pinyin`
turns nil into `""`. Not directly used for sync except lookup/translation.

---

## 3. Library: story progress + listening misses

### Paths
- `lib/language_app/library.ex` — `LanguageApp.Library`
- `lib/language_app/library/user_story_progress.ex`
- `lib/language_app/library/user_listening_miss.ex`
- `lib/language_app/library/listening_misses.ex`
- `lib/language_app/library/{story,chapter,sentence,token,user_listening_history}.ex`
- `test/language_app/library_test.exs`
- `test/language_app/library/listening_misses_test.exs`

### Story/chapter/sentence lookup

```elixir
def get_story(id) when is_integer(id)   # Repo.get(Story, id); non-int -> nil
def get_story!(id)
def get_story_with_content(id)          # nil for non-int/missing; preloads chapters
                                        # ordered position, sentences, tokens, dictionary entries
def get_published_story_with_content(id)
def get_chapter(id) when is_integer(id) # Repo.get(Chapter, id)
def get_sentence(id) when is_integer(id)# Repo.get(Sentence, id)
```

Schema associations/fields relevant to validation:
- `Story`: `hsk_level` (1..9), `status` (`draft|published`), `source`
  (`seed|generated|custom`), `published_at`, `author_id`, `cast` map, timestamps.
- `Chapter`: `story_id` (FK required, `on_delete: :delete_all`), `position`,
  `title_zh`, `title_en`, `audio_url`, `audio_duration_ms`; unique `(story_id, position)`.
- `Sentence`: `chapter_id` (FK required, `on_delete: :delete_all`), `position`,
  `hsk_level` (optional 1..9), `zh_text`, `pinyin`, `en_text`, `speaker`,
  `audio_url`, `english_audio_url`, `audio_start_ms`, `audio_end_ms`;
  unique `(chapter_id, position)`.
- `Token`: `sentence_id`, `position`, `surface`, `dictionary_entry_id` (nullable
  `on_delete: :nilify_all`), `pinyin`, `hsk_level`, char/ms offsets; unique
  `(sentence_id, position)`.

### `UserStoryProgress` schema / columns

`lib/language_app/library/user_story_progress.ex`:

```elixir
schema "user_story_progress" do
  belongs_to :user, LanguageApp.Accounts.User
  belongs_to :story, Story
  belongs_to :chapter, Chapter
  belongs_to :sentence, Sentence

  field :percent_complete, :float, default: 0.0
  field :completed_at, :utc_datetime
  field :last_read_at, :utc_datetime

  timestamps(type: :utc_datetime)
end

def changeset(progress, attrs) do
  progress
  |> cast(attrs, [:chapter_id, :sentence_id, :percent_complete, :completed_at, :last_read_at])
  |> validate_number(:percent_complete, greater_than_or_equal_to: 0.0, less_than_or_equal_to: 100.0)
  |> unique_constraint(:story_id, name: :user_story_progress_user_id_story_id_index)
end
```

Columns from `20261216233236_create_user_progress_and_settings.exs`:
- `user_id` references users `on_delete: :delete_all`, not null
- `story_id` references stories `on_delete: :delete_all`, not null
- `chapter_id` references chapters `on_delete: :nilify_all`, nullable
- `sentence_id` references sentences `on_delete: :nilify_all`, nullable
- `percent_complete` float not null default `0.0`
- `completed_at` utc_datetime nullable
- `last_read_at` utc_datetime nullable
- timestamps
- unique index `[:user_id, :story_id]`; indexes `[:user_id]`, `[:story_id]`

Ownership fields `user_id`/`story_id` are **not castable**; set on struct.

`Library` progress functions:

```elixir
def get_user_story_progress(user_id, story_id)   # nil if missing; preloads :chapter, :sentence
def list_user_story_progress(user_id)            # order last_read_at desc, updated_at desc, id desc;
                                                 # preloads :story, :chapter, :sentence
def update_user_story_progress(user_id, story_id, attrs \\ %{}) # /2 and /3
def change_user_story_progress(progress \\ %UserStoryProgress{}, attrs \\ %{})
```

`update_user_story_progress/3` behavior (important):
- Finds existing by `(user_id, story_id)` or builds new with `user_id`, `story_id`.
- `put_default_last_read_at/1`: if attrs has neither atom key `:last_read_at` nor
  string key `"last_read_at"`, inserts `last_read_at: DateTime.utc_now()`. If key is
  explicitly present with `nil`, it stays nil.
- Runs `UserStoryProgress.changeset/2`, then explicit checks:
  - `ensure_exists(:user_id, User, user_id)` → error `"does not exist"`
  - `ensure_exists(:story_id, Story, story_id)` → error `"does not exist"`
  - `ensure_belongs(:chapter_id, Chapter, :story_id, story_id)` → error
    `"does not exist"` or `"does not belong to this story"`
  - `ensure_sentence_belongs_to_story(story_id)` joins sentence→chapter and checks
    `chapter.story_id == story_id` → error `"does not belong to this story or does not exist"`
- Returns `{:error, %Ecto.Changeset{}}` on validation/FK/belonging errors; no partial write.
- No validation of `completed_at` vs `percent_complete`, no LWW timestamp check; Ecto
  autogenerates `updated_at` on write.

Sync implication: translating mobile `storyId/chapterId/sentenceId` to DB IDs must
check the story exists; for chapter/sentence belonging to that story, if invalid the
existing function rejects the whole row (spec allows skip invalid rows; alternatively
null invalid optional refs before calling). Use transaction.

### `UserListeningMiss` schema / columns

`lib/language_app/library/user_listening_miss.ex`:

```elixir
schema "user_listening_misses" do
  belongs_to :user, LanguageApp.Accounts.User
  belongs_to :sentence, Sentence

  field :miss_count, :integer, default: 1
  field :last_score, :integer
  field :last_missed_at, :utc_datetime

  timestamps(type: :utc_datetime)
end

def changeset(miss, attrs) do
  miss
  |> cast(attrs, [:miss_count, :last_score, :last_missed_at])
  |> validate_required([:miss_count])
  |> validate_number(:miss_count, greater_than_or_equal_to: 1)
  |> validate_number(:last_score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
  |> unique_constraint(:sentence_id, name: :user_listening_misses_user_id_sentence_id_index)
end
```

Migration `20261223071223_create_user_listening_misses.exs`:
- `user_id` references users `on_delete: :delete_all`, not null
- `sentence_id` references sentences `on_delete: :delete_all`, not null
- `miss_count` integer not null default `1`
- `last_score` integer nullable
- `last_missed_at` utc_datetime nullable
- timestamps
- unique index `[:user_id, :sentence_id]`; index `[:user_id, :last_missed_at]`

Ownership fields `user_id`/`sentence_id` are **not castable**; set on struct.
`last_score` must be 0..100 when non-nil; `miss_count` must be >=1.

### `ListeningMisses` API (`lib/language_app/library/listening_misses.ex`)

```elixir
@default_passing_score 80
@levels 1..9

def record_result(user_id, sentence_id, score, opts \\ [])   # /3 and /4
  # opts[:passing_score] default 80
  # score >= passing_score -> clear_miss(user_id, sentence_id):
  #   Repo.delete_all where user_id and sentence_id; returns {:ok, :cleared}
  # else record_miss:
  #   existing row -> changeset miss_count: miss.miss_count + 1,
  #                   last_score: score, last_missed_at: now (utc_now truncated second)
  #   no row -> insert miss_count: 1, last_score: score, last_missed_at: now
  # returns {:ok, miss} | {:error, changeset}

def list_focus_sentence_ids(user_id, hsk_level, limit \\ 10)  # /2 and /3
  # guard integer user, hsk_level in 1..9, integer limit > 0; else []
  # joins sentence->chapter->story; filters:
  #   m.user_id == user_id
  #   story.status == "published" and story.source != "custom"
  #   coalesce(sentence.hsk_level, story.hsk_level) == hsk_level
  #   sentence.zh_text and en_text nonempty
  # order last_missed_at asc, id asc; limit; select m.sentence_id; Enum.uniq()

def missed_counts(user_id) when is_integer(user_id)
  # same joins/filters (published official, nonempty zh/en), group_by coalesce(level),
  # returns map with all keys 1..9 -> count (0 defaults); non-integer -> zeros map
```

Key gaps for sync:
- **No public API to list all raw miss rows** (all sentence IDs/counts/scores/times,
  including custom/draft); `list_focus_sentence_ids` filters published official
  sentences, limits results, and returns only IDs; `missed_counts` returns only
  counts by level. GET sync needs a direct query on `UserListeningMiss` (join
  sentence to translate IDs maybe) ordered like mock (`last_missed_at` then sentence_id).
- **No public delete/clear-all API**; only private `clear_miss/2` invoked by
  `record_result/4` when score >= threshold.
- `record_result/4` is not suitable for snapshot restore because it increments
  `miss_count` from existing, always sets `last_missed_at` to now, ignores incoming
  `missCount`/`lastScore`/`lastMissedAt` (except current score), and deletes rows on
  score >= 80. For authoritative snapshot replacement: within `Repo.transaction`,
  delete the user's rows whose DB sentence_id is not in the translated incoming set
  (or delete all when incoming list empty), and upsert incoming rows with
  `%UserListeningMiss{user_id, sentence_id}` + `UserListeningMiss.changeset` (or
  direct changeset `Ecto.Changeset.change` for fields) translating mobile sentence
  ID → DB sentence ID and skipping unknown/untranslatable IDs.
- Incoming `lastMissedAt` may be nil; changeset allows nil, but `last_missed_at` used
  for ordering. Mock defaults missing to `now` on POST; spec says translate/upsert.
- `record_result/4`'s `last_missed_at` uses `DateTime.utc_now() |> DateTime.truncate(:second)`.

Listening misses tests (`test/language_app/library/listening_misses_test.exs`):
- `create_sentence/2` helper creates published seed story/chapter/sentence with
  unique texts.
- Tests record miss (count increments 1→2, `last_score` updates), focus list/counts,
  pass at 80 deletes row, per-user/per-level isolation, and filtering out draft/custom
  stories. No snapshot/list-all tests exist.

### Existing mobile/API ID translation note

Per spec §3.8/§6.8, sync must translate all content IDs at the boundary:
- `wordProgress.dictionaryEntryId` mobile dictionary ID → DB entry via planned
  `ContentIds.mobile_dict_to_db_entry/1`
- `referenceSentenceId`, `storyProgress.storyId/chapterId/sentenceId`,
  `listeningMisses.sentenceId` mobile seed/custom idiom IDs → DB IDs
- reverse translation on GET/POST `serverState`.
No `ContentIds` module exists in repo yet (grep found no
`mobile_dict_to_db_entry`, no `LanguageApp.Content.ContentIds`); coordinate with
T2/content-ID work. Seed story 1 must exist and sync GET must return nonempty
`wordProgress` and `storyProgress` containing mobile `storyId: 1` for contract test
(this likely depends on dev/demo seed parity, see spec §5).

---

## 4. Migrations / SQLite constraints summary

All relevant migrations (chronological):
1. `priv/repo/migrations/20261216233233_create_users_accounts.exs` — users (FK target).
2. `20261216233234_create_vocabulary_tables.exs` — `dictionary_entries`; unique
   `[:simplified, :pinyin]`; indexes simplified/hsk_level/frequency_rank.
3. `20261216233235_create_library_tables.exs` — stories/chapters/sentences/tokens;
   chapter unique `[:story_id, :position]`, sentence unique `[:chapter_id, :position]`,
   token unique `[:sentence_id, :position]`; FKs `on_delete: :delete_all` for
   chapter/sentence/token tree; token dictionary entry `:nilify_all`.
4. `20261216233236_create_user_progress_and_settings.exs` — `user_word_progress`
   unique `[:user_id, :dictionary_entry_id]`; `user_story_progress` unique
   `[:user_id, :story_id]`; `user_settings` unique `[:user_id]`.
5. `20261217095924_add_auto_scroll_to_user_settings.exs`
6. `20261217101004_add_story_cast_and_sentence_speaker.exs`
7. `20261217204259_add_custom_stories.exs` — `stories.author_id` FK nilify, indexes.
8. `20261217212552_add_shadow_reading_to_user_settings.exs`
9. `20261217213305_add_flashcard_mode_to_user_settings.exs`
10. `20261217213349_add_continuous_reading_to_user_settings.exs` (DB default false)
11. `20261217223636_create_vocab_categories.exs` — `vocab_categories` unique
    `[:user_id, :name]`; adds `user_word_progress.category_id` FK nilify + index.
12. `20261218204530_add_english_audio_url_to_sentences.exs`
13. `20261218210139_add_word_audio_and_reference_sentence.exs` — adds
    `user_word_progress.reference_sentence_id` FK nilify + index; dictionary audio_url.
14. `20261220000410_default_continuous_reading_true.exs` — no-op.
15. `20261220121018_add_known_streak_to_user_word_progress.exs` — adds known_streak.
16. `20261222005547_add_repeat_sentence_to_user_settings.exs`
17. `20261222012501_add_repeat_pause_seconds_to_user_settings.exs`
18. `20261223071223_create_user_listening_misses.exs` — misses table/unique/index.
19. `20261223084534_create_user_listening_history.exs` — `user_listening_history`
    unique `[:user_id, :sentence_id]` (not part of sync payload).
20. `20261223100517_add_hsk_level_to_sentences.exs` — adds `sentences.hsk_level`, backfills
    from max token hsk_level or story hsk_level, index `[:hsk_level]`.

SQLite configuration (`config/config.exs`):
```elixir
config :language_app, LanguageApp.Repo,
  journal_mode: :wal,
  busy_timeout: 5000,
  foreign_keys: :on
```
So FK constraints are enforced; Ecto SQLite does not give FK names in errors, hence
context functions pre-check referenced records. All timestamp fields are
`type: :utc_datetime`. Ecto `:utc_datetime` cast truncates milliseconds to seconds
(verified: `Ecto.Type.cast(:utc_datetime, "2026-01-01T00:00:00.123Z") == {:ok, ~U[2026-01-01 00:00:00Z]}`),
while mobile JS emits ISO strings with `.000Z`/millis — safe to cast but loses
sub-second precision.

---

## 5. Test fixtures / conventions to model sync tests

`test/support/fixtures.ex` (imported by `LanguageApp.DataCase` and `ConnCase`):
- `user_fixture(attrs \\ %{})` — `Accounts.register_user/1`, unique username,
  password `"password1234"`.
- `dictionary_entry_fixture(attrs \\ %{})` — unique `simplified: "词#{n}"`,
  `pinyin: "ci#{n}"`, `definitions: ["word #{n}"]`, `hsk_level: 1`.
- `story_fixture(attrs \\ %{})` — `Library.system_create_story/1`; defaults draft seed
  HSK1 pending; if `status: "published"` and no published_at, calls
  `Library.publish_story/1`.
- `chapter_fixture(story_or_id, attrs \\ %{})` — next position, title defaults.
- `sentence_fixture(chapter_or_id, attrs \\ %{})` — next position, default
  zh `"你好。"`, pinyin `"nǐ hǎo."`, en `"Hello."`.
- `token_fixture(sentence_or_id, attrs \\ %{})` — default surface `"你好"`, offsets.
- `story_with_content_fixture(attrs \\ %{})` — published HSK1 story + chapter +
  sentence + two tokens + dictionary entry; returns `Library.get_story_with_content/1`.
- `unique_suffix/0` uses `System.unique_integer([:positive])`.

`test/support/content_fixtures.ex` is separately loaded only by content pipeline tests;
not needed for sync tests.

Vocabulary test helper at end of `test/language_app/vocabulary_test.exs` shows how to
insert `UserWordProgress` directly with non-castable `category_id`:

```elixir
defp insert_progress(user, entry, attrs) do
  {category_id, attrs} = Map.pop(Map.new(attrs), :category_id)
  progress =
    %UserWordProgress{user_id: user.id, dictionary_entry_id: entry.id}
    |> UserWordProgress.changeset(attrs)
    |> Repo.insert!()
  if category_id do
    progress |> Ecto.Changeset.change(category_id: category_id) |> Repo.update!()
  else
    progress
  end
end
```

Category test model: `Vocabulary.create_category(user.id, "  Lesson 1  ")` trims;
duplicate same name per user errors `"has already been taken"`; same name for another
user allowed; `get_category(user, other_category_id) == nil`.

Library test model: `user story progress` tests use `story_with_content_fixture()`,
assert defaults (`last_read_at` DateTime, `completed_at` nil), update existing without
duplication, percent range validation, invalid FK errors, DB unique `(user_id, story_id)`
error `"has already been taken"`, list ordering by `last_read_at`.

Test conventions: `use LanguageApp.DataCase` (SQLite sandbox is synchronous; tests
default `async: false`, `ListeningMissesTest` explicitly `async: false`); `errors_on/1`;
assert timestamps as `~U[...]`; use `DataCase` `Repo`, `Ecto.Query`, fixtures imports.

---

## 6. Reference contract / store / mock exact expectations

### `api.contract.test.ts` sync test (lines 119–133)

```ts
it('sync get/post round-trip', async () => {
  const sync = await api.getSync();
  expect(sync.wordProgress.length).toBeGreaterThan(0);
  const storyIds = sync.storyProgress.map((p: any) => p.storyId);
  expect(storyIds).toContain(1);
  const posted = await api.postSync({
    baseRevision: sync.revision,
    settings: sync.settings,
    wordProgress: sync.wordProgress,
    categories: sync.categories,
    storyProgress: sync.storyProgress,
    listeningMisses: sync.listeningMisses,
  });
  expect(posted.serverState.revision).toBeGreaterThanOrEqual(sync.revision);
});
```

Also contract requires `GET /api/v1/sync` without auth → 401 (`api.contract.test.ts`
lines 219–222). POST body shape is exactly those six keys (app does not send
`deleteCategories`/`votes` today).

### `api.ts` types/routes

```ts
export interface SyncState {
  revision: number;
  settings: Record<string, unknown> | null;
  wordProgress: any[];
  categories: any[];
  storyProgress: any[];
  listeningMisses: any[];
  votes: any[];
}
getSync() { return request<SyncState>('/api/v1/sync'); }
postSync(payload: Record<string, unknown>) {
  return request<{ revision: number; applied: number; serverState: SyncState }>(
    '/api/v1/sync', { method: 'POST', body: payload });
}
```

### `store.tsx` payload interfaces (exact shapes)

```ts
export interface WordProgress {
  dictionaryEntryId: number;
  status: WordStatus; // 'new' | 'saved' | 'learning' | 'known' | 'needs_practice'
  dueAt: string | null;
  intervalDays: number;
  easeFactor: number;
  reps: number;
  lapses: number;
  knownStreak: number;
  lastReviewedAt: string | null;
  categoryId: number | null;
  referenceSentenceId: number | null;
  updatedAt: string;
}

export interface StoryProgress {
  storyId: number;
  chapterId: number | null;
  sentenceId: number | null;
  percentComplete: number;
  completedAt: string | null;
  lastReadAt: string;
  updatedAt: string;
}

export interface Category { id: number; name: string; createdAt: string; }

export interface ListeningMiss {
  sentenceId: number;
  missCount: number;
  lastScore: number;
  lastMissedAt: string;
}
```

`buildSyncPayload` (POST body):

```ts
{
  baseRevision: 0,
  settings: s.settings, // 13 camelCase keys
  wordProgress: Object.values(s.wordProgress).map(p => ({
    dictionaryEntryId: p.dictionaryEntryId,
    status: p.status,
    dueAt: p.dueAt,
    intervalDays: p.intervalDays,
    easeFactor: p.easeFactor,
    reps: p.reps,
    lapses: p.lapses,
    knownStreak: p.knownStreak,
    lastReviewedAt: p.lastReviewedAt,
    categoryId: p.categoryId,
    referenceSentenceId: p.referenceSentenceId,
    updatedAt: p.updatedAt,
  })),
  categories: s.categories, // [{id, name, createdAt}]
  storyProgress: Object.values(s.storyProgress).map(p => ({
    storyId: p.storyId,
    chapterId: p.chapterId,
    sentenceId: p.sentenceId,
    percentComplete: p.percentComplete,
    completedAt: p.completedAt,
    lastReadAt: p.lastReadAt,
    updatedAt: p.updatedAt,
  })),
  listeningMisses: Object.values(s.listeningMisses), // [{sentenceId, missCount, lastScore, lastMissedAt}]
}
```

`store.tsx` hydration (`hydrateFromServer`) tolerates both camelCase and snake_case
for incoming sync rows (`r.dictionaryEntryId ?? r.dictionary_entry_id`, etc.), defaults
missing status to `'learning'`, intervals/ease/reps etc., and `updatedAt` to now.
Merge semantics are local-first:
- `next.wordProgress = { ...remoteWords, ...next.wordProgress }` (local wins on same key)
- `next.storyProgress = { ...remoteStories, ...next.storyProgress }`
- categories adopted only if `next.categories.length === 0`
- listening misses adopted only if local has no entry for that sentence
- server settings adopted only on fresh login/different user (`me.settings`), not on
  background refresh unless `adoptSettings`.

App pushes after local mutations via debounced `api.postSync(buildSyncPayload(...))`
(600 ms), and `syncNow` sends same payload. It **ignores the POST response** except
`postSync` error handling; it does not consume `serverState` or `applied` for
hydration today. It does not send `votes`. Logout clears local state (including local
settings/progress), so absence of rows in a later POST is **not** a delete signal for
word/story progress (matches spec).

### Mock reference (`/Users/nathan/coding/language_device/api-mock/src/app.mjs`)

- `GET /api/v1/sync` returns:
  `{revision, settings, wordProgress, categories, storyProgress, listeningMisses, votes}`.
- POST validates `wordProgress/categories/deleteCategories/storyProgress/listeningMisses`
  are arrays and `settings` is an object; otherwise 422 envelope.
- `applied`: increments 1 for settings if present, plus each upserted/replaced word
  progress/category/story progress/listening miss; categories also support
  `deleteCategories` in mock (spec says app never sends today; Phoenix can ignore or
  support).
- Upserts by key (`dictionaryEntryId`, `storyId`, `sentenceId`) using `compareUpdatedAt`
  LWW; categories match by id OR name; response includes `revision` incremented by 1
  and `serverState` same shape as GET.
- Mock GET listening misses returns all rows sorted `lastMissedAt` then `sentenceId`,
  with `{sentenceId, missCount, lastScore, lastMissedAt}`; it does not apply
  published/official filtering at sync response time (unlike `ListeningMisses` focus queries).
- Mock `votes` is array of story IDs; spec permits `[]` for Phoenix.

### Appendix C / contract example caveat

Spec §3.8 GET/POST example includes `updatedAt` in each `wordProgress` and
`storyProgress`; Appendix C example omits `updatedAt` in those entries. Store code
defaults missing `updatedAt` to now on ingest, but §3.8 type contract includes it —
Phoenix serializer should include `updatedAt` (ISO8601 UTC) on every word/story
progress row (and `createdAt` on categories).

---

## 7. Implementation risks / gotchas checklist

1. **`UserWordProgress.changeset` cannot cast `category_id`** (nor `user_id`,
   `dictionary_entry_id`). Verify sync assigns category with `Ecto.Changeset.change`
   / direct struct + explicit ownership checks. `import_words` does this with
   `set_progress_category/2`.
2. **Settings update rejects invalid fields wholesale**; sync spec wants ignore
   invalid fields/clamp rather than fail the entire sync. Normalize camelCase →
   snake_case, filter invalid per field (or validate/merge valid subset), then upsert;
   settings POST must insert defaults if no row (use `ensure_user_settings` or
   `change_user_settings` on `%UserSettings{user_id: id}` + `Repo.insert_or_update`).
3. **Settings defaults mismatch**: DB migration default for `continuous_reading` is
   false, app/schema default true; `get_user_settings/1` returns schema default true
   when no row. Don't treat absence of row differently in sync.
4. **Categories ownership**: client IDs can collide across users. Spec §6.8
   recommends per-user name mapping and returning canonical DB IDs in `serverState`;
   word progress `categoryId` must be resolved via client-id → server-id map; unknown
   → nil.
5. **`ListeningMisses` lacks list-all and snapshot replace API**. GET needs direct
   query over `UserListeningMiss`; POST needs transactional delete-not-in-incoming +
   direct upsert via changeset (not `record_result/4`, which increments counts,
   overwrites time to now, and deletes on score >= 80). Ensure empty incoming clears
   all rows for user; unknown mobile sentence IDs skipped; return all resulting rows
   translated to mobile IDs.
6. **Content ID translation missing**: no `ContentIds` module exists yet; all sync
   payload IDs are mobile IDs in both directions. Seed sync test expects GET
   `wordProgress.length > 0` and `storyProgress` contains `storyId: 1`; depends on
   seed/demo data parity (spec §5).
7. **Story progress validation**: `Library.update_user_story_progress/3` rejects rows
   where chapter/sentence don't belong to story; also defaults `last_read_at` to now
   when key absent. For sync pass explicit `last_read_at` (from `lastReadAt`) and
   either skip invalid rows or null invalid chapter/sentence refs before calling.
   `percent_complete` must be 0..100 (mobile app can send 35.0 etc.).
8. **Time precision / timestamps**: `:utc_datetime` cast truncates milliseconds
   (mobile ISO `.000Z` etc. is accepted but normalized to seconds). `updated_at`/
   `inserted_at` are not castable; Ecto generates them on write. If LWW comparison
   uses incoming `updatedAt` vs stored `updated_at`, parse to `DateTime` and compare;
   decide whether to persist incoming timestamp explicitly (needs
   `Ecto.Changeset.change`/direct update) or accept server `updated_at` for next GET.
9. **Transactional sync**: spec requires transactional per request to avoid partial
   state; wrap all category/word/story/listening/settings writes in one
   `Repo.transaction/1`. Skip unknown/invalid rows instead of 500; malformed payload
   may return 422 envelope or ignore invalid rows (never 500 on unknown IDs).
10. **FK enforcement**: SQLite `foreign_keys: :on`; direct changeset inserts with
    invalid `user_id`/`dictionary_entry_id`/`sentence_id` can raise instead of
    returning changeset errors. Explicitly check referenced IDs before insert/update
    (as existing context helpers do) or rescue constraint errors and skip.
11. **`applied` count semantics**: spec says count of upserted records (mock counts
    settings as 1 when present + each upsert; exact number likely not heavily
    asserted, contract only checks `serverState.revision >= sync.revision`).
12. **`votes` in GET**: app doesn't use it; return `[]` or user upvoted story IDs
    `{storyId: mobile}`; POST has no votes array.
