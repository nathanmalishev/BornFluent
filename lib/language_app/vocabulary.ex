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
    DictionaryEntry,
    SRS,
    Tag,
    TagTombstone,
    UserWordProgress,
    WordTag
  }

  @type progress_status :: String.t()

  @max_import_words 500
  @max_import_token_length 16

  ## Tags

  @doc "Lists a user's vocabulary tags, ordered by name."
  @spec list_tags(integer()) :: [Tag.t()]
  def list_tags(user_id) when is_integer(user_id) do
    Repo.all(
      from t in Tag,
        where: t.user_id == ^user_id,
        order_by: [asc: t.name, asc: t.id]
    )
  end

  @doc "Gets a tag owned by the user, or nil."
  @spec get_tag(integer(), integer() | term()) :: Tag.t() | nil
  def get_tag(user_id, tag_id) when is_integer(user_id) and is_integer(tag_id) do
    Repo.get_by(Tag, id: tag_id, user_id: user_id)
  end

  def get_tag(_user_id, _tag_id), do: nil

  @doc "Creates a tag for a user. Returns `{:ok, tag}` or `{:error, changeset}`."
  @spec create_tag(integer(), String.t()) :: {:ok, Tag.t()} | {:error, Ecto.Changeset.t()}
  def create_tag(user_id, name) when is_integer(user_id) do
    result =
      %Tag{user_id: user_id}
      |> Tag.changeset(%{name: name})
      |> Repo.insert()

    case result do
      {:ok, _tag} ->
        _ = SyncRevision.bump(user_id)
        result

      other ->
        other
    end
  end

  @doc "Returns a changeset for a tag."
  @spec change_tag(Tag.t(), map()) :: Ecto.Changeset.t()
  def change_tag(%Tag{} = tag, attrs \\ %{}) do
    Tag.changeset(tag, attrs)
  end

  @doc """
  Updates a tag owned by the user (currently only its name).

  Returns `{:ok, tag}`, `{:error, changeset}` for invalid/duplicate names,
  or `{:error, :not_found}` when the tag does not exist or belongs to
  another user.
  """
  @spec update_tag(integer(), integer() | term(), map()) ::
          {:ok, Tag.t()} | {:error, Ecto.Changeset.t()} | {:error, :not_found}
  def update_tag(user_id, tag_id, attrs) when is_integer(user_id) do
    Repo.transaction(fn ->
      case get_tag(user_id, tag_id) do
        nil ->
          Repo.rollback(:not_found)

        %Tag{} = tag ->
          old_name = tag.name

          case tag |> Tag.changeset(attrs) |> Repo.update() do
            {:ok, updated} ->
              if updated.name != old_name do
                _ = put_tag_tombstone(user_id, old_name, updated.id, DateTime.utc_now())
              end

              _ = SyncRevision.bump(user_id)
              updated

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
      end
    end)
    |> case do
      {:ok, tag} -> {:ok, tag}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes a tag owned by the user.

  Join rows referencing the tag are removed by the database; the words keep
  their remaining tags (or become untagged). Returns `{:ok, tag}` or
  `{:error, :not_found}` when the tag does not exist or belongs to another
  user.
  """
  @spec delete_tag(integer(), integer() | term()) :: {:ok, Tag.t()} | {:error, :not_found}
  def delete_tag(user_id, tag_id) when is_integer(user_id) do
    Repo.transaction(fn ->
      case get_tag(user_id, tag_id) do
        nil ->
          Repo.rollback(:not_found)

        %Tag{} = tag ->
          # Persist the pre-delete timestamp floor before removing the row so a
          # GET /sync after deletion cannot return a lower revision.
          _ = SyncRevision.current(user_id)
          _ = put_tag_tombstone(user_id, tag.name, nil, DateTime.utc_now())

          case Repo.delete(tag) do
            {:ok, deleted} ->
              _ = SyncRevision.bump(user_id)
              deleted

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
      end
    end)
    |> case do
      {:ok, tag} -> {:ok, tag}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Resolves the historical reconciliation mapping for a tag `name` at the
  mobile snapshot timestamp. Returns the earliest tombstone at or after the
  snapshot (so reused names keep their historical identity mapping), or nil
  when the snapshot is newer than all tombstones and may create/reuse the name.
  """
  @spec resolve_tag_tombstone(integer(), String.t(), DateTime.t() | nil) :: TagTombstone.t() | nil
  def resolve_tag_tombstone(user_id, name, snapshot_at)
      when is_integer(user_id) and is_binary(name) do
    query =
      from t in TagTombstone,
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

  def resolve_tag_tombstone(_user_id, _name, _snapshot_at), do: nil

  @doc false
  def put_tag_tombstone(user_id, name, replacement_tag_id, %DateTime{} = changed_at) do
    %TagTombstone{user_id: user_id}
    |> TagTombstone.changeset(%{
      name: String.trim(name),
      replacement_tag_id: replacement_tag_id,
      changed_at: changed_at
    })
    |> Repo.insert!()

    :ok
  end

  @doc """
  Finds an existing tag by trimmed name for the user, or creates it.

  Returns `{:ok, tag}` or `{:error, changeset}`.
  """
  @spec get_or_create_tag(integer(), String.t()) :: {:ok, Tag.t()} | {:error, Ecto.Changeset.t()}
  def get_or_create_tag(user_id, name) when is_integer(user_id) do
    trimmed = name |> to_string() |> String.trim()

    case Repo.get_by(Tag, user_id: user_id, name: trimmed) do
      %Tag{} = tag ->
        {:ok, tag}

      nil ->
        case create_tag(user_id, trimmed) do
          {:ok, tag} ->
            {:ok, tag}

          {:error, changeset} ->
            if unique_error?(changeset) do
              case Repo.get_by(Tag, user_id: user_id, name: trimmed) do
                %Tag{} = tag -> {:ok, tag}
                nil -> {:error, changeset}
              end
            else
              {:error, changeset}
            end
        end
    end
  end

  ## Word tags

  @doc """
  Replaces the tags on a user's saved word.

  Options:

    * `:touch_progress` - update the progress row timestamp / clear
      `client_updated_at` (default `true`)
    * `:bump_revision` - bump the user's mobile sync revision (default `true`)
  """
  @spec set_word_tags(integer(), integer(), [integer() | String.t()], keyword()) ::
          {:ok, UserWordProgress.t()} | {:error, :not_found | :invalid_tag}
  def set_word_tags(user_id, dictionary_entry_id, tag_ids, opts \\ [])
      when is_integer(user_id) and is_integer(dictionary_entry_id) do
    touch_progress? = Keyword.get(opts, :touch_progress, true)
    bump_revision? = Keyword.get(opts, :bump_revision, true)

    case parse_tag_ids(tag_ids) do
      :error ->
        {:error, :invalid_tag}

      {:ok, ids} ->
        result =
          Repo.transaction(fn ->
            case Repo.get_by(UserWordProgress,
                   user_id: user_id,
                   dictionary_entry_id: dictionary_entry_id
                 ) do
              nil ->
                Repo.rollback(:not_found)

              %UserWordProgress{} = progress ->
                tags = load_owned_tags!(user_id, ids)

                Repo.delete_all(
                  from wt in WordTag, where: wt.user_word_progress_id == ^progress.id
                )

                Enum.each(tags, fn tag ->
                  %WordTag{user_word_progress_id: progress.id, tag_id: tag.id}
                  |> WordTag.changeset(%{})
                  |> Repo.insert!()
                end)

                if touch_progress?, do: touch_progress(progress.id)
                if bump_revision?, do: SyncRevision.bump(user_id)

                get_user_progress(user_id, dictionary_entry_id)
            end
          end)

        case result do
          {:ok, progress} -> {:ok, progress}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc "Attaches a tag to a saved word (idempotent)."
  @spec add_word_tag(integer(), integer(), integer() | term()) ::
          {:ok, UserWordProgress.t()} | {:error, :not_found | :invalid_tag}
  def add_word_tag(user_id, dictionary_entry_id, tag_id) do
    update_word_tag_state(user_id, dictionary_entry_id, tag_id, :add)
  end

  @doc "Removes a tag from a saved word (idempotent)."
  @spec remove_word_tag(integer(), integer(), integer() | term()) ::
          {:ok, UserWordProgress.t()} | {:error, :not_found | :invalid_tag}
  def remove_word_tag(user_id, dictionary_entry_id, tag_id) do
    update_word_tag_state(user_id, dictionary_entry_id, tag_id, :remove)
  end

  @doc "Toggles a tag on a saved word."
  @spec toggle_word_tag(integer(), integer(), integer() | term()) ::
          {:ok, UserWordProgress.t()} | {:error, :not_found | :invalid_tag}
  def toggle_word_tag(user_id, dictionary_entry_id, tag_id) do
    update_word_tag_state(user_id, dictionary_entry_id, tag_id, :toggle)
  end

  @doc "Returns true when a word progress struct matches a tag scope."
  @spec matches_tags?(UserWordProgress.t() | map(), term()) :: boolean()
  def matches_tags?(_progress, nil), do: true
  def matches_tags?(_progress, :all), do: true
  def matches_tags?(_progress, :none), do: false

  def matches_tags?(progress, :untagged) do
    progress_tag_ids(progress) == []
  end

  def matches_tags?(_progress, {:tags, [], _match}), do: true

  def matches_tags?(progress, {:tags, tag_ids, :all}) do
    ids = progress_tag_ids(progress)
    Enum.all?(tag_ids, &(&1 in ids))
  end

  def matches_tags?(progress, {:tags, tag_ids, _match}) do
    ids = progress_tag_ids(progress)
    Enum.any?(tag_ids, &(&1 in ids))
  end

  @doc "Builds the normalized tag scope used by filters and queries."
  @spec tag_scope(integer(), term(), term()) ::
          :all | :untagged | :none | {:tags, [integer()], :any | :all}
  def tag_scope(_user_id, tags, tag_match \\ :any) do
    cond do
      tags in [:untagged, "untagged"] ->
        :untagged

      tags in [nil, [], "", :all, "all"] ->
        :all

      true ->
        case normalize_scope_tag_ids(tags) do
          {:ok, []} -> :all
          {:ok, ids} -> {:tags, ids, normalize_tag_match(tag_match)}
          :error -> :none
        end
    end
  end

  defp normalize_scope_tag_ids(tags) when is_binary(tags) do
    tags
    |> String.split(~r/[,，]+/u, trim: true)
    |> normalize_scope_tag_ids()
  end

  defp normalize_scope_tag_ids(tags) when is_list(tags), do: parse_tag_ids(tags)
  defp normalize_scope_tag_ids(tag), do: parse_tag_ids([tag])

  defp update_word_tag_state(user_id, dictionary_entry_id, tag_id, action)
       when is_integer(user_id) and is_integer(dictionary_entry_id) do
    result =
      Repo.transaction(fn ->
        case Repo.get_by(UserWordProgress,
               user_id: user_id,
               dictionary_entry_id: dictionary_entry_id
             ) do
          nil ->
            Repo.rollback(:not_found)

          %UserWordProgress{} = progress ->
            case get_tag(user_id, tag_id) do
              nil ->
                Repo.rollback(:invalid_tag)

              %Tag{} = tag ->
                existing =
                  Repo.get_by(WordTag,
                    user_word_progress_id: progress.id,
                    tag_id: tag.id
                  )

                should_insert? =
                  case {action, existing} do
                    {:add, nil} -> true
                    {:remove, nil} -> false
                    {:remove, _} -> false
                    {:toggle, nil} -> true
                    {:toggle, _} -> false
                    {:add, _} -> false
                  end

                case {should_insert?, existing} do
                  {true, nil} ->
                    %WordTag{user_word_progress_id: progress.id, tag_id: tag.id}
                    |> WordTag.changeset(%{})
                    |> Repo.insert!()

                  {false, %WordTag{} = word_tag} when action != :add ->
                    Repo.delete!(word_tag)

                  _ ->
                    :ok
                end

                touch_progress(progress.id)
                SyncRevision.bump(user_id)
                get_user_progress(user_id, dictionary_entry_id)
            end
        end
      end)

    case result do
      {:ok, progress} -> {:ok, progress}
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_owned_tags!(user_id, ids) do
    tags = Repo.all(from t in Tag, where: t.user_id == ^user_id and t.id in ^ids)

    if length(tags) == length(ids) do
      tags
    else
      Repo.rollback(:invalid_tag)
    end
  end

  defp touch_progress(progress_id) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(p in UserWordProgress, where: p.id == ^progress_id),
      set: [updated_at: now, client_updated_at: nil]
    )
  end

  defp parse_tag_ids(ids) when is_list(ids) do
    parsed = Enum.map(ids, &parse_tag_id/1)

    if Enum.any?(parsed, &is_nil/1) do
      :error
    else
      {:ok, Enum.uniq(parsed)}
    end
  end

  defp parse_tag_ids(id), do: parse_tag_ids([id])

  defp parse_tag_id(id) when is_integer(id) and id > 0, do: id

  defp parse_tag_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_tag_id(_id), do: nil

  defp normalize_tag_match(value) when value in [:all, "all"], do: :all
  defp normalize_tag_match(_value), do: :any

  defp progress_tag_ids(%{tags: tags}) when is_list(tags), do: Enum.map(tags, & &1.id)
  defp progress_tag_ids(_progress), do: []

  @doc """
  Mass-imports words into a user's vocabulary.

  `input` is a comma-separated string (ASCII or full-width commas, `、`, or
  newlines) or a list of words. Whitespace is trimmed and duplicates within the
  input are ignored. Each word is matched to an existing dictionary entry by
  simplified form, or a new entry is created when none exists.

  Words already in the user's vocabulary (any status other than `"new"`) are
  skipped and reported in `:duplicates` so a user never gets repeated words.
  New words are saved with the given `:status`; an existing `"new"` progress row
  is promoted to the requested status. Every newly imported word is attached to
  the resolved tags (zero or more).

  With `:add_to_existing` enabled, words already in the user's vocabulary are
  also given any missing resolved tags (their status and scheduling are left
  untouched) and reported in `:updated` instead of being skipped as duplicates.
  If they already carry all the target tags they are still duplicates.

  Options:

    * `:tag_ids` - existing tag ids owned by the user (list or single id)
    * `:tag_names` - tag name(s) to find or create; accepts a comma/newline
      separated string or a list of names
    * `:status` - status for newly saved words: `"saved"`, `"learning"`
      (default), or `"known"`
    * `:add_to_existing` - when `true`, attach missing tags to already-saved
      words instead of treating them as duplicates (default `false`)

  Returns `{:ok, report}` where the report contains `:imported` (newly added
  to the user's vocabulary), `:updated` (existing words that received tags),
  `:created_entries`, `:invalid` (skipped tokens), `:duplicates` (tokens
  already in the user's vocabulary), `:tags` (resolved tag structs),
  `:imported_entry_ids` (newly matched/created dictionary entry ids only), and
  `:entry_ids` (all matched/created/updated dictionary entry ids).
  """
  @spec import_words(integer(), String.t() | [String.t()], keyword()) ::
          {:ok, map()} | {:error, term()}
  def import_words(user_id, input, opts \\ []) when is_integer(user_id) do
    status = normalize_status(Keyword.get(opts, :status, "learning"))
    add_to_existing = truthy_import_flag(Keyword.get(opts, :add_to_existing, false))
    language = LanguageApp.Languages.code_or_default(Keyword.get(opts, :language, "zh"))

    with {:ok, tags} <- resolve_import_tags(user_id, opts),
         :ok <- validate_import_status(status),
         tokens = parse_import_tokens(input),
         :ok <- validate_import_count(tokens),
         :ok <- validate_import_presence(tokens) do
      case Repo.transaction(fn ->
             Enum.reduce(
               tokens,
               %{
                 imported: 0,
                 updated: 0,
                 created_entries: 0,
                 invalid: [],
                 duplicates: [],
                 tags: tags,
                 imported_entry_ids: [],
                 entry_ids: []
               },
               fn token, report ->
                 case import_single_word(
                        user_id,
                        token,
                        tags,
                        status,
                        add_to_existing,
                        language
                      ) do
                   {:ok, _created_entry?, entry_id, :updated} ->
                     %{
                       report
                       | updated: report.updated + 1,
                         entry_ids: report.entry_ids ++ [entry_id]
                     }

                   {:ok, created_entry?, entry_id, :imported} ->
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

          if report.imported + report.updated > 0 do
            _ = SyncRevision.bump(user_id)
          end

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
  Lists all word-progress rows for a user (with dictionary entries and tags
  preloaded), most recently updated first.
  """
  @spec get_user_progress(integer()) :: [UserWordProgress.t()]
  def get_user_progress(user_id) when is_integer(user_id) do
    Repo.all(
      from p in UserWordProgress,
        where: p.user_id == ^user_id,
        order_by: [desc: p.updated_at, desc: p.id],
        preload: [:dictionary_entry, :tags]
    )
  end

  @doc """
  Gets a single user word-progress row (with dictionary entry and tags
  preloaded), or nil.
  """
  @spec get_user_progress(integer(), integer()) :: UserWordProgress.t() | nil
  def get_user_progress(user_id, dictionary_entry_id)
      when is_integer(user_id) and is_integer(dictionary_entry_id) do
    Repo.one(
      from p in UserWordProgress,
        where: p.user_id == ^user_id and p.dictionary_entry_id == ^dictionary_entry_id,
        preload: [:dictionary_entry, :tags, :reference_sentence]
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
    |> preload([:dictionary_entry, :tags, :reference_sentence])
    |> Repo.all()
  end

  @default_saved_words_page_size 50
  @max_saved_words_page_size 100

  @doc "Default page size for `list_saved_words_page/2`."
  @spec default_saved_words_page_size() :: pos_integer()
  def default_saved_words_page_size, do: @default_saved_words_page_size

  @doc """
  Paginated, database-filtered variant of `list_saved_words/2` for the
  vocabulary screen.

  Large vocabularies must never be loaded and rendered in one LiveView payload
  (a single user can easily have thousands of saved words, which spikes memory
  on small production Machines). This bounds the query and the rendered set to
  one page while keeping filters (`:status`, `:query`, `:tags`) accurate.

  Options:

    * `:status` - `:all` (default) or a status string/atom
    * `:language` - language code filter (nil/:all for every language)
    * `:query` - Unicode case-insensitive (e.g. Cyrillic/Spanish-aware)
      search across simplified, traditional, pinyin, and definitions
    * `:tags` - `:all`, `:untagged`, or a list of tag ids
    * `:tag_match` - `:any` (default) or `:all`
    * `:page` - 1-based page number; clamped to the last page (default 1)
    * `:page_size` - rows per page (default #{@default_saved_words_page_size},
      capped at #{@max_saved_words_page_size})

  Returns `%{words: [UserWordProgress.t()], total: integer(), page: integer(),
  page_size: integer(), total_pages: integer()}`. `total_pages` is `0` when
  there are no matching words and `page` is then `1`.
  """
  @spec list_saved_words_page(integer(), keyword()) :: %{
          words: [UserWordProgress.t()],
          total: non_neg_integer(),
          page: pos_integer(),
          page_size: pos_integer(),
          total_pages: non_neg_integer()
        }
  def list_saved_words_page(user_id, opts \\ []) when is_integer(user_id) do
    page_size = normalize_page_size(Keyword.get(opts, :page_size))
    requested_page = normalize_page(Keyword.get(opts, :page))
    search = normalize_search_query(Keyword.get(opts, :query))
    language = opts[:language]
    scope = tag_scope(user_id, opts[:tags], opts[:tag_match])

    base =
      UserWordProgress
      |> where([p], p.user_id == ^user_id)
      |> filter_status(Keyword.get(opts, :status, :all))
      |> filter_tags(scope)

    if search do
      list_saved_words_search(base, language, search, page_size, requested_page)
    else
      base = filter_saved_search(base, language)
      total = Repo.aggregate(base, :count, :id)
      total_pages = saved_words_total_pages(total, page_size)
      page = clamp_saved_words_page(requested_page, total_pages)

      words =
        base
        |> order_by([p], desc: p.updated_at, desc: p.id)
        |> limit(^page_size)
        |> offset(^((page - 1) * page_size))
        |> preload([:dictionary_entry, :tags])
        |> Repo.all()

      %{
        words: words,
        total: total,
        page: page,
        page_size: page_size,
        total_pages: total_pages
      }
    end
  end

  # SQLite's `lower()` only folds ASCII, so non-ASCII searches (Cyrillic,
  # Spanish diacritics, etc.) would miss case variants. Scan only lightweight
  # columns/maps (no preloads) for the user's matching rows, filter with
  # Unicode-aware `String.downcase/1` in Elixir, then load just the page rows
  # with their associations.
  defp list_saved_words_search(base, language, search, page_size, requested_page) do
    matching_ids =
      base
      |> saved_search_matching_rows(language, search)
      |> Enum.map(& &1.id)

    total = length(matching_ids)
    total_pages = saved_words_total_pages(total, page_size)
    page = clamp_saved_words_page(requested_page, total_pages)

    page_ids =
      matching_ids
      |> Enum.slice((page - 1) * page_size, page_size)

    words_by_id =
      UserWordProgress
      |> where([p], p.id in ^page_ids)
      |> preload([:dictionary_entry, :tags])
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    words = Enum.map(page_ids, &Map.fetch!(words_by_id, &1))

    %{
      words: words,
      total: total,
      page: page,
      page_size: page_size,
      total_pages: total_pages
    }
  end

  defp saved_search_matching_rows(base, language, search) do
    needle = String.downcase(search)

    base
    |> join_saved_dictionary()
    |> filter_saved_language(language)
    |> order_by([p], desc: p.updated_at, desc: p.id)
    |> select([p, d], %{
      id: p.id,
      dictionary_entry_id: d.id,
      simplified: d.simplified,
      traditional: d.traditional,
      pinyin: d.pinyin,
      definitions: d.definitions
    })
    |> Repo.all()
    |> Enum.filter(&saved_word_matches?(&1, needle))
  end

  @doc """
  Returns the 1-based page number where the user's saved word for `entry_id`
  appears under the same filters, search, and ordering as
  `list_saved_words_page/2`, or `nil` when the word is not saved or no longer
  matches the active filters.
  """
  @spec saved_word_page_for_entry(integer(), integer(), keyword()) :: pos_integer() | nil
  def saved_word_page_for_entry(user_id, entry_id, opts \\ [])
      when is_integer(user_id) and is_integer(entry_id) do
    page_size = normalize_page_size(Keyword.get(opts, :page_size))
    search = normalize_search_query(Keyword.get(opts, :query))
    language = opts[:language]
    scope = tag_scope(user_id, opts[:tags], opts[:tag_match])

    base =
      UserWordProgress
      |> where([p], p.user_id == ^user_id)
      |> filter_status(Keyword.get(opts, :status, :all))
      |> filter_tags(scope)

    if search do
      base
      |> saved_search_matching_rows(language, search)
      |> Enum.find_index(&(&1.dictionary_entry_id == entry_id))
      |> case do
        nil -> nil
        index -> div(index, page_size) + 1
      end
    else
      filtered = filter_saved_search(base, language)

      case Repo.one(
             from p in filtered,
               where: p.dictionary_entry_id == ^entry_id,
               select: %{id: p.id, updated_at: p.updated_at}
           ) do
        nil ->
          nil

        target ->
          ahead =
            Repo.aggregate(
              from(p in filtered,
                where:
                  p.updated_at > ^target.updated_at or
                    (p.updated_at == ^target.updated_at and p.id > ^target.id)
              ),
              :count,
              :id
            )

          div(ahead, page_size) + 1
      end
    end
  end

  defp saved_words_total_pages(0, _page_size), do: 0

  defp saved_words_total_pages(total, page_size),
    do: div(total + page_size - 1, page_size)

  defp clamp_saved_words_page(_requested_page, 0), do: 1

  defp clamp_saved_words_page(requested_page, total_pages) when requested_page > total_pages,
    do: total_pages

  defp clamp_saved_words_page(requested_page, _total_pages), do: requested_page

  defp saved_word_matches?(row, needle) do
    haystack =
      [
        row.simplified,
        row.traditional,
        row.pinyin,
        saved_word_definitions_text(row.definitions, 10)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")
      |> String.downcase()

    String.contains?(haystack, needle)
  end

  # Mirrors `VocabComponents.format_definitions/2` for string and structured
  # map senses so search matches what the vocabulary card displays.
  defp saved_word_definitions_text(definitions, limit) when is_list(definitions) do
    definitions
    |> Enum.map(&saved_word_definition_text/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.take(limit)
    |> case do
      [] -> "No definition yet"
      parts -> Enum.join(parts, " · ")
    end
  end

  defp saved_word_definitions_text(%{} = definition, limit),
    do: saved_word_definitions_text([definition], limit)

  defp saved_word_definitions_text(_definitions, _limit), do: "No definition yet"

  defp saved_word_definition_text(text) when is_binary(text), do: String.trim(text)

  defp saved_word_definition_text(%{} = sense) do
    pos = Map.get(sense, "pos") || Map.get(sense, :pos)
    en = Map.get(sense, "en") || Map.get(sense, :en)

    text =
      cond do
        is_binary(en) -> String.trim(en)
        is_list(en) -> en |> Enum.filter(&is_binary/1) |> Enum.join("; ")
        true -> ""
      end

    cond do
      text == "" -> ""
      is_binary(pos) and pos != "" -> "#{pos}. #{text}"
      true -> text
    end
  end

  defp saved_word_definition_text(_other), do: ""

  @doc """
  Aggregate counts for the vocabulary screen: per-status totals, per-tag
  counts, and the untagged count. Computed in SQL so the screen never loads
  every saved row just to render its counters.
  """
  @spec saved_word_stats(integer(), keyword()) :: %{
          counts: %{
            all: non_neg_integer(),
            needs_practice: non_neg_integer(),
            learning: non_neg_integer(),
            known: non_neg_integer()
          },
          tag_counts: %{integer() => non_neg_integer()},
          untagged_count: non_neg_integer()
        }
  def saved_word_stats(user_id, opts \\ []) when is_integer(user_id) do
    language = opts[:language]

    base =
      UserWordProgress
      |> where([p], p.user_id == ^user_id)
      |> filter_progress_language(language)

    by_status =
      base
      |> group_by([p], p.status)
      |> select([p], {p.status, count(p.id)})
      |> Repo.all()
      |> Map.new()

    all = by_status |> Map.values() |> Enum.sum()

    tag_counts_query =
      from wt in WordTag,
        join: p in UserWordProgress,
        on: p.id == wt.user_word_progress_id,
        where: p.user_id == ^user_id,
        group_by: wt.tag_id,
        select: {wt.tag_id, count(wt.id)}

    tag_counts_query =
      if language in [nil, :all] do
        tag_counts_query
      else
        tag_counts_query
        |> join(:inner, [wt, p], d in assoc(p, :dictionary_entry))
        |> where([wt, p, d], d.language_code == ^language)
      end

    tag_counts = tag_counts_query |> Repo.all() |> Map.new()

    untagged_count =
      base
      |> where(
        [p],
        p.id not in subquery(from wt in WordTag, select: wt.user_word_progress_id)
      )
      |> Repo.aggregate(:count, :id)

    %{
      counts: %{
        all: all,
        needs_practice: Map.get(by_status, "needs_practice", 0),
        learning: Map.get(by_status, "learning", 0),
        known: Map.get(by_status, "known", 0)
      },
      tag_counts: tag_counts,
      untagged_count: untagged_count
    }
  end

  @doc """
  Returns word-progress rows due for review at or before `now` (defaults to the
  current UTC time), ordered by `due_at` ascending, with dictionary entries and
  tags preloaded.

  Only rows with status `"learning"` or `"needs_practice"` are included.
  Options: `:now`, `:limit`, `:tags` (`:untagged`, a tag id list, or empty for
  all — the `:limit` applies after tag filtering), `:tag_match` (`:any` default
  or `:all`), and `:hsk_level` (integer 1..9 to filter by the word's HSK level).
  """
  @spec due_words(integer(), keyword()) :: [UserWordProgress.t()]
  def due_words(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    scope = tag_scope(user_id, opts[:tags], opts[:tag_match])

    UserWordProgress
    |> where(
      [p],
      p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
        not is_nil(p.due_at) and p.due_at <= ^now
    )
    |> filter_due_language(opts[:language])
    |> filter_tags(scope)
    |> filter_due_hsk_level(opts[:hsk_level])
    |> order_by([p], asc: p.due_at, asc: p.id)
    |> maybe_limit(opts[:limit])
    |> preload([:dictionary_entry, :tags, :reference_sentence])
    |> Repo.all()
  end

  @doc "Counts due words for a user. Accepts the same options as `due_words/2`."
  @spec count_due_words(integer(), keyword()) :: non_neg_integer()
  def count_due_words(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    scope = tag_scope(user_id, opts[:tags], opts[:tag_match])

    UserWordProgress
    |> where(
      [p],
      p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
        not is_nil(p.due_at) and p.due_at <= ^now
    )
    |> filter_due_language(opts[:language])
    |> filter_tags(scope)
    |> filter_due_hsk_level(opts[:hsk_level])
    |> select([p], count(p.id))
    |> Repo.one()
  end

  @doc """
  Returns due-word counts grouped for the review tag picker.

  Returns `%{all: total, untagged: n, tags: %{tag_id => n}}` using the same due
  predicate as `due_words/2`. A word with multiple tags contributes to each
  tag's count; `all` counts distinct words. Accepts `:now`, `:language`, and
  `:hsk_level` (to count only words at that HSK level).
  """
  @spec due_tag_counts(integer(), keyword()) :: %{
          all: non_neg_integer(),
          untagged: non_neg_integer(),
          tags: %{integer() => non_neg_integer()}
        }
  def due_tag_counts(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    base =
      from p in UserWordProgress,
        as: :progress,
        where:
          p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
            not is_nil(p.due_at) and p.due_at <= ^now

    language = opts[:language]
    hsk_level = opts[:hsk_level]

    base =
      if language not in [nil, :all] or is_integer(hsk_level) do
        from [progress: p] in base, join: d in assoc(p, :dictionary_entry), as: :entry
      else
        base
      end

    base =
      case language do
        lang when lang in [nil, :all] -> base
        lang -> where(base, [entry: d], d.language_code == ^lang)
      end

    base =
      if is_integer(hsk_level) do
        where(base, [entry: d], d.hsk_level == ^hsk_level)
      else
        base
      end

    all = base |> select([progress: p], count(p.id)) |> Repo.one()

    untagged =
      base
      |> where(
        [progress: p],
        p.id not in subquery(from wt in WordTag, select: wt.user_word_progress_id)
      )
      |> select([progress: p], count(p.id))
      |> Repo.one()

    tag_rows =
      base
      |> join(:inner, [progress: p], wt in WordTag,
        on: wt.user_word_progress_id == p.id,
        as: :word_tag
      )
      |> group_by([word_tag: wt], wt.tag_id)
      |> select([word_tag: wt, progress: p], {wt.tag_id, count(p.id)})
      |> Repo.all()

    tags =
      for {tag_id, count} <- tag_rows, is_integer(tag_id), into: %{} do
        {tag_id, count}
      end

    %{all: all, untagged: untagged, tags: tags}
  end

  @doc """
  Returns due-word counts grouped by the word's dictionary HSK level within an
  optional tag scope.

  Returns `%{all: total, levels: %{hsk_level => count}}` using the same due
  predicate as `due_words/2`. Accepts `:now`, `:language`, `:tags`, and
  `:tag_match`.
  """
  @spec due_level_counts(integer(), keyword()) :: %{
          all: non_neg_integer(),
          levels: %{integer() => non_neg_integer()}
        }
  def due_level_counts(user_id, opts \\ []) when is_integer(user_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    scope = tag_scope(user_id, opts[:tags], opts[:tag_match])

    rows =
      UserWordProgress
      |> where(
        [p],
        p.user_id == ^user_id and p.status in ["learning", "needs_practice"] and
          not is_nil(p.due_at) and p.due_at <= ^now
      )
      |> filter_tags(scope)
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

  @doc "Returns true when the user has any word-progress row without a tag."
  @spec has_untagged_words?(integer()) :: boolean()
  def has_untagged_words?(user_id) when is_integer(user_id) do
    Repo.exists?(
      from p in UserWordProgress,
        where:
          p.user_id == ^user_id and
            p.id not in subquery(from wt in WordTag, select: wt.user_word_progress_id)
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

  defp resolve_import_tags(user_id, opts) do
    raw_ids = Keyword.get(opts, :tag_ids, [])
    raw_names = Keyword.get(opts, :tag_names) || Keyword.get(opts, :new_tags)

    with {:ok, id_tags} <- resolve_import_tag_ids(user_id, raw_ids),
         {:ok, name_tags} <- resolve_import_tag_names(user_id, raw_names) do
      {:ok, Enum.uniq_by(id_tags ++ name_tags, & &1.id)}
    end
  end

  defp resolve_import_tag_ids(_user_id, nil), do: {:ok, []}

  defp resolve_import_tag_ids(user_id, ids) do
    cleaned =
      ids
      |> List.wrap()
      |> Enum.reject(fn id ->
        id in [nil, ""] or (is_binary(id) and String.trim(id) == "")
      end)

    case parse_tag_ids(cleaned) do
      :error ->
        {:error, :invalid_tag}

      {:ok, []} ->
        {:ok, []}

      {:ok, parsed} ->
        tags = Repo.all(from t in Tag, where: t.user_id == ^user_id and t.id in ^parsed)

        if length(tags) == length(parsed) do
          {:ok, tags}
        else
          {:error, :invalid_tag}
        end
    end
  end

  defp resolve_import_tag_names(_user_id, nil), do: {:ok, []}

  defp resolve_import_tag_names(user_id, names) do
    names
    |> parse_tag_names()
    |> Enum.reduce_while({:ok, []}, fn name, {:ok, acc} ->
      case get_or_create_tag(user_id, name) do
        {:ok, tag} -> {:cont, {:ok, acc ++ [tag]}}
        {:error, _changeset} -> {:halt, {:error, :invalid_tag}}
      end
    end)
  end

  defp parse_tag_names(input) when is_binary(input) do
    input
    |> String.split(~r/[,，\r\n]+/u)
    |> parse_tag_names()
  end

  defp parse_tag_names(input) when is_list(input) do
    input
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp parse_tag_names(_input), do: []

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

  defp import_single_word(user_id, token, tags, status, add_to_existing, language) do
    if valid_import_token?(token, language) do
      with {:ok, entry, created_entry?} <- find_or_create_import_entry(token, language) do
        case Repo.get_by(UserWordProgress,
               user_id: user_id,
               dictionary_entry_id: entry.id
             ) do
          %UserWordProgress{status: existing_status} = progress when existing_status != "new" ->
            if add_to_existing and tags != [] do
              existing_ids = progress_tag_ids_by_id(progress.id)
              new_tags = Enum.reject(tags, &(&1.id in existing_ids))

              if new_tags != [] do
                Enum.each(new_tags, fn tag -> insert_word_tag!(progress.id, tag.id) end)
                touch_progress(progress.id)
                {:ok, false, entry.id, :updated}
              else
                {:duplicate, token}
              end
            else
              {:duplicate, token}
            end

          progress ->
            with {:ok, progress} <- import_progress(user_id, entry.id, status, progress) do
              attach_import_tags!(progress.id, tags)
              {:ok, created_entry?, entry.id, :imported}
            end
        end
      end
    else
      {:error, :invalid_token}
    end
  end

  defp progress_tag_ids_by_id(progress_id) do
    Repo.all(
      from wt in WordTag,
        where: wt.user_word_progress_id == ^progress_id,
        select: wt.tag_id
    )
  end

  defp insert_word_tag!(progress_id, tag_id) do
    %WordTag{user_word_progress_id: progress_id, tag_id: tag_id}
    |> WordTag.changeset(%{})
    |> Repo.insert!()
  end

  defp attach_import_tags!(_progress_id, []), do: :ok

  defp attach_import_tags!(progress_id, tags) do
    existing_ids = progress_tag_ids_by_id(progress_id)
    missing = Enum.reject(tags, &(&1.id in existing_ids))

    if missing != [] do
      Enum.each(missing, fn tag -> insert_word_tag!(progress_id, tag.id) end)
      touch_progress(progress_id)
    end

    :ok
  end

  defp valid_import_token?(token, language) do
    regex =
      case language do
        "ru" -> ~r/\p{Cyrillic}/u
        lang when lang in ["es", "fr"] -> ~r/^[\p{Latin}\p{M}]+$/u
        _ -> ~r/\p{Han}/u
      end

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

  defp normalize_page_size(size) when is_integer(size) and size > 0,
    do: min(size, @max_saved_words_page_size)

  defp normalize_page_size(_size), do: @default_saved_words_page_size

  defp normalize_page(page) when is_integer(page) and page > 0, do: page

  defp normalize_page(page) when is_binary(page) do
    case Integer.parse(String.trim(page)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> 1
    end
  end

  defp normalize_page(_page), do: 1

  defp normalize_search_query(query) when is_binary(query) do
    case query |> String.trim() |> String.slice(0, 80) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_search_query(_query), do: nil

  # Applies the dictionary-entry language filter with a single join so the
  # paginated query and its count see exactly the same rows.
  defp filter_saved_search(query, language) do
    if language in [nil, :all] do
      query
    else
      query
      |> join_saved_dictionary()
      |> filter_saved_language(language)
    end
  end

  defp join_saved_dictionary(query) do
    join(query, :inner, [p], d in assoc(p, :dictionary_entry))
  end

  defp filter_saved_language(query, language) when language in [nil, :all], do: query

  defp filter_saved_language(query, language) do
    where(query, [p, d], d.language_code == ^language)
  end

  defp filter_due_language(query, language) when language in [nil, :all], do: query

  defp filter_due_language(query, language) do
    query
    |> join(:inner, [p], d in assoc(p, :dictionary_entry))
    |> where([p, d], d.language_code == ^language)
  end

  defp filter_tags(query, :all), do: query
  defp filter_tags(query, :none), do: where(query, false)

  defp filter_tags(query, :untagged) do
    where(
      query,
      [p],
      p.id not in subquery(from wt in WordTag, select: wt.user_word_progress_id)
    )
  end

  defp filter_tags(query, {:tags, [], _match}), do: query

  defp filter_tags(query, {:tags, ids, :any}) do
    subquery =
      from wt in WordTag,
        where: wt.tag_id in ^ids,
        distinct: true,
        select: wt.user_word_progress_id

    where(query, [p], p.id in subquery(subquery))
  end

  defp filter_tags(query, {:tags, ids, :all}) do
    subquery =
      from wt in WordTag,
        where: wt.tag_id in ^ids,
        group_by: wt.user_word_progress_id,
        having: count(wt.tag_id) == ^length(ids),
        select: wt.user_word_progress_id

    where(query, [p], p.id in subquery(subquery))
  end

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
