defmodule LanguageApp.Content.AuthoredImporter do
  @moduledoc """
  Imports pre-authored Markdown stories through the real content pipeline.

  Unlike `LanguageApp.Content.SeedGenerator`, the Chinese text is not invented
  by the LLM. `LanguageApp.Content.AuthoredMarkdown` parses the source into
  exact sentences/speakers, then `LanguageApp.Content.Pipeline.generate_story/2`
  runs an authored-enrichment prompt (pinyin, English, title/description), the
  deterministic validator, the independent AI verifier, TTS audio/timings and
  SVG cover generation. Each successful story is restored into the database and
  written to the seed manifest immediately so partial progress is preserved.

  Options:

    * `:file` - required Markdown source path
    * `:levels` - list of HSK levels to import (defaults `[1, 2, 3]`)
    * `:limit` - optional maximum number of stories after filtering
    * `:manifest_path` - manifest path (default `SeedManifest.default_path/0`)
    * `:progress` - `fn message -> ... end` callback
    * `:story_concurrency` - stories processed concurrently (default 2)
    * `:persist_db` - restore each story into the DB (default true)
    * `:save_manifest` - save manifest after each success (default true)
    * `:auto_import_hsk` - import HSK dictionary when empty (default true)
    * `:pipeline_opts` - extra options passed to `Pipeline.generate_story/2`
  """

  alias LanguageApp.Content.{AuthoredMarkdown, HskImport, Pipeline, SeedManifest, Tokenizer}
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

  @spec generate(keyword()) :: result()
  def generate(opts \\ []) do
    file = Keyword.fetch!(opts, :file)
    levels = Keyword.get(opts, :levels, [1, 2, 3])
    limit = Keyword.get(opts, :limit)
    manifest_path = Keyword.get(opts, :manifest_path, SeedManifest.default_path())
    progress = Keyword.get(opts, :progress, fn _ -> :ok end)
    pipeline_opts = Keyword.get(opts, :pipeline_opts, [])

    ensure_dictionary!(opts, progress)

    entries =
      file
      |> AuthoredMarkdown.parse_file()
      |> Enum.filter(&(&1.level in levels))
      |> apply_limit(limit)

    index =
      Tokenizer.load_index()
      |> Tokenizer.augment_index(AuthoredMarkdown.custom_entries())

    entry_map = SeedManifest.dictionary_entry_map()
    manifest = load_manifest!(manifest_path)
    initial_stories = manifest["stories"] || []
    existing_slugs = MapSet.new(initial_stories, &story_str(&1, "slug"))

    {skipped_results, tasks} =
      Enum.reduce(entries, {[], []}, fn entry, {skipped_acc, tasks_acc} ->
        if MapSet.member?(existing_slugs, entry.slug) do
          progress.("HSK #{entry.level}: skipping #{entry.slug} (already in manifest)")

          {skipped_acc ++ [%{level: entry.level, slug: entry.slug, status: :skipped}], tasks_acc}
        else
          {skipped_acc, tasks_acc ++ [entry]}
        end
      end)

    story_concurrency = max(1, Keyword.get(opts, :story_concurrency, 2))
    base_tts = Keyword.get(pipeline_opts, :tts_concurrency, 4)

    per_story_tts =
      if story_concurrency > 1, do: max(1, div(base_tts, story_concurrency)), else: base_tts

    task_opts = Keyword.put(pipeline_opts, :tts_concurrency, per_story_tts)

    outcomes =
      tasks
      |> Task.async_stream(
        fn entry ->
          progress.(
            "HSK #{entry.level}: enriching authored #{entry.slug} — \"#{entry.title}\" ..."
          )

          story_opts =
            task_opts
            |> Keyword.merge(
              slug: entry.slug,
              authored_source: entry,
              authored: true,
              dictionary_index: index,
              chapter_count: 1,
              min_sentences_per_chapter: 1,
              max_sentences_per_chapter: max(length(entry.sentences), 1),
              min_tokens_total: 1,
              min_tokens_per_sentence: 1,
              max_out_of_level_tokens: 100_000,
              max_level_delta: 9,
              allow_unknown_words: true,
              allow_custom_characters: true,
              max_characters: 30
            )

          {entry, Pipeline.generate_story(entry.level, story_opts)}
        end,
        max_concurrency: story_concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    {stories, results} =
      Enum.reduce(outcomes, {initial_stories, skipped_results}, fn outcome, {stories, results} ->
        {entry, result} =
          case outcome do
            {:ok, value} ->
              value

            {:exit, reason} ->
              {%{level: 0, slug: "unknown", title: ""},
               {:error,
                %{stage: :task_exit, reason: reason, attempts: [], errors: nil, verification: nil}}}
          end

        case result do
          {:ok, record} ->
            record = Map.put(record, "slug", entry.slug)

            case persist_story(record, entry_map, opts) do
              :ok ->
                new_stories = replace_story(stories, record)

                if Keyword.get(opts, :save_manifest, true) do
                  SeedManifest.save!(Map.put(manifest, "stories", new_stories), manifest_path)
                end

                progress.(
                  "HSK #{entry.level}: imported #{entry.slug} — \"#{record["title_zh"]}\" " <>
                    "(#{length(record["chapters"])} chapter(s), score #{get_in(record, ["verification", "score"])})"
                )

                {new_stories,
                 results ++
                   [
                     %{
                       level: entry.level,
                       slug: entry.slug,
                       status: :generated,
                       title_zh: record["title_zh"],
                       score: get_in(record, ["verification", "score"])
                     }
                   ]}

              {:error, reason} ->
                progress.(
                  "HSK #{entry.level}: FAILED to persist #{entry.slug}: #{inspect(reason)}"
                )

                {stories,
                 results ++
                   [%{level: entry.level, slug: entry.slug, status: :failed, stage: :persist}]}
            end

          {:error, failure} ->
            progress.(
              "HSK #{entry.level}: FAILED #{entry.slug} at #{failure.stage}: #{format_failure(failure)}"
            )

            {stories,
             results ++
               [%{level: entry.level, slug: entry.slug, status: :failed, failure: failure}]}
        end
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

  ## Internal

  defp ensure_dictionary!(opts, progress) do
    count = Repo.aggregate(DictionaryEntry, :count)

    if count == 0 and Keyword.get(opts, :auto_import_hsk, true) do
      progress.("Dictionary is empty; importing HSK vocabulary first ...")
      report = HskImport.import_file!()

      progress.(
        "Imported #{report.unique_entries} unique HSK entries from #{report.source_records} records."
      )
    end

    :ok
  end

  defp load_manifest!(path) do
    case SeedManifest.load_or_empty(path) do
      {:ok, manifest} -> manifest
      {:error, reason} -> raise "could not load manifest #{path}: #{inspect(reason)}"
    end
  end

  defp apply_limit(entries, limit) when is_integer(limit) and limit >= 0,
    do: Enum.take(entries, limit)

  defp apply_limit(entries, _), do: entries

  defp persist_story(record, entry_map, opts) do
    if Keyword.get(opts, :persist_db, true) do
      try do
        SeedManifest.restore_story(record, entry_map: entry_map)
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

    filtered = Enum.reject(stories, fn story -> story_str(story, "slug") == slug end)
    SeedManifest.sort_stories(filtered ++ [record])
  end

  defp story_str(story, key) when is_map(story) do
    case Map.get(story, key) do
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
