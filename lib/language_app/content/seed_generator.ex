defmodule LanguageApp.Content.SeedGenerator do
  import Ecto.Query

  @moduledoc """
  Batch orchestrator behind `mix content.generate_stories`.

  For each requested HSK level and story index, runs
  `LanguageApp.Content.Pipeline.generate_story/2` for the real story (LLM +
  deterministic validation + AI verifier + TTS + cover), persists it into the
  database (`source: "seed"`), and saves the seed manifest
  (`priv/repo/seed_data/stories.json`) after every successful story so partial
  progress is never lost.

  Idempotency:

    * Without `force: true`, a level that already has `count` stories in the
      manifest is skipped (no API calls); missing story slots are generated.
    * With `force: true`, slots `1..count` for the requested levels are
      regenerated. Slugs are stable (`hsk<level>-<index>`), so manifest entries,
      storage keys and database rows are replaced in place.
    * With `add: N`, the next `N` sequential slots after the highest existing
      `hsk<level>-<index>` in the manifest are generated for each requested
      level, preserving every existing manifest entry. `:add` takes precedence
      over `:count`/`:force`.

  Options:

    * `:levels` - list of integers 1..9 (default `1..9`)
    * `:count` - stories per level (default 1)
    * `:force` - regenerate existing slots (default false)
    * `:add` - add N new sequential slots per level (default nil; e.g. `add: 1`)
    * `:manifest_path` - manifest path (default `SeedManifest.default_path/0`)
    * `:progress` - `fn message -> ... end` callback for progress output
    * `:persist_db` - restore each story into the database (default true)
    * `:save_manifest` - write manifest after each story (default true)
    * `:auto_import_hsk` - import HSK automatically when dictionary is empty
      (default true)
    * `:pipeline_opts` - extra options passed to `Pipeline.generate_story/2`
      (e.g. test adapters, concurrency)
  """

  alias LanguageApp.Content.{HskImport, Pipeline, RussianImport, SeedManifest}
  alias LanguageApp.Languages
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @type result :: %{
          manifest: map(),
          manifest_path: String.t(),
          results: [map()],
          generated: non_neg_integer(),
          skipped: non_neg_integer(),
          failed: non_neg_integer()
        }

  @doc "Runs batch generation and returns a summary."
  @spec generate(keyword()) :: result()
  def generate(opts \\ []) do
    language = Keyword.get(opts, :language, "zh")
    levels = Keyword.get(opts, :levels, Languages.levels(language))
    count = Keyword.get(opts, :count, 1)
    force = Keyword.get(opts, :force, false)
    add = normalize_add!(Keyword.get(opts, :add))
    manifest_path = Keyword.get(opts, :manifest_path, SeedManifest.default_path(language))
    progress = Keyword.get(opts, :progress, fn _ -> :ok end)
    pipeline_opts = Keyword.get(opts, :pipeline_opts, []) |> Keyword.put_new(:language, language)
    opts = Keyword.put(opts, :language, language)

    ensure_dictionary!(opts, progress)
    tokenizer = Languages.tokenizer(language)
    index = Keyword.get_lazy(pipeline_opts, :dictionary_index, fn -> tokenizer.load_index() end)
    entry_map = SeedManifest.dictionary_entry_map(language)
    manifest = load_manifest!(manifest_path)
    manifest = Map.put_new(manifest, "language", language)

    initial_stories = manifest["stories"] || []

    {stories, results} =
      Enum.reduce(levels, {initial_stories, []}, fn level, {stories_acc, results_acc} ->
        generate_for_level(
          level,
          count,
          force,
          add,
          stories_acc,
          results_acc,
          manifest,
          manifest_path,
          entry_map,
          pipeline_opts ++ [dictionary_index: index],
          opts,
          progress
        )
      end)

    manifest = Map.put(manifest, "stories", stories)

    if Keyword.get(opts, :save_manifest, true) do
      SeedManifest.save!(manifest, manifest_path)
    end

    %{
      manifest: manifest,
      manifest_path: manifest_path,
      results: results,
      generated: Enum.count(results, &(&1.status == :generated)),
      skipped: Enum.count(results, &(&1.status == :skipped)),
      failed: Enum.count(results, &(&1.status == :failed))
    }
  end

  @doc """
  Returns the highest numeric slot index for `hsk<level>-<index>` in the given
  stories list or manifest map (0 when none exist).
  """
  @spec next_index([map()] | map(), 1..9) :: non_neg_integer()
  def next_index(manifest_or_stories, level, language \\ "zh") when is_integer(level) do
    prefix = slug_prefix(language)
    regex = ~r/^#{prefix}#{level}-(\d+)$/

    manifest_or_stories
    |> stories_list()
    |> Enum.flat_map(fn story ->
      case story_str(story, "slug") do
        slug when is_binary(slug) ->
          case Regex.run(regex, slug, capture: :all_but_first) do
            [digits] ->
              case Integer.parse(digits) do
                {index, ""} -> [index]
                _ -> []
              end

            _ ->
              []
          end

        _ ->
          []
      end
    end)
    |> Enum.max(fn -> 0 end)
  end

  @doc """
  Returns the next `add` sequential slugs (`hsk<level>-<index>`) after the
  highest existing slot index for `level` in the stories list or manifest map.
  """
  @spec next_slot_slugs([map()] | map(), 1..9, non_neg_integer()) :: [String.t()]
  def next_slot_slugs(manifest_or_stories, level, add, language \\ "zh")
      when is_integer(level) and is_integer(add) and add >= 0 do
    start = next_index(manifest_or_stories, level, language) + 1

    if add == 0 do
      []
    else
      prefix = slug_prefix(language)
      for index <- start..(start + add - 1), do: "#{prefix}#{level}-#{index}"
    end
  end

  ## Internal

  defp stories_list(%{"stories" => stories}) when is_list(stories), do: stories
  defp stories_list(stories) when is_list(stories), do: stories

  defp normalize_add!(nil), do: nil
  defp normalize_add!(value) when is_integer(value) and value >= 0, do: value

  defp normalize_add!(other) do
    raise ArgumentError, ":add must be a non-negative integer, got: #{inspect(other)}"
  end

  defp generate_for_level(
         level,
         count,
         force,
         add,
         stories_acc,
         results_acc,
         manifest,
         manifest_path,
         entry_map,
         pipeline_opts,
         opts,
         progress
       ) do
    language = Keyword.get(opts, :language, "zh")
    existing = Enum.filter(stories_acc, &(story_int(&1, "hsk_level") == level))
    existing_slugs = MapSet.new(existing, &story_str(&1, "slug"))

    {stories_acc, results_acc, tasks} =
      cond do
        is_integer(add) ->
          tasks =
            stories_acc
            |> next_slot_slugs(level, add, language)
            |> Enum.reject(&MapSet.member?(existing_slugs, &1))
            |> Enum.map(fn slug -> %{level: level, slug: slug} end)

          {stories_acc, results_acc, tasks}

        not force and MapSet.size(existing_slugs) >= count ->
          results =
            existing
            |> Enum.sort_by(&story_str(&1, "slug"))
            |> Enum.map(fn story ->
              slug = story_str(story, "slug")

              progress.(
                "#{LanguageApp.Languages.level_label(language, level)}: skipping #{slug} (already in manifest)"
              )

              %{level: level, slug: slug, status: :skipped}
            end)

          {stories_acc, results_acc ++ results, []}

        true ->
          Enum.reduce(Enum.to_list(1..count), {stories_acc, results_acc, []}, fn index,
                                                                                 {stories,
                                                                                  results, tasks} ->
            slug = "#{slug_prefix(language)}#{level}-#{index}"

            if not force and MapSet.member?(existing_slugs, slug) do
              progress.(
                "#{LanguageApp.Languages.level_label(language, level)}: skipping #{slug} (already in manifest)"
              )

              {stories, results ++ [%{level: level, slug: slug, status: :skipped}], tasks}
            else
              {stories, results, tasks ++ [%{level: level, slug: slug}]}
            end
          end)
      end

    if tasks == [] do
      {stories_acc, results_acc}
    else
      story_concurrency = Keyword.get(opts, :story_concurrency, 1)
      base_tts = Keyword.get(pipeline_opts, :tts_concurrency, 4)

      per_story_tts =
        if story_concurrency > 1 do
          max(1, div(base_tts, story_concurrency))
        else
          base_tts
        end

      task_opts = Keyword.put(pipeline_opts, :tts_concurrency, per_story_tts)
      index = Keyword.get(task_opts, :dictionary_index)

      outcomes =
        tasks
        |> Task.async_stream(
          fn %{level: task_level, slug: slug} ->
            progress.(
              "#{LanguageApp.Languages.level_label(language, task_level)}: generating #{slug} ..."
            )

            story_opts =
              task_opts
              |> Keyword.put(:slug, slug)
              |> Keyword.put(:dictionary_index, index)
              |> Keyword.put(:language, language)

            Pipeline.generate_story(task_level, story_opts)
          end,
          max_concurrency: story_concurrency,
          timeout: :infinity,
          ordered: true
        )
        |> Enum.to_list()

      tasks
      |> Enum.zip(outcomes)
      |> Enum.reduce({stories_acc, results_acc}, fn {task, outcome}, {stories, results} ->
        level = task.level
        slug = task.slug

        result =
          case outcome do
            {:ok, pipeline_result} ->
              pipeline_result

            {:exit, reason} ->
              {:error,
               %{stage: :task_exit, reason: reason, attempts: [], errors: nil, verification: nil}}
          end

        case result do
          {:ok, record} ->
            record = Map.put(record, "slug", slug)

            case persist_story(record, entry_map, opts) do
              :ok ->
                new_stories = replace_story(stories, record)

                if Keyword.get(opts, :save_manifest, true) do
                  SeedManifest.save!(Map.put(manifest, "stories", new_stories), manifest_path)
                end

                progress.(
                  "#{LanguageApp.Languages.level_label(language, level)}: generated #{slug} — \"#{record["title_zh"]}\" " <>
                    "(#{length(record["chapters"])} chapters, score #{get_in(record, ["verification", "score"])})"
                )

                {new_stories,
                 results ++
                   [
                     %{
                       level: level,
                       slug: slug,
                       status: :generated,
                       title_zh: record["title_zh"],
                       attempts: get_in(record, ["generation", "attempts"]),
                       score: get_in(record, ["verification", "score"])
                     }
                   ]}

              {:error, reason} ->
                progress.(
                  "#{LanguageApp.Languages.level_label(language, level)}: FAILED to persist #{slug}: #{inspect(reason)}"
                )

                {stories,
                 results ++
                   [%{level: level, slug: slug, status: :failed, stage: :persist, reason: reason}]}
            end

          {:error, failure} ->
            progress.(
              "#{LanguageApp.Languages.level_label(language, level)}: FAILED #{slug} at #{failure.stage}: #{format_failure(failure)}"
            )

            {stories, results ++ [%{level: level, slug: slug, status: :failed, failure: failure}]}
        end
      end)
    end
  end

  defp persist_story(record, entry_map, opts) do
    if Keyword.get(opts, :persist_db, true) do
      try do
        SeedManifest.restore_story(record,
          entry_map: entry_map,
          language: Keyword.get(opts, :language, "zh")
        )

        :ok
      rescue
        error -> {:error, {:restore_failed, Exception.message(error)}}
      end
    else
      :ok
    end
  end

  defp replace_story(stories, record) do
    slug = story_str(record, "slug")
    level = story_int(record, "hsk_level")

    filtered =
      Enum.reject(stories, fn story ->
        story_str(story, "slug") == slug and story_int(story, "hsk_level") == level
      end)

    SeedManifest.sort_stories(filtered ++ [record])
  end

  defp ensure_dictionary!(opts, progress) do
    language = Keyword.get(opts, :language, "zh")

    count =
      Repo.aggregate(from(d in DictionaryEntry, where: d.language_code == ^language), :count, :id)

    if count == 0 and Keyword.get(opts, :auto_import_hsk, true) do
      title = if language == "ru", do: "Russian", else: "HSK"
      progress.("Dictionary is empty; importing #{title} vocabulary first ...")

      report =
        if language == "ru" do
          RussianImport.import_file!()
        else
          HskImport.import_file!()
        end

      progress.(
        "Imported #{report.unique_entries} unique #{title} entries from #{report.source_records} records."
      )
    end

    :ok
  end

  defp slug_prefix("ru"), do: "ru"
  defp slug_prefix(_), do: "hsk"

  defp load_manifest!(path) do
    case SeedManifest.load_or_empty(path) do
      {:ok, manifest} -> manifest
      {:error, reason} -> raise "could not load manifest #{path}: #{inspect(reason)}"
    end
  end

  defp story_int(story, key) do
    case story[key] do
      value when is_integer(value) -> value
      _ -> 0
    end
  end

  defp story_str(story, key) do
    case story[key] do
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  defp format_failure(failure) do
    reason = inspect(Map.get(failure, :reason), limit: 8, printable_limit: 300)

    errors =
      case Map.get(failure, :errors) do
        errors when is_list(errors) and errors != [] ->
          details =
            errors
            |> Enum.take(5)
            |> Enum.map(fn
              %{message: message} -> message
              %{description: description} -> description
              other -> inspect(other, limit: 5)
            end)
            |> Enum.join(" | ")

          " — " <> details

        _ ->
          ""
      end

    String.slice(reason <> errors, 0, 900)
  end
end
