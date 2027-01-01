defmodule LanguageApp.MobileAPI.CatalogCache do
  @moduledoc """
  Lazy `:persistent_term` cache for the mobile catalog and dictionary payloads.

  The dictionary is built from the HSK dataset first-occurrence rows (cached
  until reset). The catalog is built from published official seed stories in
  manifest order with batched nested preloads, and cached by a DB fingerprint
  plus absolute media base URL.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.MobileAPI.{CacheLock, ContentIds}
  alias LanguageApp.Vocabulary.DictionaryEntry
  alias LanguageApp.Repo
  alias LanguageAppWeb.MobileJSON

  @catalog_cache_key {__MODULE__, :catalog}
  @dictionary_cache_key {__MODULE__, :dictionary}
  @catalog_builds_key {__MODULE__, :catalog_builds}
  @dictionary_builds_key {__MODULE__, :dictionary_builds}

  @languages ["zh", "ru", "es", "fr"]

  @doc "Clears cached catalog/dictionary payloads and build counters."
  def reset do
    Enum.each(@languages, fn language ->
      :persistent_term.erase({@catalog_cache_key, language})
      :persistent_term.erase({@dictionary_cache_key, language})
    end)

    :persistent_term.erase(@catalog_builds_key)
    :persistent_term.erase(@dictionary_builds_key)
    :ok
  end

  @doc "Clears only the catalog payload cache (keeps counters)."
  def reset_catalog do
    Enum.each(@languages, fn language ->
      :persistent_term.erase({@catalog_cache_key, language})
    end)

    :ok
  end

  @doc "Clears only the dictionary payload cache (keeps counters)."
  def reset_dictionary do
    Enum.each(@languages, fn language ->
      :persistent_term.erase({@dictionary_cache_key, language})
    end)

    :ok
  end

  @doc "Returns `%{version, body}` for `GET /api/v1/catalog`."
  def catalog(base_url) do
    language = ContentIds.current_language()
    key = {@catalog_cache_key, language}
    fingerprint = db_fingerprint(language)

    case :persistent_term.get(key, nil) do
      %{fingerprint: ^fingerprint, base_url: ^base_url} = cached ->
        cached

      _ ->
        CacheLock.run(fn ->
          fresh_fingerprint = db_fingerprint(language)

          case :persistent_term.get(key, nil) do
            %{fingerprint: ^fresh_fingerprint, base_url: ^base_url} = cached ->
              cached

            _ ->
              build_catalog(fresh_fingerprint, base_url, language)
          end
        end)
    end
  end

  @doc "Returns `%{version, body}` for `GET /api/v1/dictionary`."
  def dictionary do
    language = ContentIds.current_language()
    key = {@dictionary_cache_key, language}
    fingerprint = dictionary_fingerprint(language)

    case :persistent_term.get(key, nil) do
      %{fingerprint: ^fingerprint} = cached ->
        cached

      _ ->
        CacheLock.run(fn ->
          fresh_fingerprint = dictionary_fingerprint(language)

          case :persistent_term.get(key, nil) do
            %{fingerprint: ^fresh_fingerprint} = cached ->
              cached

            _ ->
              build_dictionary(fresh_fingerprint, language)
          end
        end)
    end
  end

  def catalog_build_count, do: :persistent_term.get(@catalog_builds_key, 0)
  def dictionary_build_count, do: :persistent_term.get(@dictionary_builds_key, 0)

  defp build_catalog(fingerprint, base_url, language) do
    index = load_published_stories_index(language)

    # Serialize one story at a time and keep only the compact JSON binaries.
    # Encoding a single giant nested list of all story maps spikes heap memory
    # on the 512 MB production Machine.
    story_jsons =
      ContentIds.manifest_stories()
      |> Enum.reduce([], fn manifest_story, acc ->
        case find_db_story(manifest_story, index) do
          nil ->
            acc

          story ->
            story_json = story |> MobileJSON.story(base_url: base_url) |> Jason.encode!()
            [story_json | acc]
        end
      end)
      |> Enum.reverse()

    stories_json = ["[", Enum.intersperse(story_jsons, ","), "]"]
    version = digest(stories_json)

    body =
      IO.iodata_to_binary([
        "{\"version\":\"",
        version,
        "\",\"stories\":",
        stories_json,
        "}"
      ])

    cached = %{
      fingerprint: fingerprint,
      base_url: base_url,
      version: version,
      body: body
    }

    :persistent_term.put({@catalog_cache_key, language}, cached)
    increment_counter(@catalog_builds_key)
    cached
  end

  defp build_dictionary(fingerprint, language) do
    entry_jsons =
      ContentIds.dictionary_entries()
      |> Enum.reduce([], fn entry, acc ->
        entry_json = entry |> MobileJSON.dictionary_entry() |> Jason.encode!()
        [entry_json | acc]
      end)
      |> Enum.reverse()

    entries_json = ["[", Enum.intersperse(entry_jsons, ","), "]"]
    version = digest(entries_json)

    body =
      IO.iodata_to_binary([
        "{\"version\":\"",
        version,
        "\",\"entries\":",
        entries_json,
        "}"
      ])

    cached = %{fingerprint: fingerprint, version: version, body: body}
    :persistent_term.put({@dictionary_cache_key, language}, cached)
    increment_counter(@dictionary_builds_key)
    cached
  end

  defp find_db_story(manifest_story, index) do
    cover = manifest_story["cover_image_url"]
    level = manifest_story["hsk_level"]
    title_zh = manifest_story["title_zh"]

    Map.get(index.by_cover, cover) ||
      Map.get(index.by_title_level, {level, title_zh})
  end

  defp load_published_stories_index(language) do
    tokens_query = from t in Token, order_by: t.position, preload: [:dictionary_entry]
    sentences_query = from s in Sentence, order_by: s.position, preload: [tokens: ^tokens_query]

    chapters_query =
      from c in Chapter, order_by: c.position, preload: [sentences: ^sentences_query]

    stories =
      Repo.all(
        from s in Story,
          where: s.source == "seed" and s.status == "published" and s.language_code == ^language,
          preload: [chapters: ^chapters_query]
      )

    %{
      by_cover:
        stories
        |> Enum.filter(&(is_binary(&1.cover_image_url) and &1.cover_image_url != ""))
        |> Map.new(&{&1.cover_image_url, &1}),
      by_title_level:
        stories
        |> Enum.sort_by(& &1.id)
        |> Enum.reduce(%{}, fn story, acc ->
          Map.put_new(acc, {story.hsk_level, story.title_zh}, story)
        end)
    }
  end

  defp db_fingerprint(language) do
    stories =
      Repo.one(
        from s in Story,
          where: s.source == "seed" and s.language_code == ^language,
          select: {count(s.id), max(s.updated_at)}
      )

    chapters =
      Repo.one(
        from c in Chapter,
          join: s in Story,
          on: s.id == c.story_id,
          where: s.source == "seed" and s.language_code == ^language,
          select: {count(c.id), max(c.updated_at)}
      )

    sentences =
      Repo.one(
        from s in Sentence,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: st in Story,
          on: st.id == c.story_id,
          where: st.source == "seed" and st.language_code == ^language,
          select: {count(s.id), max(s.updated_at)}
      )

    tokens =
      Repo.one(
        from t in Token,
          join: s in Sentence,
          on: s.id == t.sentence_id,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: st in Story,
          on: st.id == c.story_id,
          where: st.source == "seed" and st.language_code == ^language,
          select: {count(t.id), max(t.id)}
      )

    {stories, chapters, sentences, tokens}
  end

  defp dictionary_fingerprint(language) do
    file_fingerprint =
      case File.stat(ContentIds.hsk_path(language)) do
        {:ok, %File.Stat{mtime: mtime, size: size}} -> {mtime, size}
        _ -> nil
      end

    {count, max_id} =
      Repo.one(
        from d in DictionaryEntry,
          where: d.language_code == ^language,
          select: {count(d.id), max(d.id)}
      )

    db_fingerprint = {count, max_id || 0}

    {file_fingerprint, db_fingerprint}
  end

  defp increment_counter(key) do
    :persistent_term.put(key, :persistent_term.get(key, 0) + 1)
  end

  defp digest(binary) do
    :crypto.hash(:sha256, binary)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end
end
