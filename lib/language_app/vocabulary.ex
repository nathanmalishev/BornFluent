defmodule LanguageApp.Vocabulary do
  @moduledoc """
  Vocabulary context: dictionary entries, per-user word progress, and
  spaced-repetition review scheduling.

  ## Statuses

  `user_word_progress.status` is one of `"new"`, `"saved"`, `"learning"`,
  `"known"`, or `"needs_practice"`.

    * `mark_word/3` is the reader's explicit "mark known / needs practice"
      action. It creates the progress row if needed and sets the status.
    * `due_words/2` returns rows in `"learning"` or `"needs_practice"` whose
      `due_at` is at or before `now`.
    * `review_word/4` / `update_srs/3` apply a flashcard rating
      (`:again`, `:hard`, `:good`, `:easy`) using `LanguageApp.Vocabulary.SRS`.

  ## Examples

      {:ok, entry} = Vocabulary.get_or_create_dictionary_entry(%{simplified: "你好", pinyin: "nǐ hǎo", definitions: ["hello"], hsk_level: 1})
      {:ok, progress} = Vocabulary.mark_word(user_id, entry.id, "needs_practice")
      {:ok, progress} = Vocabulary.review_word(user_id, entry.id, :good)
  """

  import Ecto.Query

  alias LanguageApp.Accounts.User
  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Library.Sentence
  alias LanguageApp.MobileAPI.SyncRevision
  alias LanguageApp.Repo

  alias LanguageApp.Vocabulary.{
    Category,
    CategoryTombstone,
    DictionaryEntry,
    SRS,
    UserWordProgress
  }

  @type progress_status :: String.t()

  @max_import_words 500
  @max_import_token_length 16

  ## Categories

  @doc "Lists a user's vocabulary categories, ordered by name."
  @spec list_categories(integer()) :: [Category.t()]
  def list_categories(user_id) when is_integer(user_id) do
    Repo.all(
      from c in Category,
        where: c.user_id == ^user_id,
        order_by: [asc: c.name, asc: c.id]
    )
  end

  @doc "Gets a category owned by the user, or nil."
  @spec get_category(integer(), integer() | term()) :: Category.t() | nil
  def get_category(user_id, category_id)
      when is_integer(user_id) and is_integer(category_id) do
    Repo.get_by(Category, id: category_id, user_id: user_id)
  end

  def get_category(_user_id, _category_id), do: nil

  @doc "Creates a category for a user. Returns `{:ok, category}` or `{:error, changeset}`."
  @spec create_category(integer(), String.t()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()}
  def create_category(user_id, name) when is_integer(user_id) do
    %Category{user_id: user_id}
    |> Category.changeset(%{name: name})
    |> Repo.insert()
  end

  @doc "Returns a changeset for a category."
  @spec change_category(Category.t(), map()) :: Ecto.Changeset.t()
  def change_category(%Category{} = category, attrs \\ %{}) do
    Category.changeset(category, attrs)
  end

  @doc """
  Updates a category owned by the user (currently only its name).

  Returns `{:ok, category}`, `{:error, changeset}` for invalid/duplicate names,
  or `{:error, :not_found}` when the category does not exist or belongs to
  another user.
  """
  @spec update_category(integer(), integer() | term(), map()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()} | {:error, :not_found}
  def update_category(user_id, category_id, attrs) when is_integer(user_id) do
    Repo.transaction(fn ->
      case get_category(user_id, category_id) do
        nil ->
          Repo.rollback(:not_found)

        %Category{} = category ->
          old_name = category.name

          case category |> Category.changeset(attrs) |> Repo.update() do
            {:ok, updated} ->
              if updated.name != old_name do
                _ = put_category_tombstone(user_id, old_name, updated.id, DateTime.utc_now())
              end

              _ = SyncRevision.bump(user_id)
              updated

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
      end
    end)
    |> case do
      {:ok, category} -> {:ok, category}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes a category owned by the user.

  Word-progress rows assigned to the category are kept and become
  uncategorized (`category_id` is nilified by the database foreign key).
  Returns `{:ok, category}` or `{:error, :not_found}` when the category does
  not exist or belongs to another user.
  """
  @spec delete_category(integer(), integer() | term()) ::
          {:ok, Category.t()} | {:error, :not_found}
  def delete_category(user_id, category_id) when is_integer(user_id) do
    Repo.transaction(fn ->
      case get_category(user_id, category_id) do
        nil ->
          Repo.rollback(:not_found)

        %Category{} = category ->
          # Persist the pre-delete timestamp floor before removing the row so a
          # GET /sync after deletion cannot return a lower revision.
          _ = SyncRevision.current(user_id)
          _ = put_category_tombstone(user_id, category.name, nil, DateTime.utc_now())

          case Repo.delete(category) do
            {:ok, deleted} ->
              _ = SyncRevision.bump(user_id)
              deleted

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
      end
    end)
    |> case do
      {:ok, category} -> {:ok, category}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Resolves the historical reconciliation mapping for a category `name` at the
  mobile snapshot timestamp. Returns the earliest tombstone at or after the
  snapshot (so reused names keep their historical identity mapping), or nil
  when the snapshot is newer than all tombstones and may create/reuse the name.
  """
  @spec resolve_category_tombstone(integer(), String.t(), DateTime.t() | nil) ::
          CategoryTombstone.t() | nil
  def resolve_category_tombstone(user_id, name, snapshot_at)
      when is_integer(user_id) and is_binary(name) do
    query =
      from t in CategoryTombstone,
        where: t.user_id == ^user_id and t.name == ^String.trim(name)

    case snapshot_at do
      %DateTime{} = timestamp ->
        Repo.one(
          query
          |> where([t], t.changed_at >= ^timestamp)
          |> order_by([t], asc: t.changed_at, asc: t.id)
          |> limit(1)
        )

      _ ->
        Repo.one(
          query
          |> order_by([t], desc: t.changed_at, desc: t.id)
          |> limit(1)
        )
    end
  end

  def resolve_category_tombstone(_user_id, _name, _snapshot_at), do: nil

  @doc false
  def put_category_tombstone(user_id, name, replacement_category_id, %DateTime{} = changed_at) do
    %CategoryTombstone{user_id: user_id}
    |> CategoryTombstone.changeset(%{
      name: String.trim(name),
      replacement_category_id: replacement_category_id,
      changed_at: changed_at
    })
    |> Repo.insert!()

    :ok
  end

  @doc """
  Finds an existing category by trimmed name for the user, or creates it.

  Returns `{:ok, category}` or `{:error, changeset}`.
  """
  @spec get_or_create_category(integer(), String.t()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()}
  def get_or_create_category(user_id, name) when is_integer(user_id) do
    trimmed = name |> to_string() |> String.trim()

    case Repo.get_by(Category, user_id: user_id, name: trimmed) do
      %Category{} = category ->
        {:ok, category}

      nil ->
        case create_category(user_id, trimmed) do
          {:ok, category} ->
            {:ok, category}

          {:error, changeset} ->
            if unique_error?(changeset) do
              case Repo.get_by(Category, user_id: user_id, name: trimmed) do
                %Category{} = category -> {:ok, category}
                nil -> {:error, changeset}
              end
            else
              {:error, changeset}
            end
        end
    end
  end

  @doc """
  Mass-imports Chinese words into a user's vocabulary.

  `input` is a comma-separated string (ASCII or full-width commas, `、`, or
  newlines) or a list of words. Whitespace is trimmed and duplicates within the
  input are ignored. Each word is matched to an existing dictionary entry by
  simplified form, or a new entry is created when none exists.

  Words already in the user's vocabulary (any status other than `"new"`) are
  skipped and reported in `:duplicates` so a user never gets repeated words.
  New words are saved with the given `:status`; an existing `"new"` progress row
  is promoted to the requested status. When a category is supplied (via
  `:category_id` owned by the user or `:category_name`), every newly imported
  word is placed in that category.

  With `:fill_category_first` enabled and a category supplied, words already in
  the user's vocabulary are moved into that category (their progress row's
  `category_id` is reassigned, so they are never duplicated in two categories)
  instead of being skipped as duplicates. Their status and scheduling are left
  untouched.

  Options:

    * `:category_id` - existing category id owned by the user
    * `:category_name` - category name to find or create
    * `:status` - status for newly saved words: `"saved"`, `"learning"`
      (default), or `"known"`
    * `:fill_category_first` - when `true`, reassign existing words in the
      target category instead of treating them as duplicates (default `false`)

  Returns `{:ok, report}` where the report contains `:imported` (newly added
  to the user's vocabulary), `:moved` (existing words moved into the target
  category), `:created_entries`, `:invalid` (skipped tokens), `:duplicates`
  (tokens already in the user's vocabulary), `:category`, `:imported_entry_ids`
  (newly matched/created dictionary entry ids only), and `:entry_ids` (all
  matched/created/moved dictionary entry ids).
  """
  @spec import_words(integer(), String.t() | [String.t()], keyword()) ::
          {:ok, map()} | {:error, term()}
  def import_words(user_id, input, opts \\ []) when is_integer(user_id) do
    status = normalize_status(Keyword.get(opts, :status, "learning"))
    fill_category_first = truthy_import_flag(Keyword.get(opts, :fill_category_first, false))
    language = LanguageApp.Languages.code_or_default(Keyword.get(opts, :language, "zh"))

    with {:ok, category} <- resolve_import_category(user_id, opts),
         :ok <- validate_import_status(status),
         tokens = parse_import_tokens(input),
         :ok <- validate_import_count(tokens),
         :ok <- validate_import_presence(tokens) do
      case Repo.transaction(fn ->
             Enum.reduce(
               tokens,
               %{
                 imported: 0,
                 moved: 0,
                 created_entries: 0,
                 invalid: [],
                 duplicates: [],
                 category: category,
                 imported_entry_ids: [],
                 entry_ids: []
               },
               fn token, report ->
                 case import_single_word(
                        user_id,
                        token,
                        category,
                        status,
                        fill_category_first,
                        language
                      ) do
                   {:ok, _created_entry?, entry_id, true} ->
                     %{
                       report
                       | moved: report.moved + 1,
                         entry_ids: report.entry_ids ++ [entry_id]
                     }

                   {:ok, created_entry?, entry_id, false} ->
                     %{
                       report
                       | imported: report.imported + 1,
                         created_entries:
                           report.created_entries +
                             if(created_entry?,
                               do: 1,
                               else: 0
                             ),
                         imported_entry_ids: report.imported_entry_ids ++ [entry_id],
                         entry_ids: report.entry_ids ++ [entry_id]
                     }

                   {:duplicate, token} ->
                     %{report | duplicates: report.duplicates ++ [token]}

                   {:error, _reason} ->
                     %{report | invalid: report.invalid ++ [token]}
                 end
               end
             )
           end) do
        {:ok, report} ->
          _ = WordLookup.enqueue_entries(report.entry_ids)
          {:ok, report}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  ## Dictionary entries

  @doc "Gets a dictionary entry by id, or nil."
  @spec get_dictionary_entry(integer() | term()) :: DictionaryEntry.t() | nil
  def get_dictionary_entry(id) when is_integer(id), do: Repo.get(DictionaryEntry, id)
  def get_dictionary_entry(_), do: nil

  @doc "Gets a dictionary entry by id, raising if not found."
  @spec get_dictionary_entry!(integer()) :: DictionaryEntry.t()
  def get_dictionary_entry!(id), do: Repo.get!(DictionaryEntry, id)

  @doc """
  Gets all dictionary entries matching the given ids in a single query.

  Non-integer ids are ignored and missing ids are absent from the result.
  """
  @spec get_dictionary_entries([integer() | term()]) :: [DictionaryEntry.t()]
  def get_dictionary_entries(ids) when is_list(ids) do
    case ids |> Enum.filter(&is_integer/1) |> Enum.uniq() do
      [] -> []
      ids -> Repo.all(from e in DictionaryEntry, where: e.id in ^ids)
    end
  end

  def get_dictionary_entries(_ids), do: []

  @doc """
  Looks up a dictionary entry by simplified form and optional pinyin.

  When `pinyin` is nil, the first matching entry for the simplified form is
  returned (ordered by id). Pass pinyin to disambiguate polyphonic words.
  """
  @spec get_dictionary_entry_by_simplified(String.t(), String.t() | nil, keyword()) ::
          DictionaryEntry.t() | nil
  def get_dictionary_entry_by_simplified(simplified, pinyin \\ nil, opts \\ [])

  def get_dictionary_entry_by_simplified(simplified, nil, opts) when is_binary(simplified) do
    language = Keyword.get(opts, :language, "zh")
    query = from d in DictionaryEntry, where: d.simplified == ^simplified

    query =
      if language in [nil, :all], do: query, else: where(query, [d], d.language_code == ^language)

    Repo.one(query |> order_by([d], d.id) |> limit(1))
  end

  def get_dictionary_entry_by_simplified(simplified, pinyin, opts)
      when is_binary(simplified) and is_binary(pinyin) do
    language = Keyword.get(opts, :language, "zh")
    query = from d in DictionaryEntry, where: d.simplified == ^simplified and d.pinyin == ^pinyin

    query =
      if language in [nil, :all], do: query, else: where(query, [d], d.language_code == ^language)

    Repo.one(query |> limit(1))
  end

  @dictionary_payload_fields [
    :language_code,
    :simplified,
    :traditional,
    :pinyin,
    :definitions,
    :hsk_level,
    :pos,
    :frequency_rank
  ]

  @doc "Creates a dictionary entry. Returns `{:ok, entry}` or `{:error, changeset}`."
  @spec create_dictionary_entry(map() | keyword()) ::
          {:ok, DictionaryEntry.t()} | {:error, Ecto.Changeset.t()}
  def create_dictionary_entry(attrs) do
    %DictionaryEntry{}
    |> DictionaryEntry.changeset(attrs)
    |> Repo.insert()
    |> tap(&invalidate_created_dictionary_entry/1)
  end

  @doc """
  Updates a dictionary entry. Returns `{:ok, entry}` or `{:error, changeset}`.

  Options:

    * `:invalidate_cache` - when false, skip the cache invalidation for this
      write (default true). Callers updating many entries in one batch should
      invalidate once after the batch to avoid rebuilding caches repeatedly.
  """
  @spec update_dictionary_entry(DictionaryEntry.t(), map(), keyword()) ::
          {:ok, DictionaryEntry.t()} | {:error, Ecto.Changeset.t()}
  def update_dictionary_entry(%DictionaryEntry{} = entry, attrs, opts \\ []) do
    changeset = DictionaryEntry.changeset(entry, attrs)
    result = Repo.update(changeset)

    if Keyword.get(opts, :invalidate_cache, true) do
      invalidate_updated_dictionary_entry(result, changeset)
    end

    result
  end

  defp invalidate_created_dictionary_entry({:ok, _entry}) do
    LanguageApp.MobileAPI.ContentIds.reset()
    LanguageApp.MobileAPI.CatalogCache.reset_dictionary()
    :ok
  end

  defp invalidate_created_dictionary_entry(_result), do: :ok

  defp invalidate_updated_dictionary_entry({:ok, _entry}, changeset) do
    changed = changeset.changes |> Map.keys() |> MapSet.new()

    cond do
      :simplified in changed or :language_code in changed ->
        LanguageApp.MobileAPI.ContentIds.reset()
        LanguageApp.MobileAPI.CatalogCache.reset_catalog()
        LanguageApp.MobileAPI.CatalogCache.reset_dictionary()

      Enum.any?(@dictionary_payload_fields, &(&1 in changed)) ->
        LanguageApp.MobileAPI.CatalogCache.reset_dictionary()

      true ->
        :ok
    end

    :ok
  end

  defp invalidate_updated_dictionary_entry(_result, _changeset), do: :ok

  @doc "Returns a changeset for a dictionary entry (for forms/imports)."
  @spec change_dictionary_entry(DictionaryEntry.t(), map()) :: Ecto.Changeset.t()
  def change_dictionary_entry(%DictionaryEntry{} = entry \\ %DictionaryEntry{}, attrs \\ %{}) do
    DictionaryEntry.changeset(entry, attrs)
  end

  @doc """
  Finds an existing dictionary entry or creates it.

  Lookup is by `[:simplified, :pinyin]`. If a concurrent insert hits the unique
  constraint, the existing row is fetched and returned. Returns
  `{:ok, entry}` or `{:error, changeset}`.
  """
  @spec get_or_create_dictionary_entry(map()) ::
          {:ok, DictionaryEntry.t()} | {:error, Ecto.Changeset.t()}
  def get_or_create_dictionary_entry(attrs) when is_map(attrs) do
    simplified = attr(attrs, :simplified)
    pinyin = attr(attrs, :pinyin) || ""
    language = attr(attrs, :language_code) || "zh"

    if is_nil(simplified) do
      create_dictionary_entry(attrs)
    else
      query =
        from d in DictionaryEntry,
          where:
            d.language_code == ^language and d.simplified == ^simplified and
              d.pinyin == ^pinyin

      case Repo.one(query) do
        %DictionaryEntry{} = entry ->
          {:ok, entry}

        nil ->
          case create_dictionary_entry(attrs) do
            {:ok, entry} ->
              {:ok, entry}

            {:error, changeset} ->
              if unique_error?(changeset) do
                case Repo.one(query) do
                  %DictionaryEntry{} = entry -> {:ok, entry}
                  nil -> {:error, changeset}
                end
              else
                {:error, changeset}
              end
          end
      end
    end
  end

  @doc """
  Lists dictionary entries ordered by frequency rank then simplified form.

  Options:

    * `:hsk_level` - filter to a discrete HSK level (1..9)
    * `:limit` - maximum rows (default 50; pass `nil` for no limit)
    * `:offset` - rows to skip (default 0)
  """
  @spec list_dictionary_entries(keyword()) :: [DictionaryEntry.t()]
  def list_dictionary_entries(opts \\ []) do
    DictionaryEntry
    |> filter_dictionary_language(Keyword.get(opts, :language, "zh"))
    |> filter_hsk_level(opts[:hsk_level])
    |> order_by([d], asc_nulls_last: d.frequency_rank, asc: d.simplified, asc: d.id)
    |> apply_limit_offset(opts)
    |> Repo.all()
  end

  @doc """
  Searches dictionary entries by simplified, traditional, pinyin, or definitions.

  Results are ordered by HSK level then frequency rank then simplified. Blank
  queries fall back to `list_dictionary_entries/1`. Accepts `:hsk_level`,
  `:limit` (default 50), and `:offset`.

  Matching uses SQLite `LIKE`: case-insensitive for ASCII, diacritic-sensitive
  for pinyin (search `"píng"` rather than `"ping"`).
  """
  @spec search_dictionary_entries(String.t() | nil, keyword()) :: [DictionaryEntry.t()]
  def search_dictionary_entries(query, opts \\ [])

  def search_dictionary_entries(query, opts) when query in [nil, ""] do
    list_dictionary_entries(opts)
  end

  def search_dictionary_entries(query, opts) when is_binary(query) do
    trimmed = String.trim(query)

    if trimmed == "" do
      list_dictionary_entries(opts)
    else
      pattern = "%" <> escape_like(trimmed) <> "%"

      DictionaryEntry
      |> filter_dictionary_language(Keyword.get(opts, :language, "zh"))
      |> filter_hsk_level(opts[:hsk_level])
      |> where(
        [d],
        fragment("? LIKE ? ESCAPE '\\'", d.simplified, ^pattern) or
          fragment("? LIKE ? ESCAPE '\\'", d.traditional, ^pattern) or
          fragment("? LIKE ? ESCAPE '\\'", d.pinyin, ^pattern) or
          fragment("? LIKE ? ESCAPE '\\'", d.definitions, ^pattern)
      )
      |> order_by([d], asc_nulls_last: d.hsk_level, asc_nulls_last: d.frequency_rank, asc: d.id)
      |> apply_limit_offset(opts)
      |> Repo.all()
    end
  end

  ## User word progress

  @doc """
  Lists all word-progress rows for a user (with dictionary entries preloaded),
  most recently updated first.
  """
  @spec get_user_progress(integer()) :: [UserWordProgress.t()]
  def get_user_progress(user_id) when is_integer(user_id) do
    Repo.all(
      from p in UserWordProgress,
        where: p.user_id == ^user_id,
        order_by: [desc: p.updated_at, desc: p.id],
        preload: [:dictionary_entry, :category]
    )
  end

  @doc """
  Gets a single user word-progress row (with dictionary entry preloaded), or nil.
  """
  @spec get_user_progress(integer(), integer()) :: UserWordProgress.t() | nil
  def get_user_progress(user_id, dictionary_entry_id)
      when is_integer(user_id) and is_integer(dictionary_entry_id) do
    Repo.one(
      from p in UserWordProgress,
        where: p.user_id == ^user_id and p.dictionary_entry_id == ^dictionary_entry_id,
        preload: [:dictionary_entry, :category, :reference_sentence]
    )
  end

  @doc """
  Marks a word for a user with the given status.

  Accepted statuses: `"new"`, `"learning"`, `"known"`, `"needs_practice"`
  (atoms are normalized to strings). Creates the progress row when it does not
  exist.

  When the resulting status is `"learning"` or `"needs_practice"` and `due_at`
  is nil or in the future, `due_at` is reset to now so the word is immediately
  reviewable. Marking `"new"` or `"saved"` clears `due_at`. Marking `"known"`
  leaves scheduling fields untouched (and removes the word from due reviews
  because of its status).

  Options:

    * `:reference_sentence_id` (or `:sentence_id`) - sentence where the learner
      encountered/heard the word; stored so flashcards can replay it. Omit it
      (e.g. when marking from the vocabulary list) to leave any existing
      reference untouched.

  Returns `{:ok, %UserWordProgress{}}` or `{:error, changeset}`.
  """
  @spec mark_word(integer(), integer(), progress_status() | atom(), keyword()) ::
          {:ok, UserWordProgress.t()} | {:error, Ecto.Changeset.t()}
  def mark_word(user_id, dictionary_entry_id, status \\ "learning", opts \\ [])
      when is_integer(user_id) and is_integer(dictionary_entry_id) do
    status = normalize_status(status)
    now = DateTime.utc_now()

    progress =
      Repo.get_by(UserWordProgress,
        user_id: user_id,
        dictionary_entry_id: dictionary_entry_id
      ) ||
        %UserWordProgress{user_id: user_id, dictionary_entry_id: dictionary_entry_id}

    attrs = %{status: status, known_streak: 0, client_updated_at: nil}

    attrs =
      if status in ["learning", "needs_practice"] and
           (is_nil(progress.due_at) or DateTime.compare(progress.due_at, now) == :gt) do
        Map.put(attrs, :due_at, now)
      else
        attrs
      end

    attrs = if status in ["new", "saved"], do: Map.put(attrs, :due_at, nil), else: attrs

    result =
      progress
      |> UserWordProgress.changeset(attrs)
      |> put_reference_sentence(opts)
      |> ensure_exists(:user_id, User, user_id)
      |> ensure_exists(:dictionary_entry_id, DictionaryEntry, dictionary_entry_id)
      |> Repo.insert_or_update()

    maybe_enqueue_definition_lookup(result, dictionary_entry_id, opts)
  end

  @doc """
  Lists the user's saved words (excludes `"new"` by default), with dictionary
  entries preloaded, most recently updated first.

  Options:

    * `:status` - a status string/atom, a list of statuses, or `:all` to
      include every row including `"new"`.
  """
  @spec list_saved_words(integer(), keyword()) :: [UserWordProgress.t()]
  def list_saved_words(user_id, opts \\ []) when is_integer(user_id) do
    UserWordProgress
    |> where([p], p.user_id == ^user_id)
    |> filter_progress_language(opts[:language])
    |> filter_status(opts[:status])
    |> order_by([p], desc: p.updated_at, desc: p.id)
    |> preload([:dictionary_entry, :category, :reference_sentence])
    |> Repo.all()
  end

  @doc """
  Returns word-progress rows due for review at or before `now` (defaults to the
  current UTC time), ordered by `due_at` ascending, with dictionary entries
  preloaded.

  Only rows with status `"learning"` or `"needs_practice"` are included.
  Options: `:now`, `:limit`, `:category` (`:all`/omitted, `:uncategorized`, or a
  category id — the `:limit` applies after the category filter), and
  `:hsk_level` (integer 1..9 to filter by the word's HSK level).
  """
  @spec due_words(integer(), keyword()) :: [UserWordProgress.t()]
  def due_words(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    UserWordProgress
    |> where(
      [p],
      p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
        not is_nil(p.due_at) and p.due_at <= ^now
    )
    |> filter_due_language(opts[:language])
    |> filter_due_category(opts[:category])
    |> filter_due_hsk_level(opts[:hsk_level])
    |> order_by([p], asc: p.due_at, asc: p.id)
    |> maybe_limit(opts[:limit])
    |> preload([:dictionary_entry, :reference_sentence])
    |> Repo.all()
  end

  @doc "Counts due words for a user. Accepts the same options as `due_words/2`."
  @spec count_due_words(integer(), keyword()) :: non_neg_integer()
  def count_due_words(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    UserWordProgress
    |> where(
      [p],
      p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
        not is_nil(p.due_at) and p.due_at <= ^now
    )
    |> filter_due_language(opts[:language])
    |> filter_due_category(opts[:category])
    |> filter_due_hsk_level(opts[:hsk_level])
    |> select([p], count(p.id))
    |> Repo.one()
  end

  @doc """
  Returns due-word counts grouped for the review category picker.

  Returns `%{all: total, uncategorized: n, categories: %{category_id => n}}`
  using the same due predicate as `due_words/2`. Accepts `:now` and
  `:hsk_level` (to count only words at that HSK level).
  """
  @spec due_category_counts(integer(), keyword()) :: %{
          all: non_neg_integer(),
          uncategorized: non_neg_integer(),
          categories: %{integer() => non_neg_integer()}
        }
  def due_category_counts(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    rows =
      UserWordProgress
      |> where(
        [p],
        p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
          not is_nil(p.due_at) and p.due_at <= ^now
      )
      |> filter_due_language(opts[:language])
      |> filter_due_hsk_level(opts[:hsk_level])
      |> group_by([p], p.category_id)
      |> select([p], {p.category_id, count(p.id)})
      |> Repo.all()

    categories =
      for {category_id, count} <- rows, is_integer(category_id), into: %{} do
        {category_id, count}
      end

    uncategorized = Enum.find_value(rows, 0, fn {id, count} -> if is_nil(id), do: count end)
    all = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    %{all: all, uncategorized: uncategorized, categories: categories}
  end

  @doc """
  Returns due-word counts grouped by the word's dictionary HSK level within an
  optional category scope.

  Returns `%{all: total, levels: %{hsk_level => count}}` using the same due
  predicate as `due_words/2`. Accepts `:now` and `:category`.
  """
  @spec due_level_counts(integer(), keyword()) :: %{
          all: non_neg_integer(),
          levels: %{integer() => non_neg_integer()}
        }
  def due_level_counts(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    rows =
      UserWordProgress
      |> where(
        [p],
        p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
          not is_nil(p.due_at) and p.due_at <= ^now
      )
      |> filter_due_language(opts[:language])
      |> filter_due_category(opts[:category])
      |> join(:inner, [p], d in assoc(p, :dictionary_entry))
      |> then(fn q ->
        case opts[:language] do
          nil -> q
          :all -> q
          lang -> where(q, [p, d], d.language_code == ^lang)
        end
      end)
      |> group_by([p, d], d.hsk_level)
      |> select([p, d], {d.hsk_level, count(p.id)})
      |> Repo.all()

    levels =
      for {level, count} <- rows, is_integer(level), into: %{} do
        {level, count}
      end

    all = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    %{all: all, levels: levels}
  end

  @doc "Returns true when the user has any word-progress row without a category."
  @spec has_uncategorized_words?(integer()) :: boolean()
  def has_uncategorized_words?(user_id) when is_integer(user_id) do
    Repo.exists?(
      from p in UserWordProgress,
        where: p.user_id == ^user_id and is_nil(p.category_id)
    )
  end

  @doc """
  Applies a flashcard rating to an existing progress struct using `SRS.review/3`
  and persists the updated scheduling fields and status.

  Options: `:now` (fixed timestamp for deterministic tests).
  Returns `{:ok, progress}` or `{:error, changeset}`.
  """
  @spec update_srs(UserWordProgress.t(), SRS.rating() | String.t(), keyword()) ::
          {:ok, UserWordProgress.t()} | {:error, Ecto.Changeset.t()}
  def update_srs(%UserWordProgress{} = progress, rating, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    result = SRS.review(progress, rating, now: now)

    attrs =
      result
      |> Map.take([
        :interval_days,
        :ease_factor,
        :reps,
        :lapses,
        :known_streak,
        :due_at,
        :last_reviewed_at,
        :status
      ])
      |> Map.put(:client_updated_at, nil)

    progress
    |> UserWordProgress.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Reviews a word for a user by rating (`:again`, `:hard`, `:good`, `:easy`).

  Creates a progress row if the user has not seen the word yet, then applies
  `update_srs/3`. Options: `:now`.
  """
  @spec review_word(integer(), integer(), SRS.rating() | String.t(), keyword()) ::
          {:ok, UserWordProgress.t()} | {:error, Ecto.Changeset.t()}
  def review_word(user_id, dictionary_entry_id, rating, opts \\ [])
      when is_integer(user_id) and is_integer(dictionary_entry_id) do
    with {:ok, progress} <- get_or_create_progress(user_id, dictionary_entry_id) do
      maybe_enqueue_definition_lookup(
        update_srs(progress, rating, opts),
        dictionary_entry_id,
        opts
      )
    end
  end

  ## Helpers

  defp get_or_create_progress(user_id, dictionary_entry_id) do
    case Repo.get_by(UserWordProgress,
           user_id: user_id,
           dictionary_entry_id: dictionary_entry_id
         ) do
      %UserWordProgress{} = progress ->
        {:ok, progress}

      nil ->
        %UserWordProgress{user_id: user_id, dictionary_entry_id: dictionary_entry_id}
        |> UserWordProgress.changeset(%{})
        |> ensure_exists(:user_id, User, user_id)
        |> ensure_exists(:dictionary_entry_id, DictionaryEntry, dictionary_entry_id)
        |> Repo.insert()
    end
  end

  # SQLite foreign key errors do not carry the constraint name, so referenced
  # rows are validated before insert/update to return changeset errors.
  defp ensure_exists(changeset, _field, _schema, _id) when not changeset.valid?, do: changeset

  defp ensure_exists(changeset, field, schema, id) do
    if is_nil(id) or is_nil(Repo.get(schema, id)) do
      Ecto.Changeset.add_error(changeset, field, "does not exist")
    else
      changeset
    end
  end

  defp put_reference_sentence(changeset, opts) do
    reference_sentence_id =
      Keyword.get(opts, :reference_sentence_id) || Keyword.get(opts, :sentence_id) ||
        Keyword.get(opts, :source_sentence_id)

    cond do
      reference_sentence_id in [nil, ""] ->
        changeset

      is_integer(reference_sentence_id) ->
        if Repo.get(Sentence, reference_sentence_id) do
          Ecto.Changeset.put_change(changeset, :reference_sentence_id, reference_sentence_id)
        else
          Ecto.Changeset.add_error(changeset, :reference_sentence_id, "does not exist")
        end

      true ->
        Ecto.Changeset.add_error(changeset, :reference_sentence_id, "is invalid")
    end
  end

  defp resolve_import_category(user_id, opts) do
    name = opts[:category_name] || opts[:category]
    name = if is_binary(name), do: String.trim(name), else: nil

    cond do
      is_binary(name) and name != "" ->
        get_or_create_category(user_id, name)

      true ->
        resolve_category_id(user_id, Keyword.get(opts, :category_id))
    end
  end

  defp resolve_category_id(_user_id, id) when id in [nil, ""], do: {:ok, nil}

  defp resolve_category_id(user_id, id) when is_integer(id) do
    case get_category(user_id, id) do
      %Category{} = category -> {:ok, category}
      nil -> {:error, :invalid_category}
    end
  end

  defp resolve_category_id(user_id, id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {parsed, ""} -> resolve_category_id(user_id, parsed)
      _ -> {:error, :invalid_category}
    end
  end

  defp resolve_category_id(_user_id, _id), do: {:error, :invalid_category}

  defp parse_import_tokens(input) when is_binary(input) do
    input
    |> String.split(~r/[,，、\r\n]+/u)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp parse_import_tokens(input) when is_list(input) do
    input
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp parse_import_tokens(_input), do: []

  defp validate_import_presence([]), do: {:error, :empty}
  defp validate_import_presence(_tokens), do: :ok

  defp validate_import_status(status) do
    if status in UserWordProgress.statuses(), do: :ok, else: {:error, :invalid_status}
  end

  defp truthy_import_flag(value) when value in [true, "true", "on", "1", 1], do: true
  defp truthy_import_flag(_value), do: false

  defp validate_import_count(tokens) do
    if length(tokens) > @max_import_words, do: {:error, :too_many}, else: :ok
  end

  defp import_single_word(user_id, token, category, status, fill_category_first, language) do
    if valid_import_token?(token, language) do
      with {:ok, entry, created_entry?} <- find_or_create_import_entry(token, language) do
        case Repo.get_by(UserWordProgress,
               user_id: user_id,
               dictionary_entry_id: entry.id
             ) do
          %UserWordProgress{status: existing_status} = progress when existing_status != "new" ->
            if fill_category_first and category != nil and progress.category_id != category.id do
              with {:ok, _progress} <- set_progress_category(progress, category) do
                {:ok, false, entry.id, true}
              end
            else
              {:duplicate, token}
            end

          progress ->
            with {:ok, progress} <- import_progress(user_id, entry.id, status, progress),
                 {:ok, _progress} <- set_progress_category(progress, category) do
              {:ok, created_entry?, entry.id, false}
            end
        end
      end
    else
      {:error, :invalid_token}
    end
  end

  defp valid_import_token?(token, language) do
    regex = if language == "ru", do: ~r/\p{Cyrillic}/u, else: ~r/\p{Han}/u

    String.length(token) in 1..@max_import_token_length and Regex.match?(regex, token)
  end

  defp find_or_create_import_entry(token, language) do
    case get_dictionary_entry_by_simplified(token, nil, language: language) do
      %DictionaryEntry{} = entry ->
        {:ok, entry, false}

      nil ->
        case get_or_create_dictionary_entry(%{
               simplified: token,
               pinyin: "",
               language_code: language
             }) do
          {:ok, entry} -> {:ok, entry, true}
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  defp import_progress(user_id, dictionary_entry_id, status, existing_progress) do
    case existing_progress do
      nil ->
        mark_word(user_id, dictionary_entry_id, status, enqueue_lookup: false)

      %UserWordProgress{status: "new"} ->
        mark_word(user_id, dictionary_entry_id, status, enqueue_lookup: false)

      %UserWordProgress{} = progress ->
        {:ok, progress}
    end
  end

  defp maybe_enqueue_definition_lookup({:ok, _progress} = result, dictionary_entry_id, opts) do
    if Keyword.get(opts, :enqueue_lookup, true) do
      _ = WordLookup.enqueue_if_missing(dictionary_entry_id)
    end

    result
  end

  defp maybe_enqueue_definition_lookup(result, _dictionary_entry_id, _opts), do: result

  defp set_progress_category(progress, nil), do: {:ok, progress}

  defp set_progress_category(%UserWordProgress{} = progress, %Category{id: category_id}) do
    progress
    |> Ecto.Changeset.change(category_id: category_id, client_updated_at: nil)
    |> Repo.update()
  end

  defp filter_dictionary_language(query, language) when language in [nil, :all], do: query

  defp filter_dictionary_language(query, language),
    do: where(query, [d], d.language_code == ^language)

  defp filter_hsk_level(query, nil), do: query

  defp filter_hsk_level(query, level) when is_integer(level),
    do: where(query, [d], d.hsk_level == ^level)

  defp filter_hsk_level(query, level) when is_binary(level) do
    case Integer.parse(level) do
      {parsed, ""} -> where(query, [d], d.hsk_level == ^parsed)
      _ -> where(query, false)
    end
  end

  defp apply_limit_offset(query, opts) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)

    query
    |> maybe_limit(limit)
    |> then(fn q -> if offset > 0, do: offset(q, ^offset), else: q end)
  end

  defp maybe_limit(query, nil), do: query
  defp maybe_limit(query, limit) when is_integer(limit) and limit >= 0, do: limit(query, ^limit)

  defp filter_progress_language(query, language) when language in [nil, :all], do: query

  defp filter_progress_language(query, language) do
    query
    |> join(:inner, [p], d in assoc(p, :dictionary_entry))
    |> where([p, d], d.language_code == ^language)
  end

  defp filter_due_language(query, language) when language in [nil, :all], do: query

  defp filter_due_language(query, language) do
    query
    |> join(:inner, [p], d in assoc(p, :dictionary_entry))
    |> where([p, d], d.language_code == ^language)
  end

  defp filter_due_category(query, category) when category in [nil, :all, "all"], do: query

  defp filter_due_category(query, category) when category in [:uncategorized, "uncategorized"] do
    where(query, [p], is_nil(p.category_id))
  end

  defp filter_due_category(query, category) when is_integer(category) do
    where(query, [p], p.category_id == ^category)
  end

  defp filter_due_category(query, category) when is_binary(category) do
    case Integer.parse(String.trim(category)) do
      {id, ""} -> where(query, [p], p.category_id == ^id)
      _ -> where(query, false)
    end
  end

  defp filter_due_category(query, _category), do: where(query, false)

  defp filter_due_hsk_level(query, nil), do: query

  defp filter_due_hsk_level(query, level) when is_integer(level) do
    query
    |> join(:inner, [p], d in assoc(p, :dictionary_entry))
    |> where([p, d], d.hsk_level == ^level)
  end

  defp filter_due_hsk_level(query, _level), do: where(query, false)

  defp filter_status(query, nil), do: where(query, [p], p.status != "new")
  defp filter_status(query, :all), do: query

  defp filter_status(query, statuses) when is_list(statuses) do
    normalized = Enum.map(statuses, &normalize_status/1)
    where(query, [p], p.status in ^normalized)
  end

  defp filter_status(query, status), do: where(query, [p], p.status == ^normalize_status(status))

  defp normalize_status(status) when is_atom(status), do: Atom.to_string(status)
  defp normalize_status(status) when is_binary(status), do: status
  defp normalize_status(status), do: status

  defp escape_like(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp unique_error?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn {_field, {_message, opts}} ->
      Keyword.get(opts, :constraint) == :unique
    end)
  end

  defp attr(attrs, key) when is_map(attrs) do
    case Map.fetch(attrs, key) do
      {:ok, value} -> value
      :error -> Map.get(attrs, Atom.to_string(key))
    end
  end
end
