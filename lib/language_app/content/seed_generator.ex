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
    * `:coverage` - when true, each new story slot is assigned a disjoint
      batch of currently missing HSK words for its level (most frequent
      first) and generated with `required_words` so it must include them
      (Chinese only; default false)
    * `:coverage_batch_size` - words per coverage-targeted story (default 20)
    * `:coverage_entries` - optional dictionary entry list override (used by
      tests; defaults to all language entries from the database)
    * `:pipeline_opts` - extra options passed to `Pipeline.generate_story/2`
      (e.g. test adapters, concurrency)
  """

  alias LanguageApp.Content.{
    Coverage,
    FrenchImport,
    HskImport,
    Pipeline,
    RussianImport,
    SeedManifest,
    SpanishImport,
    Validator
  }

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
    opts = put_coverage_options!(opts, progress)
    tokenizer = Languages.tokenizer(language)
    explicit_index = Keyword.get(pipeline_opts, :dictionary_index)
    index = explicit_index || tokenizer.load_index(language: language)
    opts = Keyword.put(opts, :explicit_dictionary_index, not is_nil(explicit_index))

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
          Keyword.put(pipeline_opts, :dictionary_index, index),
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

    tasks = assign_coverage_targets(tasks, level, stories_acc, opts)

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

      task_opts =
        pipeline_opts
        |> Keyword.put(:tts_concurrency, per_story_tts)
        |> put_level_scoped_index(level, language, opts)

      index = Keyword.get(task_opts, :dictionary_index)

      outcomes =
        tasks
        |> Task.async_stream(
          fn %{level: task_level, slug: slug} = task ->
            target_words = Map.get(task, :required_words, [])

            target_note =
              if target_words == [], do: "", else: " (#{length(target_words)} target words)"

            progress.(
              "#{LanguageApp.Languages.level_label(language, task_level)}: generating #{slug}#{target_note} ..."
            )

            story_opts =
              task_opts
              |> Keyword.put(:slug, slug)
              |> Keyword.put(:dictionary_index, index)
              |> Keyword.put(:language, language)
              |> put_coverage_story_opts(target_words)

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
    SeedManifest.upsert_story(stories, record, match: ["slug", "hsk_level"])
  end

  defp ensure_dictionary!(opts, progress) do
    language = Keyword.get(opts, :language, "zh")

    count =
      Repo.aggregate(from(d in DictionaryEntry, where: d.language_code == ^language), :count, :id)

    if count == 0 and Keyword.get(opts, :auto_import_hsk, true) do
      {title, report} =
        case language do
          "ru" ->
            progress.("Dictionary is empty; importing Russian vocabulary first ...")
            {"Russian", RussianImport.import_file!()}

          "es" ->
            progress.("Dictionary is empty; importing Spanish vocabulary first ...")
            {"Spanish", SpanishImport.import_file!()}

          "fr" ->
            progress.("Dictionary is empty; importing French vocabulary first ...")
            {"French", FrenchImport.import_file!()}

          _ ->
            progress.("Dictionary is empty; importing HSK vocabulary first ...")
            {"HSK", HskImport.import_file!()}
        end

      progress.(
        "Imported #{report.unique_entries} unique #{title} entries from #{report.source_records} records."
      )
    end

    :ok
  end

  defp slug_prefix(language), do: Languages.data(language)[:slug_prefix] || "hsk"

  @doc """
  Validates that a coverage batch can fit the effective story limits before
  any paid generation calls.

  Options are read from `pipeline_opts`: `:chapter_count` (default 3),
  `:max_sentences_per_chapter` (default 7 in coverage mode),
  `:min_tokens_total`, and `:max_tokens_total`.
  """
  @spec validate_coverage_batch_size!(pos_integer(), keyword()) :: :ok
  def validate_coverage_batch_size!(batch_size, pipeline_opts \\ []) do
    chapter_count = Keyword.get(pipeline_opts, :chapter_count) || 3
    max_sentences = Keyword.get(pipeline_opts, :max_sentences_per_chapter) || 7
    max_feasible_tokens = chapter_count * max_sentences * Validator.max_sentence_graphemes()

    minimum_tokens =
      Keyword.get(pipeline_opts, :min_tokens_total) || max(24, batch_size * 4)

    necessary_tokens = max(batch_size, minimum_tokens)
    max_tokens = Keyword.get(pipeline_opts, :max_tokens_total)

    cond do
      necessary_tokens > max_feasible_tokens ->
        raise ArgumentError,
              "coverage batch of #{batch_size} words needs at least #{necessary_tokens} tokens, " <>
                "but the story limits allow at most #{max_feasible_tokens} " <>
                "(#{chapter_count} chapters x #{max_sentences} sentences x " <>
                "#{Validator.max_sentence_graphemes()} graphemes); reduce --words-per-story"

      is_integer(max_tokens) and necessary_tokens > max_tokens ->
        raise ArgumentError,
              "coverage batch of #{batch_size} words needs at least #{necessary_tokens} tokens, " <>
                "above max_tokens_total #{max_tokens}; reduce --words-per-story"

      true ->
        :ok
    end
  end

  @doc """
  Validates that a planned coverage batch fits the story's maximum grapheme
  capacity, accounting for the length of every required word plus the minimum
  token budget (non-required tokens need at least one grapheme each).
  """
  @spec validate_batch_grapheme_budget!([map() | String.t()], keyword()) :: :ok
  def validate_batch_grapheme_budget!(words, pipeline_opts \\ []) when is_list(words) do
    chapter_count = Keyword.get(pipeline_opts, :chapter_count) || 3
    max_sentences = Keyword.get(pipeline_opts, :max_sentences_per_chapter) || 7
    capacity = chapter_count * max_sentences * Validator.max_sentence_graphemes()

    word_count = length(words)
    minimum_tokens = Keyword.get(pipeline_opts, :min_tokens_total) || max(24, word_count * 4)

    required_graphemes =
      words
      |> Enum.map(fn word -> word |> required_word_simplified() |> String.length() end)
      |> Enum.sum()

    lower_bound = required_graphemes + max(0, minimum_tokens - word_count)

    if lower_bound > capacity do
      raise ArgumentError,
            "coverage batch of #{word_count} words needs at least #{lower_bound} graphemes, " <>
              "but the story limits allow at most #{capacity}; reduce --words-per-story"
    end

    :ok
  end

  defp required_word_simplified(word) when is_binary(word), do: word

  defp required_word_simplified(%{} = word) do
    Map.get(word, :simplified) || Map.get(word, "simplified") || ""
  end

  defp put_coverage_options!(opts, progress) do
    coverage? = Keyword.get(opts, :coverage, false)
    language = Keyword.get(opts, :language, "zh")
    batch_size = Keyword.get(opts, :coverage_batch_size, 20)

    cond do
      coverage? and language != "zh" ->
        raise ArgumentError, "coverage-targeted generation is only supported for zh"

      coverage? and Keyword.get(opts, :force, false) ->
        raise ArgumentError,
              "coverage-targeted generation cannot be combined with :force " <>
                "(missing-word planning counts existing stories)"

      not is_integer(batch_size) or batch_size < 1 ->
        raise ArgumentError,
              ":coverage_batch_size must be a positive integer, got: #{inspect(batch_size)}"

      true ->
        if coverage? do
          validate_coverage_batch_size!(batch_size, Keyword.get(opts, :pipeline_opts, []))
        end

        entries =
          if coverage? do
            progress.("Coverage targeting enabled: loading missing HSK words ...")
            Keyword.get(opts, :coverage_entries) || load_coverage_entries(language)
          else
            []
          end

        opts
        |> Keyword.put(:coverage, coverage?)
        |> Keyword.put(:coverage_batch_size, batch_size)
        |> Keyword.put(:coverage_entries, entries)
    end
  end

  defp load_coverage_entries(language) do
    Repo.all(
      from d in DictionaryEntry,
        where: d.language_code == ^language,
        order_by: [asc: d.hsk_level, asc: d.frequency_rank, asc: d.simplified]
    )
  end

  defp assign_coverage_targets(tasks, level, stories, opts) do
    if Keyword.get(opts, :coverage, false) and tasks != [] do
      batch_size = Keyword.get(opts, :coverage_batch_size, 20)
      entries = Keyword.get(opts, :coverage_entries, [])

      batches =
        Coverage.plan_batches(stories, level, entries, batch_size, max_batches: length(tasks))

      pipeline_opts = Keyword.get(opts, :pipeline_opts, [])
      Enum.each(batches, &validate_batch_grapheme_budget!(&1, pipeline_opts))

      tasks
      |> Enum.with_index()
      |> Enum.map(fn {task, index} ->
        case Enum.at(batches, index) do
          words when is_list(words) and words != [] -> Map.put(task, :required_words, words)
          _ -> task
        end
      end)
    else
      tasks
    end
  end

  # In coverage mode, build the tokenizer index from entries up to
  # `level + max_level_delta` so rare high-level headwords cannot shadow
  # common lower-level phrases during longest-match segmentation (for example
  # HSK 7 不知 shadowing HSK 1-2 不 + 知道 in an HSK 2 story). Words above the
  # tolerance cutoff are rejected by the validator either way.
  defp put_level_scoped_index(pipeline_opts, level, language, opts) do
    if Keyword.get(opts, :coverage, false) and
         not Keyword.get(opts, :explicit_dictionary_index, false) do
      max_delta = Keyword.get(pipeline_opts, :max_level_delta, 2)

      index =
        Languages.tokenizer(language).load_index(language: language, hsk_level: level + max_delta)

      Keyword.put(pipeline_opts, :dictionary_index, index)
    else
      pipeline_opts
    end
  end

  defp put_coverage_story_opts(opts, []), do: opts

  defp put_coverage_story_opts(opts, words) when is_list(words) do
    opts
    |> Keyword.put(:required_words, words)
    |> Keyword.put_new(:min_tokens_total, max(24, length(words) * 4))
    |> Keyword.put_new(:max_sentences_per_chapter, 7)
  end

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
            |> Enum.take(8)
            |> Enum.map(fn
              %{message: message} -> message
              %{description: description} -> description
              other -> inspect(other, limit: 5)
            end)
            |> Enum.join(" | ")

          " — #{length(errors)} error(s): " <> details

        _ ->
          ""
      end

    String.slice(reason <> errors, 0, 900)
  end
end
