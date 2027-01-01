defmodule LanguageApp.Content.SeedManifest do
  @moduledoc """
  Reads, writes, and restores the seed story manifest
  (`priv/repo/seed_data/stories.json`).

  The manifest contains everything needed to restore seed content without
  paid API calls: story metadata, chapters, sentences, tokens (with char
  offsets and timings plus dictionary lookup keys), storage keys for audio and
  cover assets, and verification metadata. `priv/repo/seeds.exs` imports HSK
  first and then calls `restore!/2`.

  ## Restoration semantics

  Story records are matched to existing rows by `source: "seed"` and
  `cover_image_url` (the stable `seed/covers/<slug>.svg` key), falling back to
  `(hsk_level, title_zh)`. Existing chapters (and cascaded sentences/tokens)
  are deleted and rebuilt from the manifest, so running restore repeatedly is
  idempotent and keeps the story id stable. Tokens are linked to dictionary
  entries by `(simplified, pinyin)`, so dictionary row ids need not match the
  machine that generated the manifest.

  Two restore modes are available:

    * `restore!/2` - rebuilds every story in the manifest (used by local
      `mix setup` / `mix ecto.reset` via `priv/repo/seeds.exs`).
    * `restore_missing!/2` - restores only stories not already present in the
      database and leaves existing stories, chapters, sentences, tokens, users
      and user progress untouched. Intended for production boot sync via
      `LanguageApp.Release.setup/0`.
  """

  import Ecto.Query

  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Story}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.DictionaryEntry

  @default_path "priv/repo/seed_data/stories.json"
  @schema_version 1

  @doc "Default manifest path for a language relative to the project root."
  def default_path(language \\ "zh")

  def default_path(language) when language in ["ru", :ru],
    do: "priv/repo/seed_data/ru/stories.json"

  def default_path(language) when language in ["es", :es],
    do: "priv/repo/seed_data/es/stories.json"

  def default_path(language) when language in ["fr", :fr],
    do: "priv/repo/seed_data/fr/stories.json"

  def default_path(_), do: @default_path

  @doc "Manifest schema version."
  def schema_version, do: @schema_version

  @doc "Returns an empty manifest map with schema metadata."
  @spec empty(map()) :: map()
  def empty(meta \\ %{}) do
    base = %{
      "schema_version" => @schema_version,
      "generator" => "mix content.generate_stories",
      "generated_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "attribution" => LanguageApp.Content.HskImport.attribution_summary(),
      "stories" => []
    }

    Map.merge(base, Map.new(meta))
  end

  @doc "Loads a manifest JSON file. Returns `{:ok, map}` or `{:error, reason}`."
  @spec load(String.t()) :: {:ok, map()} | {:error, term()}
  def load(path \\ @default_path) do
    case File.read(path) do
      {:ok, binary} ->
        case Jason.decode(binary) do
          {:ok, %{"stories" => stories} = manifest} when is_list(stories) ->
            {:ok, manifest}

          {:ok, _} ->
            {:error, {:invalid_manifest, path}}

          {:error, reason} ->
            {:error, {:invalid_json, reason}}
        end

      {:error, :enoent} ->
        {:error, :enoent}

      {:error, reason} ->
        {:error, {:file_read_failed, reason}}
    end
  end

  @doc "Loads a manifest or returns an empty one when the file does not exist."
  @spec load_or_empty(String.t()) :: {:ok, map()} | {:error, term()}
  def load_or_empty(path \\ @default_path) do
    case load(path) do
      {:ok, manifest} -> {:ok, manifest}
      {:error, :enoent} -> {:ok, empty()}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Loads a manifest, raising on error."
  @spec load!(String.t()) :: map()
  def load!(path \\ @default_path) do
    case load(path) do
      {:ok, manifest} -> manifest
      {:error, reason} -> raise "could not load seed manifest #{path}: #{inspect(reason)}"
    end
  end

  @doc """
  Saves a manifest map to `path` (pretty JSON), creating parent directories.

  Story order is preserved exactly as given because mobile content IDs encode
  each story's 1-based position in this list (`LanguageApp.MobileAPI.ContentIds`).
  Never sort or reorder existing manifest stories; add new stories at the end
  with `upsert_story/3`. Top-level metadata (story counts, attribution,
  generated_at) is refreshed.
  """
  @spec save!(map(), String.t()) :: :ok
  def save!(manifest, path \\ @default_path) when is_map(manifest) do
    manifest =
      manifest
      |> Map.put("schema_version", @schema_version)
      |> Map.put(
        "generated_at",
        DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      )
      |> Map.put("stories", Map.get(manifest, "stories", []))
      |> Map.put("story_count", length(Map.get(manifest, "stories", [])))
      |> Map.put("stories_by_level", count_by_level(Map.get(manifest, "stories", [])))

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(manifest, pretty: true) <> "\n")
    :ok
  end

  @doc """
  Inserts or replaces a story while preserving manifest order.

  Existing stories are matched by the keys in `:match` (default `["slug"]`);
  matching keys must be non-empty strings. The first match is replaced in
  place (and any later duplicate matches are removed) so its mobile story ID
  stays stable. A story with no existing match is appended to the end. This is
  the only supported way to add stories to a seed manifest after initial
  creation.
  """
  @spec upsert_story([map()], map(), keyword()) :: [map()]
  def upsert_story(stories, story, opts \\ []) when is_list(stories) and is_map(story) do
    match_keys = Keyword.get(opts, :match, ["slug"])

    unless is_list(match_keys) and match_keys != [] and Enum.all?(match_keys, &is_binary/1) do
      raise ArgumentError, "upsert_story/3 :match must be a non-empty list of string keys"
    end

    index =
      Enum.find_index(stories, fn existing ->
        story_matches?(existing, story, match_keys)
      end)

    case index do
      nil ->
        stories ++ [story]

      index ->
        stories
        |> Enum.with_index()
        |> Enum.flat_map(fn {existing, current_index} ->
          cond do
            current_index == index -> [story]
            story_matches?(existing, story, match_keys) -> []
            true -> [existing]
          end
        end)
    end
  end

  defp story_matches?(existing, story, match_keys) do
    Enum.all?(match_keys, fn key ->
      story_match_value(existing, key) == story_match_value(story, key)
    end)
  end

  defp story_match_value(story, "hsk_level"), do: story_int(story, "hsk_level", nil)
  defp story_match_value(story, key), do: story_get(story, key)

  @doc "Counts stories per HSK level."
  def count_by_level(stories) when is_list(stories) do
    stories
    |> Enum.reduce(%{}, fn story, acc ->
      level = story_int(story, "hsk_level", 0)
      Map.update(acc, Integer.to_string(level), 1, &(&1 + 1))
    end)
  end

  @doc """
  Restores all stories in a manifest into the database.

  Accepts a manifest map or a path. Returns a summary map
  `%{stories: n, chapters: n, sentences: n, tokens: n}`. Raises on missing
  dictionary entries or changeset errors so seed failures are loud.
  """
  @spec restore!(map() | String.t(), keyword()) :: map()
  def restore!(manifest_or_path, opts \\ [])

  def restore!(path, opts) when is_binary(path) do
    restore!(load!(path), opts)
  end

  def restore!(%{"stories" => stories} = manifest, opts) when is_list(stories) do
    language = manifest_language(manifest, opts)
    explicit_entry_map = Keyword.get(opts, :entry_map)
    entry_maps = entry_maps_for(stories, language, explicit_entry_map)

    try do
      {stats, _claimed} =
        Enum.reduce(
          stories,
          {%{stories: 0, chapters: 0, sentences: 0, tokens: 0}, MapSet.new()},
          fn story, {acc, claimed} ->
            resolved_language = story_attrs(story, language).language_code || language
            entry_map = explicit_entry_map || Map.fetch!(entry_maps, resolved_language)

            restored =
              restore_story(story,
                entry_map: entry_map,
                language: resolved_language,
                claimed_story_ids: claimed
              )

            counts = content_counts(restored.id)

            {%{
               stories: acc.stories + 1,
               chapters: acc.chapters + counts.chapters,
               sentences: acc.sentences + counts.sentences,
               tokens: acc.tokens + counts.tokens
             }, MapSet.put(claimed, restored.id)}
          end
        )

      stats
    after
      LanguageApp.MobileAPI.ContentIds.reset()
    end
  end

  def restore!(_other, _opts),
    do: raise("invalid seed manifest: expected a map with a stories list")

  @doc """
  Restores only the manifest stories that are missing from the database.

  Existing seed stories (matched with the same logic as `restore!/2`: `source:
  "seed"` plus `cover_image_url`, falling back to `hsk_level` + `title_zh`)
  are skipped without updating the story or rebuilding its chapters, sentences
  or tokens. Users, reading progress, vocabulary progress and settings are
  never modified. Missing stories are inserted/restored transactionally with
  the same loud failure behavior as `restore!/2`; a failing story is rolled
  back and leaves existing data untouched.

  Returns a stats map:

      %{
        stories: restored_story_count,
        chapters: restored_chapter_count,
        sentences: restored_sentence_count,
        tokens: restored_token_count,
        skipped: existing_story_count_skipped,
        existing: existing_story_count_skipped
      }

  `:skipped` and `:existing` are aliases for the number of manifest stories
  that already existed and were left untouched.
  """
  @spec restore_missing!(map() | String.t(), keyword()) :: map()
  def restore_missing!(manifest_or_path, opts \\ [])

  def restore_missing!(path, opts) when is_binary(path) do
    restore_missing!(load!(path), opts)
  end

  def restore_missing!(%{"stories" => stories} = manifest, opts) when is_list(stories) do
    language = manifest_language(manifest, opts)
    explicit_entry_map = Keyword.get(opts, :entry_map)
    entry_maps = entry_maps_for(stories, language, explicit_entry_map)

    initial = %{
      stories: 0,
      chapters: 0,
      sentences: 0,
      tokens: 0,
      skipped: 0,
      existing: 0
    }

    try do
      {stats, _claimed} =
        Enum.reduce(stories, {initial, MapSet.new()}, fn story, {acc, claimed} ->
          attrs = story_attrs(story, language)
          resolved_language = attrs.language_code || language
          entry_map = explicit_entry_map || Map.fetch!(entry_maps, resolved_language)
          existing = find_existing_story(attrs, claimed)

          if existing do
            restore_word_audio_for_existing!(story, entry_map)

            {%{acc | skipped: acc.skipped + 1, existing: acc.existing + 1},
             MapSet.put(claimed, existing.id)}
          else
            restored =
              restore_story(story,
                entry_map: entry_map,
                language: resolved_language,
                claimed_story_ids: claimed
              )

            counts = content_counts(restored.id)

            {%{
               acc
               | stories: acc.stories + 1,
                 chapters: acc.chapters + counts.chapters,
                 sentences: acc.sentences + counts.sentences,
                 tokens: acc.tokens + counts.tokens
             }, MapSet.put(claimed, restored.id)}
          end
        end)

      stats
    after
      LanguageApp.MobileAPI.ContentIds.reset()
    end
  end

  def restore_missing!(_other, _opts),
    do: raise("invalid seed manifest: expected a map with a stories list")

  @doc """
  Restores (upserts) a single story manifest record inside a database
  transaction. Returns the `%Story{}` struct (chapters not preloaded).

  On any failure (missing dictionary entry, invalid changeset, etc.) the
  transaction is rolled back so existing published content is left untouched,
  and a descriptive `RuntimeError` is raised.
  """
  @spec restore_story(map(), keyword()) :: Story.t()
  def restore_story(story, opts \\ []) when is_map(story) do
    language = Keyword.get(opts, :language) || map_get(story, "language", nil) || "zh"
    entry_map = Keyword.get_lazy(opts, :entry_map, fn -> dictionary_entry_map(language) end)
    claimed = Keyword.get(opts, :claimed_story_ids, MapSet.new())

    case Repo.transaction(fn -> do_restore_story(story, entry_map, language, claimed) end) do
      {:ok, story_struct} ->
        story_struct

      {:error, message} when is_binary(message) ->
        raise message

      {:error, reason} ->
        raise "could not restore story: #{inspect(reason)}"
    end
  end

  defp do_restore_story(story, entry_map, language, claimed) do
    attrs = story_attrs(story, language)
    title_zh = attrs.title_zh
    existing = find_existing_story(attrs, claimed)

    story_struct =
      case existing do
        %Story{} = row ->
          case Library.system_update_story(row, attrs) do
            {:ok, updated} ->
              updated

            {:error, changeset} ->
              Repo.rollback("could not update story #{title_zh}: #{inspect(changeset.errors)}")
          end

        nil ->
          case Library.system_create_story(attrs) do
            {:ok, created} ->
              created

            {:error, changeset} ->
              Repo.rollback("could not create story #{title_zh}: #{inspect(changeset.errors)}")
          end
      end

    # Rebuild children from scratch (idempotent): delete chapters cascades to
    # sentences and tokens via foreign keys. All mutations happen inside the
    # surrounding transaction so failures roll back to the previous state.
    Repo.delete_all(from c in Chapter, where: c.story_id == ^story_struct.id)

    chapters = story_get(story, "chapters") || []

    chapters
    |> Enum.with_index()
    |> Enum.each(fn {chapter, chapter_idx} ->
      position = map_get(chapter, "position", chapter_idx)

      chapter_attrs = %{
        position: position,
        title_zh: blank_or(map_str(chapter, "title_zh"), map_str(chapter, "title_target")),
        title_en: blank_or(map_str(chapter, "title_en"), map_str(chapter, "title_translation")),
        audio_url: map_nil_str(chapter, "audio_url"),
        audio_duration_ms: map_get(chapter, "audio_duration_ms", nil)
      }

      chapter_struct =
        case Library.create_chapter(story_struct.id, chapter_attrs) do
          {:ok, created} ->
            created

          {:error, changeset} ->
            Repo.rollback("could not create chapter #{position}: #{inspect(changeset.errors)}")
        end

      sentences = map_get(chapter, "sentences", []) || []

      sentences
      |> Enum.with_index()
      |> Enum.each(fn {sentence, sentence_idx} ->
        sentence_position = map_get(sentence, "position", sentence_idx)
        sentence_tokens = map_get(sentence, "tokens", []) || []

        sentence_hsk_level =
          Library.sentence_hsk_level_from_levels(
            Enum.map(sentence_tokens, &map_get(&1, "hsk_level", nil)),
            attrs.hsk_level
          )

        sentence_attrs = %{
          position: sentence_position,
          hsk_level: sentence_hsk_level,
          zh_text: blank_or(map_str(sentence, "zh_text"), map_str(sentence, "text")),
          pinyin: blank_or(map_str(sentence, "pinyin"), map_str(sentence, "reading")),
          en_text: blank_or(map_str(sentence, "en_text"), map_str(sentence, "translation")),
          speaker: speaker_str(sentence),
          audio_url: map_nil_str(sentence, "audio_url"),
          english_audio_url: map_nil_str(sentence, "english_audio_url"),
          audio_start_ms: map_get(sentence, "audio_start_ms", nil),
          audio_end_ms: map_get(sentence, "audio_end_ms", nil)
        }

        sentence_struct =
          case Library.create_sentence(chapter_struct.id, sentence_attrs) do
            {:ok, created} ->
              created

            {:error, changeset} ->
              Repo.rollback(
                "could not create sentence #{sentence_position}: #{inspect(changeset.errors)}"
              )
          end

        tokens = map_get(sentence, "tokens", []) || []

        tokens
        |> Enum.with_index()
        |> Enum.each(fn {token, token_idx} ->
          token_position = map_get(token, "position", token_idx)
          dictionary_entry_id = resolve_entry_id(token, entry_map)

          token_attrs = %{
            position: token_position,
            surface: map_str(token, "surface"),
            lemma: map_get(token, "lemma", nil),
            dictionary_entry_id: dictionary_entry_id,
            pinyin: blank_or(map_str(token, "pinyin"), map_str(token, "reading")),
            hsk_level: map_get(token, "hsk_level", nil) || map_get(token, "level", nil),
            char_start: map_get(token, "char_start", 0),
            char_end: map_get(token, "char_end", 0),
            start_ms: map_get(token, "start_ms", nil),
            end_ms: map_get(token, "end_ms", nil)
          }

          case Library.create_token(sentence_struct.id, token_attrs) do
            {:ok, _} ->
              :ok

            {:error, changeset} ->
              Repo.rollback(
                "could not create token #{token_position} in sentence #{sentence_position}: #{inspect(changeset.errors)}"
              )
          end
        end)
      end)
    end)

    restore_word_audio!(story, entry_map)

    story_struct
  end

  defp restore_word_audio_for_existing!(story, entry_map) do
    case Repo.transaction(fn -> restore_word_audio!(story, entry_map) end) do
      {:ok, _result} ->
        :ok

      {:error, message} when is_binary(message) ->
        raise message

      {:error, reason} ->
        raise "could not restore word audio: #{inspect(reason)}"
    end
  end

  defp restore_word_audio!(story, entry_map) do
    story
    |> story_get("word_audio")
    |> case do
      words when is_list(words) -> words
      _ -> []
    end
    |> Enum.each(fn word ->
      simplified = map_str(word, "simplified")
      pinyin = map_str(word, "pinyin")
      audio_url = map_nil_str(word, "audio_url")

      if simplified != "" and is_binary(audio_url) do
        case Map.fetch(entry_map, {simplified, pinyin}) do
          {:ok, entry_id} ->
            case Repo.get(DictionaryEntry, entry_id) do
              nil ->
                :ok

              %DictionaryEntry{audio_url: ^audio_url} ->
                :ok

              %DictionaryEntry{} = entry ->
                case Vocabulary.update_dictionary_entry(entry, %{audio_url: audio_url}) do
                  {:ok, _entry} ->
                    :ok

                  {:error, changeset} ->
                    Repo.rollback(
                      "could not update word audio for #{simplified}: #{inspect(changeset.errors)}"
                    )
                end
            end

          :error ->
            :ok
        end
      end
    end)
  end

  @doc "Builds a `%{ {simplified, pinyin} => id }` lookup from the database."
  @spec dictionary_entry_map(String.t()) :: %{{String.t(), String.t()} => integer()}
  def dictionary_entry_map(language \\ "zh") do
    Repo.all(
      from d in DictionaryEntry,
        where: d.language_code == ^language,
        select: {d.simplified, d.pinyin, d.id}
    )
    |> Map.new(fn {simplified, pinyin, id} -> {{simplified, pinyin}, id} end)
  end

  defp manifest_language(manifest, opts) do
    Keyword.get(opts, :language) || map_get(manifest, "language", nil) || "zh"
  end

  ## Internal

  defp story_attrs(story, language) do
    level = story_int(story, "hsk_level", story_int(story, "level", 1))
    cover_key = story_str(story, "cover_image_url")
    resolved_language = map_str(story, "language") |> non_blank_language(language)

    %{
      language_code: resolved_language,
      title_zh: story_str(story, "title_zh") |> blank_or(story_str(story, "title_target")),
      title_en: story_str(story, "title_en"),
      description: story_str(story, "description"),
      hsk_level: level,
      cover_image_url: if(cover_key == "", do: nil, else: cover_key),
      status: story_str(story, "status", "published"),
      source: "seed",
      verification_status: story_str(story, "verification_status", "passed"),
      verification_notes: story_str(story, "verification_notes"),
      verified_at: parse_datetime(story_get(story, "verified_at")),
      published_at: parse_datetime(story_get(story, "published_at")),
      cast: story_cast(story)
    }
  end

  defp story_cast(story) do
    case map_get(story, "cast", nil) do
      %{} = cast -> cast
      _ -> nil
    end
  end

  defp speaker_str(sentence) do
    case map_get(sentence, "speaker", nil) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> "narrator"
          trimmed -> trimmed
        end

      _ ->
        "narrator"
    end
  end

  defp content_counts(story_id) do
    case Library.get_story_with_content(story_id) do
      nil ->
        %{chapters: 0, sentences: 0, tokens: 0}

      full ->
        %{
          chapters: length(full.chapters),
          sentences: full.chapters |> Enum.map(&length(&1.sentences)) |> Enum.sum(),
          tokens:
            full.chapters
            |> Enum.flat_map(& &1.sentences)
            |> Enum.map(&length(&1.tokens))
            |> Enum.sum()
        }
    end
  end

  defp find_existing_story(attrs, claimed) do
    cover = attrs.cover_image_url
    language = attrs.language_code || "zh"

    by_cover =
      if is_binary(cover) and cover != "" do
        Repo.all(
          from s in Story,
            where:
              s.source == "seed" and s.language_code == ^language and
                s.cover_image_url == ^cover,
            order_by: s.id
        )
        |> Enum.find(&(not MapSet.member?(claimed, &1.id)))
      end

    fallback_query =
      from s in Story,
        where:
          s.source == "seed" and s.language_code == ^language and
            s.hsk_level == ^attrs.hsk_level and s.title_zh == ^attrs.title_zh,
        order_by: s.id

    fallback_query =
      if is_binary(cover) and cover != "" do
        where(
          fallback_query,
          [s],
          is_nil(s.cover_image_url) or s.cover_image_url == ^cover
        )
      else
        where(fallback_query, [s], is_nil(s.cover_image_url))
      end

    by_cover ||
      Repo.all(fallback_query)
      |> Enum.find(&(not MapSet.member?(claimed, &1.id)))
  end

  defp entry_maps_for(_stories, _fallback_language, explicit_entry_map)
       when not is_nil(explicit_entry_map),
       do: %{}

  defp entry_maps_for(stories, fallback_language, nil) do
    stories
    |> Enum.map(fn story ->
      story_attrs(story, fallback_language).language_code || fallback_language
    end)
    |> Enum.uniq()
    |> Map.new(fn language -> {language, dictionary_entry_map(language)} end)
  end

  defp non_blank_language(value, fallback) when is_binary(value) do
    case String.trim(value) do
      "" -> fallback
      trimmed -> trimmed
    end
  end

  defp non_blank_language(_, fallback), do: fallback

  defp blank_or("", fallback), do: fallback
  defp blank_or(nil, fallback), do: fallback
  defp blank_or(value, _fallback), do: value

  defp resolve_entry_id(token, entry_map) do
    simplified = map_get(token, "dictionary_simplified", nil)
    pinyin = map_get(token, "dictionary_pinyin", nil)

    cond do
      is_binary(simplified) and is_binary(pinyin) ->
        case Map.fetch(entry_map, {simplified, pinyin}) do
          {:ok, id} ->
            id

          :error ->
            Repo.rollback(
              "dictionary entry not found for token #{inspect(simplified)} (#{inspect(pinyin)}); import HSK dictionary first (mix content.import_hsk)"
            )
        end

      true ->
        # Unknown token (dictionary_entry_id nil in manifest) - allowed by schema.
        nil
    end
  end

  defp parse_datetime(nil), do: nil

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> dt
      {:error, _} -> nil
    end
  end

  defp parse_datetime(%DateTime{} = dt), do: dt
  defp parse_datetime(_), do: nil

  defp story_int(story, key, default) do
    case story_get(story, key) do
      value when is_integer(value) ->
        value

      value when is_binary(value) ->
        case Integer.parse(value) do
          {int, _} -> int
          :error -> default
        end

      _ ->
        default
    end
  end

  defp story_str(story, key, default \\ "") do
    case story_get(story, key) do
      value when is_binary(value) -> value
      _ -> default
    end
  end

  defp story_get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp map_get(map, key, default) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, nil} -> default
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key), default)
    end
  end

  defp map_str(map, key, default \\ "") do
    case map_get(map, key, default) do
      value when is_binary(value) -> value
      _ -> default
    end
  end

  defp map_nil_str(map, key) do
    case map_get(map, key, nil) do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp safe_atom("title_zh"), do: :title_zh
  defp safe_atom("title_en"), do: :title_en
  defp safe_atom("description"), do: :description
  defp safe_atom("hsk_level"), do: :hsk_level
  defp safe_atom("cover_image_url"), do: :cover_image_url
  defp safe_atom("status"), do: :status
  defp safe_atom("verification_status"), do: :verification_status
  defp safe_atom("verification_notes"), do: :verification_notes
  defp safe_atom("verified_at"), do: :verified_at
  defp safe_atom("published_at"), do: :published_at
  defp safe_atom("slug"), do: :slug
  defp safe_atom("chapters"), do: :chapters
  defp safe_atom("sentences"), do: :sentences
  defp safe_atom("tokens"), do: :tokens
  defp safe_atom("position"), do: :position
  defp safe_atom("audio_url"), do: :audio_url
  defp safe_atom("word_audio"), do: :word_audio
  defp safe_atom("simplified"), do: :simplified
  defp safe_atom("english_audio_url"), do: :english_audio_url
  defp safe_atom("audio_duration_ms"), do: :audio_duration_ms
  defp safe_atom("zh_text"), do: :zh_text
  defp safe_atom("pinyin"), do: :pinyin
  defp safe_atom("en_text"), do: :en_text
  defp safe_atom("speaker"), do: :speaker
  defp safe_atom("cast"), do: :cast
  defp safe_atom("characters"), do: :characters
  defp safe_atom("voices"), do: :voices
  defp safe_atom("audio_start_ms"), do: :audio_start_ms
  defp safe_atom("audio_end_ms"), do: :audio_end_ms
  defp safe_atom("surface"), do: :surface
  defp safe_atom("dictionary_simplified"), do: :dictionary_simplified
  defp safe_atom("dictionary_pinyin"), do: :dictionary_pinyin
  defp safe_atom("char_start"), do: :char_start
  defp safe_atom("char_end"), do: :char_end
  defp safe_atom("start_ms"), do: :start_ms
  defp safe_atom("end_ms"), do: :end_ms
  defp safe_atom(_), do: nil
end
