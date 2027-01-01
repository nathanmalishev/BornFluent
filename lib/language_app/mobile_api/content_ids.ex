defmodule LanguageApp.MobileAPI.ContentIds do
  @moduledoc """
  Translates between the deterministic mobile content IDs and Phoenix database
  rows.

  Mobile dictionary IDs are the 1-based index of the first occurrence of
  `{simplified, pinyin || ""}` in `priv/data/hsk_words.json`. Seed story,
  chapter and sentence IDs come from the manifest (`priv/repo/seed_data/stories.json`):
  story = 1-based manifest index, chapter = `story_id * 100 + index + 1`,
  sentence = `chapter_id * 1000 + index + 1`. Manifest story order is therefore
  append-only: never reorder or insert stories before existing ones or every
  following mobile ID silently points at a different story/sentence.

  Dictionary entries that exist in the database but are not in the bundled HSK
  dataset (for example learner-imported custom words) use a non-colliding
  offset so their saved-word progress still round-trips and appears in the
  mobile dictionary:

    * custom dictionary entry: `1_000_000 + db_id`

  Custom/community stories use non-colliding offsets:

    * story: `1_000_000 + db_id`
    * chapter: `10_000_000 + db_id`
    * sentence: `100_000_000 + db_id`

  Maps are cached lazily in `:persistent_term`. Call `reset/0` when seed
  content is restored (chapter/sentence DB ids change on restore).
  """

  import Ecto.Query

  alias LanguageApp.Content.{SeedManifest, WordAudio}
  alias LanguageApp.Languages
  alias LanguageApp.Library.{Chapter, Sentence, Story}
  alias LanguageApp.MobileAPI.CacheLock
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @cache_key {__MODULE__, :cache}
  @build_count_key {__MODULE__, :builds}
  @hsk_priv_relative "data/hsk_words.json"
  @manifest_priv_relative "repo/seed_data/stories.json"
  @ru_hsk_priv_relative "data/ru/words.json"
  @ru_manifest_priv_relative "repo/seed_data/ru/stories.json"
  @hsk_fallback_path "priv/data/hsk_words.json"
  @manifest_fallback_path "priv/repo/seed_data/stories.json"
  @ru_hsk_fallback_path "priv/data/ru/words.json"
  @ru_manifest_fallback_path "priv/repo/seed_data/ru/stories.json"
  @cache_languages ["zh", "ru"]

  @story_offset 1_000_000
  @dictionary_offset 1_000_000
  @chapter_offset 10_000_000
  @sentence_offset 100_000_000

  @doc "Sets the language scope for content ID translation in this process."
  @spec put_language(String.t()) :: String.t()
  def put_language(code) do
    normalized = Languages.code_or_default(code)
    Process.put(:language_app_content_language, normalized)
    normalized
  end

  @doc "Returns the active language scope for this process (default Chinese)."
  @spec current_language() :: String.t()
  def current_language do
    Process.get(:language_app_content_language, "zh")
  end

  @doc "Default dictionary dataset path for a language."
  def hsk_path(language \\ nil) do
    if language_code(language) == "ru" do
      resolve_priv_path(@ru_hsk_priv_relative, @ru_hsk_fallback_path)
    else
      resolve_priv_path(@hsk_priv_relative, @hsk_fallback_path)
    end
  end

  @doc "Default story manifest path for a language."
  def manifest_path(language \\ nil) do
    if language_code(language) == "ru" do
      resolve_priv_path(@ru_manifest_priv_relative, @ru_manifest_fallback_path)
    else
      resolve_priv_path(@manifest_priv_relative, @manifest_fallback_path)
    end
  end

  defp language_code(nil), do: current_language()
  defp language_code(code), do: Languages.code_or_default(code)

  defp resolve_priv_path(priv_relative, fallback) do
    case :code.priv_dir(:language_app) do
      path when is_list(path) -> Path.join(List.to_string(path), priv_relative)
      path when is_binary(path) -> Path.join(path, priv_relative)
      _ -> fallback
    end
  end

  @doc "Clears the cached ID maps and build counter for all languages."
  @spec reset() :: :ok
  def reset do
    Enum.each(@cache_languages, fn language ->
      :persistent_term.erase({@cache_key, language})
    end)

    :persistent_term.erase(@build_count_key)
    :ok
  end

  @doc "Number of cache builds since the last reset (used by tests/monitoring)."
  @spec build_count() :: non_neg_integer()
  def build_count, do: :persistent_term.get(@build_count_key, 0)

  @doc false
  @spec manifest_index_path(String.t() | nil) :: String.t()
  def manifest_index_path(language \\ nil) do
    digest = manifest_path(language) |> :erlang.phash2() |> Integer.to_string(36)
    Path.join(System.tmp_dir!(), "language_app_manifest_index_#{digest}.term")
  end

  @doc """
  Writes a compact manifest index derived from the full seed manifest.

  Production boot runs this in the short-lived release setup VM so the
  long-lived server does not need to decode the multi-megabyte stories.json
  file just to build the lightweight ID mappings.
  """
  @spec write_manifest_index!(String.t() | nil) :: :ok
  def write_manifest_index!(language \\ nil) do
    path = manifest_path(language)
    manifest = SeedManifest.load!(path)
    %File.Stat{mtime: mtime, size: size} = File.stat!(path)
    payload = %{path: path, mtime: mtime, size: size, index: build_manifest_index(manifest)}

    index_path = manifest_index_path(language)

    tmp_path =
      index_path <> ".tmp." <> Integer.to_string(System.unique_integer([:positive]))

    File.write!(tmp_path, :erlang.term_to_binary(payload))
    File.rename!(tmp_path, index_path)
    :ok
  end

  @doc """
  Returns the mobile dictionary ID for a dictionary word, or `nil` when the
  word is not in the HSK dataset. Falls back to the first mobile entry with the
  same simplified form when the exact pinyin is missing.
  """
  @spec dict_mobile_id(String.t() | nil, String.t() | nil) :: pos_integer() | nil
  def dict_mobile_id(simplified, pinyin \\ nil)

  def dict_mobile_id(simplified, pinyin) when is_binary(simplified) do
    cache = cache()

    exact =
      case pinyin do
        value when is_binary(value) -> Map.get(cache.dict, {simplified, value})
        _ -> nil
      end

    exact || Map.get(cache.dict_by_simplified, simplified)
  end

  def dict_mobile_id(_simplified, _pinyin), do: nil

  @doc """
  Encodes a DB-only dictionary entry id into a stable mobile dictionary ID.

  Used for dictionary entries that are not part of the bundled HSK dataset so
  saved vocabulary rows for custom/imported words still serialize and sync.
  """
  @spec custom_dict_mobile_id(integer()) :: pos_integer()
  def custom_dict_mobile_id(db_id) when is_integer(db_id) and db_id > 0,
    do: @dictionary_offset + db_id

  @doc "Returns true when `id` is in the DB-only custom dictionary ID range."
  @spec custom_dict_mobile_id?(term()) :: boolean()
  def custom_dict_mobile_id?(id) when is_integer(id), do: id > @dictionary_offset
  def custom_dict_mobile_id?(_id), do: false

  @doc """
  Returns all mobile dictionary entries in mobile-ID order as normalized maps
  (`%{id, simplified, traditional, pinyin, definitions, hsk_level, pos, frequency_rank}`).
  """
  @spec dictionary_entries() :: [map()]
  def dictionary_entries do
    _ = maybe_refresh(:dict)
    cache = cache()

    base = Enum.map(1..cache.dict_count//1, &Map.fetch!(cache.dict_by_id, &1))
    base ++ custom_dictionary_entries(cache)
  end

  @doc "Returns one raw mobile dictionary entry map by mobile ID, or nil."
  @spec dictionary_entry_data(pos_integer()) :: map() | nil
  def dictionary_entry_data(id) when is_integer(id) and id > 0 do
    cache = cache()

    case Map.get(cache.dict_by_id, id) do
      nil ->
        case Map.get(cache.custom_mobile_to_db, id) do
          nil ->
            nil

          db_id ->
            case Repo.get(DictionaryEntry, db_id) do
              nil -> nil
              entry -> custom_dictionary_entry(entry)
            end
        end

      entry ->
        entry
    end
  end

  def dictionary_entry_data(_id), do: nil

  @doc """
  Returns the deterministic seed word audio key for a dictionary word.
  """
  @spec word_audio_key(String.t(), String.t() | nil) :: String.t()
  def word_audio_key(simplified, pinyin) do
    prefix = if current_language() == "ru", do: "ru/seed", else: "seed"
    WordAudio.key(simplified, pinyin, prefix)
  end

  @doc """
  Resolves a mobile dictionary ID to a database `DictionaryEntry`.

  Returns `{:ok, %DictionaryEntry{}}` or `:error`.
  """
  @spec mobile_dict_to_db_entry(term()) :: {:ok, DictionaryEntry.t()} | :error
  def mobile_dict_to_db_entry(id) when is_integer(id) and id > 0 do
    lookup_with_refresh(
      :dict,
      fn cache -> Map.get(cache.mobile_to_db_entry_id, id) end,
      fn db_id -> Repo.get(DictionaryEntry, db_id) end
    )
  end

  def mobile_dict_to_db_entry(_id), do: :error

  @doc """
  Resolves a database `DictionaryEntry` (or DB id) to its mobile dictionary ID.
  """
  @spec db_entry_to_mobile_dict_id(DictionaryEntry.t() | integer() | nil) :: pos_integer() | nil
  def db_entry_to_mobile_dict_id(nil), do: nil

  def db_entry_to_mobile_dict_id(%DictionaryEntry{id: id, simplified: simplified, pinyin: pinyin}) do
    case Map.get(cache().db_entry_to_mobile, id) do
      nil ->
        # Refresh once in case the entry was inserted after the cache was built.
        mobile_id =
          if maybe_refresh(:dict) do
            Map.get(cache().db_entry_to_mobile, id)
          end

        mobile_id || dict_mobile_id(simplified, pinyin) || custom_dict_mobile_id(id)

      mobile_id ->
        mobile_id
    end
  end

  def db_entry_to_mobile_dict_id(id) when is_integer(id) do
    case Repo.get(DictionaryEntry, id) do
      nil -> nil
      entry -> db_entry_to_mobile_dict_id(entry)
    end
  end

  def db_entry_to_mobile_dict_id(_), do: nil

  ## Seed stories / chapters / sentences

  @doc "Returns the mobile story ID for a seed story, or nil when it is not in the manifest."
  @spec seed_story_mobile_id(Story.t() | nil) :: pos_integer() | nil
  def seed_story_mobile_id(nil), do: nil

  def seed_story_mobile_id(%Story{} = story) do
    cache = cache()

    Map.get(cache.seed_story_db_to_mobile, story.id) ||
      Map.get(cache.seed_story_cover_to_mobile, story.cover_image_url) ||
      Map.get(cache.seed_story_title_to_mobile, {story.hsk_level, story.title_zh})
  end

  @doc "Returns the DB story for a mobile seed story ID, or `{:ok, story}` / `:error`."
  @spec db_story_id(term()) :: {:ok, Story.t()} | :error
  def db_story_id(mobile_id) when is_integer(mobile_id) and mobile_id > 0 do
    lookup_with_refresh(
      :seed_story,
      fn cache -> Map.get(cache.seed_story_mobile_to_db, mobile_id) end,
      fn db_id -> Repo.get(Story, db_id) end
    )
  end

  def db_story_id(_id), do: :error

  @doc "Returns the mobile chapter ID for a seed chapter, or nil."
  @spec seed_chapter_mobile_id(Chapter.t() | nil) :: pos_integer() | nil
  def seed_chapter_mobile_id(nil), do: nil

  def seed_chapter_mobile_id(%Chapter{id: id, story_id: story_id}) do
    cache = cache()

    case Map.get(cache.seed_chapter_db_to_mobile, id) do
      nil ->
        if Map.has_key?(cache.seed_story_db_to_mobile, story_id) and
             maybe_refresh(:seed_chapter) do
          Map.get(cache().seed_chapter_db_to_mobile, id)
        end

      mobile_id ->
        mobile_id
    end
  end

  @doc "Returns the mobile sentence ID for a seed sentence, or nil."
  @spec seed_sentence_mobile_id(Sentence.t() | nil) :: pos_integer() | nil
  def seed_sentence_mobile_id(nil), do: nil

  def seed_sentence_mobile_id(%Sentence{id: id, chapter_id: chapter_id}) do
    cache = cache()

    case Map.get(cache.seed_sentence_db_to_mobile, id) do
      nil ->
        if Map.has_key?(cache.seed_chapter_db_to_mobile, chapter_id) and
             maybe_refresh(:seed_sentence) do
          Map.get(cache().seed_sentence_db_to_mobile, id)
        end

      mobile_id ->
        mobile_id
    end
  end

  @doc "Returns the DB chapter for a mobile seed chapter ID."
  @spec db_chapter_id(term()) :: {:ok, Chapter.t()} | :error
  def db_chapter_id(mobile_id) when is_integer(mobile_id) and mobile_id > 0 do
    lookup_with_refresh(
      :seed_chapter,
      fn cache -> Map.get(cache.seed_chapter_mobile_to_db, mobile_id) end,
      fn db_id -> Repo.get(Chapter, db_id) end
    )
  end

  def db_chapter_id(_id), do: :error

  @doc "Returns the mobile seed sentence ID for a DB sentence id, or nil."
  @spec seed_sentence_mobile_id_by_db_id(term()) :: pos_integer() | nil
  def seed_sentence_mobile_id_by_db_id(db_id) when is_integer(db_id) do
    Map.get(cache().seed_sentence_db_to_mobile, db_id)
  end

  def seed_sentence_mobile_id_by_db_id(_db_id), do: nil

  @doc "Returns the DB sentence for a mobile seed sentence ID."
  @spec db_sentence_id(term()) :: {:ok, Sentence.t()} | :error
  def db_sentence_id(mobile_id) when is_integer(mobile_id) and mobile_id > 0 do
    lookup_with_refresh(
      :seed_sentence,
      fn cache -> Map.get(cache.seed_sentence_mobile_to_db, mobile_id) end,
      fn db_id -> Repo.get(Sentence, db_id) end
    )
  end

  def db_sentence_id(_id), do: :error

  ## Custom offsets

  @doc "Encodes a DB story id into a mobile custom story ID."
  def custom_story_id(db_id) when is_integer(db_id), do: @story_offset + db_id

  @doc "Decodes a mobile custom story ID to `{:ok, db_id}` or `:error`."
  def decode_custom_story_id(id)
      when is_integer(id) and id > @story_offset and id < @chapter_offset,
      do: {:ok, id - @story_offset}

  def decode_custom_story_id(_id), do: :error

  @doc "Encodes a DB chapter id into a mobile custom chapter ID."
  def custom_chapter_id(db_id) when is_integer(db_id), do: @chapter_offset + db_id

  @doc "Decodes a mobile custom chapter ID to `{:ok, db_id}` or `:error`."
  def decode_custom_chapter_id(id)
      when is_integer(id) and id > @chapter_offset and id < @sentence_offset,
      do: {:ok, id - @chapter_offset}

  def decode_custom_chapter_id(_id), do: :error

  @doc "Encodes a DB sentence id into a mobile custom sentence ID."
  def custom_sentence_id(db_id) when is_integer(db_id), do: @sentence_offset + db_id

  @doc "Decodes a mobile custom sentence ID to `{:ok, db_id}` or `:error`."
  def decode_custom_sentence_id(id) when is_integer(id) and id > @sentence_offset,
    do: {:ok, id - @sentence_offset}

  def decode_custom_sentence_id(_id), do: :error

  ## General outbound / inbound mapping

  @doc """
  Returns the mobile story ID for a database story id (seed manifest id when
  mapped, otherwise the custom offset).
  """
  @spec db_story_mobile_id(integer()) :: pos_integer()
  def db_story_mobile_id(db_id) when is_integer(db_id) do
    case Map.get(cache().seed_story_db_to_mobile, db_id) do
      nil -> custom_story_id(db_id)
      mobile_id -> mobile_id
    end
  end

  @doc "Returns the mobile chapter ID for a database chapter id."
  @spec db_chapter_mobile_id(integer()) :: pos_integer()
  def db_chapter_mobile_id(db_id) when is_integer(db_id) do
    case Map.get(cache().seed_chapter_db_to_mobile, db_id) do
      nil -> custom_chapter_id(db_id)
      mobile_id -> mobile_id
    end
  end

  @doc "Returns the mobile sentence ID for a database sentence id."
  @spec db_sentence_mobile_id(integer()) :: pos_integer()
  def db_sentence_mobile_id(db_id) when is_integer(db_id) do
    case Map.get(cache().seed_sentence_db_to_mobile, db_id) do
      nil -> custom_sentence_id(db_id)
      mobile_id -> mobile_id
    end
  end

  @doc "Returns the mobile story ID (seed manifest id or custom offset)."
  @spec story_mobile_id(Story.t()) :: pos_integer() | nil
  def story_mobile_id(%Story{source: "custom", id: id}), do: custom_story_id(id)

  def story_mobile_id(%Story{} = story) do
    seed_story_mobile_id(story) || custom_story_id(story.id)
  end

  @doc "Returns the mobile chapter ID (seed or custom offset)."
  @spec chapter_mobile_id(Chapter.t()) :: pos_integer()
  def chapter_mobile_id(%Chapter{} = chapter) do
    seed_chapter_mobile_id(chapter) || custom_chapter_id(chapter.id)
  end

  @doc "Returns the mobile sentence ID (seed or custom offset)."
  @spec sentence_mobile_id(Sentence.t()) :: pos_integer()
  def sentence_mobile_id(%Sentence{} = sentence) do
    seed_sentence_mobile_id(sentence) || custom_sentence_id(sentence.id)
  end

  @doc """
  Resolves a mobile story ID (seed manifest or custom offset) to `{:ok, Story}`
  or `:error`.
  """
  @spec mobile_story_to_db_story(term()) :: {:ok, Story.t()} | :error
  def mobile_story_to_db_story(id) when is_integer(id) do
    case decode_custom_story_id(id) do
      {:ok, db_id} ->
        case Repo.get(Story, db_id) do
          nil -> :error
          story -> {:ok, story}
        end

      :error ->
        db_story_id(id)
    end
  end

  def mobile_story_to_db_story(_id), do: :error

  @doc """
  Resolves a mobile chapter ID (seed manifest or custom offset) to
  `{:ok, Chapter}` or `:error`.
  """
  @spec mobile_chapter_to_db_chapter(term()) :: {:ok, Chapter.t()} | :error
  def mobile_chapter_to_db_chapter(id) when is_integer(id) do
    case decode_custom_chapter_id(id) do
      {:ok, db_id} ->
        case Repo.get(Chapter, db_id) do
          nil -> :error
          chapter -> {:ok, chapter}
        end

      :error ->
        db_chapter_id(id)
    end
  end

  def mobile_chapter_to_db_chapter(_id), do: :error

  @doc """
  Resolves a mobile sentence ID (seed manifest or custom offset) to
  `{:ok, Sentence}` or `:error`.
  """
  @spec mobile_sentence_to_db_sentence(term()) :: {:ok, Sentence.t()} | :error
  def mobile_sentence_to_db_sentence(id) when is_integer(id) do
    case decode_custom_sentence_id(id) do
      {:ok, db_id} ->
        case Repo.get(Sentence, db_id) do
          nil -> :error
          sentence -> {:ok, sentence}
        end

      :error ->
        db_sentence_id(id)
    end
  end

  def mobile_sentence_to_db_sentence(_id), do: :error

  @doc "Returns the manifest stories (list of maps in mobile-ID order)."
  @spec manifest_stories() :: [map()]
  def manifest_stories do
    cache().manifest_stories
  end

  @doc "Returns the manifest story map for a mobile story ID, or nil."
  @spec manifest_story(pos_integer()) :: map() | nil
  def manifest_story(mobile_id) when is_integer(mobile_id) do
    Map.get(cache().manifest_by_mobile_id, mobile_id)
  end

  @doc "Returns the manifest slug for a seed story, or nil."
  @spec seed_slug(Story.t() | nil) :: String.t() | nil
  def seed_slug(nil), do: nil

  def seed_slug(%Story{} = story) do
    cache = cache()

    case Map.get(cache.seed_story_db_to_mobile, story.id) ||
           Map.get(cache.seed_story_cover_to_mobile, story.cover_image_url) do
      nil -> nil
      mobile_id -> get_in(Map.get(cache.manifest_by_mobile_id, mobile_id), ["slug"])
    end
  end

  ## Cache

  defp cache do
    language = current_language()
    fingerprint = fingerprint(language)

    case :persistent_term.get({@cache_key, language}, nil) do
      %{fingerprint: ^fingerprint} = cache ->
        cache

      _ ->
        CacheLock.run(fn ->
          fresh_fingerprint = fingerprint(language)

          case :persistent_term.get({@cache_key, language}, nil) do
            %{fingerprint: ^fresh_fingerprint} = cache ->
              cache

            _ ->
              build_cache(fresh_fingerprint, language)
          end
        end)
    end
  end

  defp build_cache(fingerprint, language) do
    cache =
      %{}
      |> Map.put(:fingerprint, fingerprint)
      |> Map.put(:language, language)
      |> Map.put(:generation, System.unique_integer([:positive]))
      |> load_dictionary(language)

    :erlang.garbage_collect()

    cache =
      cache
      |> load_manifest(language)

    :erlang.garbage_collect()

    cache =
      cache
      |> load_db_maps(language)

    :persistent_term.put({@cache_key, language}, cache)
    :persistent_term.put(@build_count_key, build_count() + 1)
    cache
  end

  defp lookup_with_refresh(kind, getter, repo_fun) do
    cache = cache()

    result =
      case getter.(cache) do
        nil -> nil
        value -> repo_fun.(value)
      end

    case result do
      nil ->
        # Refresh once if DB rows changed after the cache was built.
        if maybe_refresh(kind) do
          fresh = cache()

          with value when not is_nil(value) <- getter.(fresh),
               %{} = record <- repo_fun.(value) do
            {:ok, record}
          else
            _ -> :error
          end
        else
          :error
        end

      %{} = record ->
        {:ok, record}
    end
  end

  defp maybe_refresh(kind) do
    cache = cache()

    if refresh_checked?(kind, cache.generation) do
      false
    else
      if current_db_count(kind) != Map.get(cache.db_counts, kind) do
        reset()
        true
      else
        false
      end
    end
  end

  # Within a request process, a given cache generation is checked at most once
  # per translation kind, so repeated misses do not issue one aggregate query
  # each. reset/0 builds a new generation and re-enables the next check.
  defp refresh_checked?(kind, generation) do
    checked = Process.get({__MODULE__, :refresh_checked}, %{})

    if Map.get(checked, kind) == generation do
      true
    else
      Process.put({__MODULE__, :refresh_checked}, Map.put(checked, kind, generation))
      false
    end
  end

  defp current_db_count(kind) do
    language = current_language()

    case kind do
      :dict ->
        {count, max_id} =
          Repo.one(
            from d in DictionaryEntry,
              where: d.language_code == ^language,
              select: {count(d.id), max(d.id)}
          )

        {count, max_id || 0}

      :seed_story ->
        Repo.aggregate(
          from(s in Story, where: s.source == "seed" and s.language_code == ^language),
          :count,
          :id
        )

      :seed_chapter ->
        Repo.aggregate(
          from(c in Chapter,
            join: s in Story,
            on: s.id == c.story_id,
            where: s.source == "seed" and s.language_code == ^language
          ),
          :count,
          :id
        )

      :seed_sentence ->
        Repo.aggregate(
          from(s in Sentence,
            join: c in Chapter,
            on: c.id == s.chapter_id,
            join: st in Story,
            on: st.id == c.story_id,
            where: st.source == "seed" and st.language_code == ^language
          ),
          :count,
          :id
        )
    end
  end

  defp load_dictionary(cache, language) do
    rows = Jason.decode!(File.read!(hsk_path(language)))

    {by_id, dict, by_simplified, _count} =
      Enum.reduce(rows, {%{}, %{}, %{}, 0}, fn row, {by_id, dict, by_simplified, count} ->
        simplified = row["simplified"]
        pinyin = row["pinyin"] || ""
        key = {simplified, pinyin}

        if Map.has_key?(dict, key) do
          {by_id, dict, by_simplified, count}
        else
          mobile_id = count + 1

          entry = %{
            id: mobile_id,
            simplified: simplified,
            traditional: row["traditional"],
            pinyin: pinyin,
            definitions: normalize_definitions(row["definitions"]),
            hsk_level: row["hsk_level"],
            pos: row["pos"],
            frequency_rank: row["frequency_rank"]
          }

          by_simplified = Map.put_new(by_simplified, simplified, mobile_id)

          {Map.put(by_id, mobile_id, entry), Map.put(dict, key, mobile_id), by_simplified,
           mobile_id}
        end
      end)

    cache
    |> Map.put(:dict_by_id, by_id)
    |> Map.put(:dict, dict)
    |> Map.put(:dict_by_simplified, by_simplified)
    |> Map.put(:dict_count, map_size(by_id))
  end

  defp normalize_definitions(list) when is_list(list), do: list
  defp normalize_definitions(value) when is_binary(value), do: [value]
  defp normalize_definitions(_), do: []

  defp load_manifest(cache, language) do
    index =
      case read_manifest_index(language) do
        {:ok, index} -> index
        :error -> build_manifest_index(SeedManifest.load!(manifest_path(language)))
      end

    Map.merge(cache, index)
  end

  defp read_manifest_index(language) do
    path = manifest_path(language)
    index_path = manifest_index_path(language)

    with {:ok, %File.Stat{mtime: mtime, size: size}} <- File.stat(path),
         {:ok, binary} <- File.read(index_path),
         payload <- safe_binary_to_term(binary),
         %{path: ^path, mtime: ^mtime, size: ^size, index: index} <- payload,
         true <- valid_manifest_index?(index) do
      {:ok, index}
    else
      _ -> :error
    end
  end

  defp safe_binary_to_term(binary) do
    :erlang.binary_to_term(binary, [:safe])
  rescue
    ArgumentError -> nil
  end

  defp valid_manifest_index?(%{
         manifest_stories: manifest_stories,
         manifest_by_mobile_id: manifest_by_mobile_id,
         manifest_cover_to_mobile: manifest_cover_to_mobile,
         manifest_title_to_mobile: manifest_title_to_mobile,
         manifest_chapter_specs: manifest_chapter_specs,
         manifest_sentence_specs: manifest_sentence_specs,
         manifest_slugs: manifest_slugs
       }) do
    is_list(manifest_stories) and is_map(manifest_by_mobile_id) and
      is_map(manifest_cover_to_mobile) and is_map(manifest_title_to_mobile) and
      is_map(manifest_chapter_specs) and is_map(manifest_sentence_specs) and
      is_map(manifest_slugs)
  end

  defp valid_manifest_index?(_), do: false

  defp build_manifest_index(manifest) do
    stories = Map.get(manifest, "stories", [])

    {story_metas, by_mobile_id, cover_to_mobile, title_to_mobile, chapter_specs, sentence_specs} =
      stories
      |> Enum.with_index(1)
      |> Enum.reduce(
        {[], %{}, %{}, %{}, %{}, %{}},
        fn {story, story_index},
           {acc_stories, by_id, cover_map, title_map, chapters, sentences} ->
          cover = story["cover_image_url"]
          title_zh = story["title_zh"]
          level = story["hsk_level"]

          meta = Map.take(story, ["slug", "cover_image_url", "hsk_level", "title_zh"])
          acc_stories = [meta | acc_stories]
          by_id = Map.put(by_id, story_index, meta)

          cover_map =
            if is_binary(cover), do: Map.put_new(cover_map, cover, story_index), else: cover_map

          title_map = Map.put_new(title_map, {level, title_zh}, story_index)

          story_chapters = Map.get(story, "chapters", []) || []

          {chapters, sentences} =
            story_chapters
            |> Enum.with_index()
            |> Enum.reduce({chapters, sentences}, fn {chapter, chapter_index}, {ch, se} ->
              chapter_mobile_id = story_index * 100 + chapter_index + 1
              chapter_position = chapter["position"] || chapter_index

              ch = Map.put(ch, {story_index, chapter_position}, chapter_mobile_id)

              story_sentences = Map.get(chapter, "sentences", []) || []

              se =
                story_sentences
                |> Enum.with_index()
                |> Enum.reduce(se, fn {sentence, sentence_index}, se ->
                  sentence_mobile_id = chapter_mobile_id * 1000 + sentence_index + 1
                  sentence_position = sentence["position"] || sentence_index

                  Map.put(
                    se,
                    {chapter_mobile_id, sentence_position},
                    sentence_mobile_id
                  )
                end)

              {ch, se}
            end)

          {acc_stories, by_id, cover_map, title_map, chapters, sentences}
        end
      )

    %{
      manifest_stories: Enum.reverse(story_metas),
      manifest_by_mobile_id: by_mobile_id,
      manifest_cover_to_mobile: cover_to_mobile,
      manifest_title_to_mobile: title_to_mobile,
      manifest_chapter_specs: chapter_specs,
      manifest_sentence_specs: sentence_specs,
      manifest_slugs: Map.new(by_mobile_id, fn {id, story} -> {id, story["slug"]} end)
    }
  end

  defp load_db_maps(cache, language) do
    case Repo.transaction(fn -> do_load_db_maps(cache, language) end) do
      {:ok, updated_cache} -> updated_cache
      {:error, reason} -> raise "could not build content ID maps: #{inspect(reason)}"
    end
  end

  defp do_load_db_maps(cache, language) do
    # Dictionary DB maps and their fingerprint are read from one database
    # snapshot so a concurrent insertion cannot be recorded as current while
    # being absent from the mappings built beside it. Keep only lightweight
    # tuples in the persistent cache: full dictionary entry structs are huge
    # and are fetched fresh only when the dictionary payload is built.
    db_entries =
      Repo.all(
        from d in DictionaryEntry,
          where: d.language_code == ^language,
          select: {d.id, d.simplified, d.pinyin}
      )

    exact_min =
      Enum.reduce(db_entries, %{}, fn {id, simplified, pinyin}, acc ->
        Map.update(acc, {simplified, pinyin}, id, &min(&1, id))
      end)

    simplified_min =
      Enum.reduce(db_entries, %{}, fn {id, simplified, _pinyin}, acc ->
        Map.update(acc, simplified, id, &min(&1, id))
      end)

    {db_entry_to_mobile, custom_mobile_to_db, custom_db_ids} =
      Enum.reduce(db_entries, {%{}, %{}, []}, fn {id, simplified, pinyin},
                                                 {to_mobile, custom_to_db, custom_ids} ->
        case Map.get(cache.dict, {simplified, pinyin || ""}) ||
               Map.get(cache.dict_by_simplified, simplified) do
          nil ->
            mobile_id = custom_dict_mobile_id(id)

            {
              Map.put(to_mobile, id, mobile_id),
              Map.put(custom_to_db, mobile_id, id),
              [id | custom_ids]
            }

          mobile_id ->
            {Map.put(to_mobile, id, mobile_id), custom_to_db, custom_ids}
        end
      end)

    custom_db_ids = Enum.reverse(custom_db_ids)

    hsk_mobile_to_db =
      Enum.reduce(1..cache.dict_count//1, %{}, fn mobile_id, acc ->
        entry = Map.fetch!(cache.dict_by_id, mobile_id)

        db_id =
          Map.get(exact_min, {entry.simplified, entry.pinyin}) ||
            Map.get(simplified_min, entry.simplified)

        if is_nil(db_id), do: acc, else: Map.put(acc, mobile_id, db_id)
      end)

    mobile_to_db_entry_id = Map.merge(hsk_mobile_to_db, custom_mobile_to_db)

    # Seed story/chapter/sentence DB maps
    seed_stories =
      Repo.all(from s in Story, where: s.source == "seed" and s.language_code == ^language)

    seed_story_db_to_mobile =
      Enum.reduce(seed_stories, %{}, fn story, acc ->
        case Map.get(cache.manifest_cover_to_mobile, story.cover_image_url) ||
               Map.get(cache.manifest_title_to_mobile, {story.hsk_level, story.title_zh}) do
          nil -> acc
          mobile_id -> Map.put(acc, story.id, mobile_id)
        end
      end)

    seed_story_mobile_to_db =
      Map.new(seed_story_db_to_mobile, fn {db_id, mobile_id} -> {mobile_id, db_id} end)

    seed_chapter_rows =
      Repo.all(
        from c in Chapter,
          join: s in Story,
          on: s.id == c.story_id,
          where: s.source == "seed" and s.language_code == ^language,
          select: {c.id, c.story_id, c.position}
      )

    seed_chapter_db_to_mobile =
      Enum.reduce(seed_chapter_rows, %{}, fn {chapter_db_id, story_db_id, position}, acc ->
        with story_mobile_id when is_integer(story_mobile_id) <-
               Map.get(seed_story_db_to_mobile, story_db_id),
             chapter_mobile_id when is_integer(chapter_mobile_id) <-
               Map.get(cache.manifest_chapter_specs, {story_mobile_id, position}) do
          Map.put(acc, chapter_db_id, chapter_mobile_id)
        else
          _ -> acc
        end
      end)

    seed_chapter_mobile_to_db =
      Map.new(seed_chapter_db_to_mobile, fn {db_id, mobile_id} -> {mobile_id, db_id} end)

    seed_sentence_rows =
      Repo.all(
        from s in Sentence,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: st in Story,
          on: st.id == c.story_id,
          where: st.source == "seed" and st.language_code == ^language,
          select: {s.id, s.chapter_id, s.position}
      )

    seed_sentence_db_to_mobile =
      Enum.reduce(seed_sentence_rows, %{}, fn {sentence_db_id, chapter_db_id, position}, acc ->
        with chapter_mobile_id when is_integer(chapter_mobile_id) <-
               Map.get(seed_chapter_db_to_mobile, chapter_db_id),
             sentence_mobile_id when is_integer(sentence_mobile_id) <-
               Map.get(cache.manifest_sentence_specs, {chapter_mobile_id, position}) do
          Map.put(acc, sentence_db_id, sentence_mobile_id)
        else
          _ -> acc
        end
      end)

    seed_sentence_mobile_to_db =
      Map.new(seed_sentence_db_to_mobile, fn {db_id, mobile_id} -> {mobile_id, db_id} end)

    max_db_id =
      Enum.reduce(db_entries, 0, fn {id, _simplified, _pinyin}, acc -> max(acc, id) end)

    # Use the same query scope as current_db_count/1 so extra non-manifest
    # seed chapters/sentences do not make every lookup miss look stale.
    db_counts = %{
      dict: {length(db_entries), max_db_id},
      seed_story: length(seed_stories),
      seed_chapter: length(seed_chapter_rows),
      seed_sentence: length(seed_sentence_rows),
      mapped_seed_chapter: map_size(seed_chapter_db_to_mobile),
      mapped_seed_sentence: map_size(seed_sentence_db_to_mobile)
    }

    cache
    |> Map.put(:db_counts, db_counts)
    |> Map.put(:custom_dict_db_ids, custom_db_ids)
    |> Map.put(:custom_mobile_to_db, custom_mobile_to_db)
    |> Map.put(:db_entry_to_mobile, db_entry_to_mobile)
    |> Map.put(:mobile_to_db_entry_id, mobile_to_db_entry_id)
    |> Map.put(:seed_story_db_to_mobile, seed_story_db_to_mobile)
    |> Map.put(:seed_story_mobile_to_db, seed_story_mobile_to_db)
    |> Map.put(:seed_story_cover_to_mobile, cache.manifest_cover_to_mobile)
    |> Map.put(:seed_story_title_to_mobile, cache.manifest_title_to_mobile)
    |> Map.put(:seed_chapter_db_to_mobile, seed_chapter_db_to_mobile)
    |> Map.put(:seed_chapter_mobile_to_db, seed_chapter_mobile_to_db)
    |> Map.put(:seed_sentence_db_to_mobile, seed_sentence_db_to_mobile)
    |> Map.put(:seed_sentence_mobile_to_db, seed_sentence_mobile_to_db)
  end

  defp custom_dictionary_entries(%{custom_dict_db_ids: []}), do: []

  defp custom_dictionary_entries(%{custom_dict_db_ids: ids}) do
    Repo.all(
      from d in DictionaryEntry,
        where: d.id in ^ids,
        order_by: d.id
    )
    |> Enum.map(&custom_dictionary_entry/1)
  end

  defp custom_dictionary_entry(%DictionaryEntry{} = entry) do
    %{
      id: custom_dict_mobile_id(entry.id),
      simplified: entry.simplified,
      traditional: entry.traditional,
      pinyin: entry.pinyin || "",
      definitions: normalize_definitions(entry.definitions),
      hsk_level: entry.hsk_level,
      pos: entry.pos,
      frequency_rank: entry.frequency_rank,
      audio_url: entry.audio_url
    }
  end

  defp fingerprint(language) do
    [hsk_path(language), manifest_path(language)]
    |> Enum.map(fn path ->
      case File.stat(path) do
        {:ok, %File.Stat{mtime: mtime, size: size}} -> {path, mtime, size}
        _ -> {path, nil, nil}
      end
    end)
  end
end
