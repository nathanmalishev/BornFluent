defmodule Mix.Tasks.Content.Coverage do
  @shortdoc "Report HSK vocabulary coverage of the seed story corpus"
  @moduledoc """
  Prints (or writes) an HSK vocabulary coverage report for the seed stories in
  `priv/repo/seed_data/stories.json` against the HSK dictionary pool.

      mix content.coverage
      mix content.coverage --levels 1-4
      mix content.coverage --levels 1-4 --format json --output /tmp/coverage.json
      mix content.coverage --levels 1-2 --missing 10

  For each HSK level it reports:

    * the number of seed stories at that level;
    * dictionary words covered in any story (anywhere) and how many are still
      missing;
    * words covered by stories at or below their own HSK level (what a learner
      at that level can read), and how many are still missing at that level;
    * the most frequent missing words (controlled by `--missing N`).

  Options:

    * `--levels` - comma/range list of HSK levels (default `1-9`)
    * `--manifest` - seed manifest path (default
      `priv/repo/seed_data/stories.json`)
    * `--format` - `text` (default), `markdown`, or `json`
    * `--output` - write the report to this path instead of stdout
    * `--missing` - number of missing words to list per level in
      text/markdown output (default 20; `0` hides the lists; JSON always
      includes the full missing word lists)

  Use `mix content.generate_stories --levels 1-4 --add N --coverage` to
  generate new stories targeting the missing words reported here.
  """

  use Mix.Task

  alias LanguageApp.Content.{Coverage, Prompts, SeedManifest}

  @default_missing 20
  @formats ~w(text markdown json)

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          levels: :string,
          manifest: :string,
          format: :string,
          output: :string,
          missing: :integer
        ]
      )

    if invalid != [] do
      Mix.raise("invalid options: #{inspect(invalid)}")
    end

    if rest != [] do
      Mix.raise("unexpected arguments: #{inspect(rest)}")
    end

    format = opts[:format] || "text"

    if format not in @formats do
      Mix.raise("--format must be one of #{Enum.join(@formats, ", ")}, got: #{inspect(format)}")
    end

    missing_count = Keyword.get(opts, :missing, @default_missing)

    if missing_count < 0 do
      Mix.raise("--missing must be >= 0")
    end

    levels =
      try do
        Mix.Tasks.Content.GenerateStories.parse_levels(opts[:levels] || "1-9")
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end

    manifest_path = opts[:manifest] || SeedManifest.default_path()
    manifest = SeedManifest.load!(manifest_path)
    stories = manifest["stories"] || []
    entries = Coverage.load_dictionary_entries()
    report = Coverage.analyze(stories, entries, levels: levels)

    rendered =
      case format do
        "json" -> Jason.encode!(json_report(report), pretty: true)
        "markdown" -> markdown_report(report, missing_count)
        _ -> text_report(report, missing_count)
      end

    case opts[:output] do
      nil ->
        Mix.shell().info(rendered)

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, rendered <> "\n")
        Mix.shell().info("Wrote HSK coverage report to #{path}")
    end
  end

  @doc """
  Renders the text coverage report for a `Coverage.analyze/3` result.

  `missing_count` controls how many missing words are listed per level.
  """
  @spec text_report(map(), non_neg_integer()) :: String.t()
  def text_report(report, missing_count \\ @default_missing) do
    header =
      "HSK vocabulary coverage — #{report.stories} seed stories, " <>
        "#{report.used_words} distinct words used\n\n"

    table =
      [
        "Level  Stories  Words  Covered  Missing  Coverage  At/below-level"
        | Enum.map(Enum.sort_by(report.levels, fn {level, _} -> level end), fn {_level, stats} ->
            [
              pad("HSK #{stats.level}", 7),
              pad(to_string(stats.stories), 9),
              pad(to_string(stats.total), 7),
              pad(to_string(stats.covered), 9),
              pad(to_string(stats.missing), 9),
              pad("#{format_percent(stats.coverage_percent)}%", 10),
              "#{stats.covered_by_level}/#{stats.total} (#{format_percent(stats.coverage_by_level_percent)}%)"
            ]
            |> Enum.join("")
          end)
      ]
      |> Enum.join("\n")

    totals = report.totals

    totals_line =
      "\n\nTotal: #{totals.covered}/#{totals.total} words covered " <>
        "(#{format_percent(totals.coverage_percent)}%), #{totals.missing} missing; " <>
        "at-or-below-level #{totals.covered_by_level}/#{totals.total} " <>
        "(#{format_percent(totals.coverage_by_level_percent)}%)"

    missing_sections =
      if missing_count > 0 do
        report.levels
        |> Enum.sort_by(fn {level, _} -> level end)
        |> Enum.map(fn {_level, stats} ->
          entries = Enum.take(stats.missing_words, missing_count)

          if entries == [] do
            "\n\nMissing HSK #{stats.level} words: none"
          else
            shown_note =
              if stats.missing > length(entries),
                do: " (showing #{length(entries)} of #{stats.missing}, most frequent first)",
                else: " (#{stats.missing}, most frequent first)"

            "\n\nMissing HSK #{stats.level} words#{shown_note}:\n" <>
              Enum.map_join(entries, "\n", &Prompts.format_required_words([&1]))
          end
        end)
      else
        []
      end

    header <> table <> totals_line <> Enum.join(missing_sections)
  end

  @doc """
  Renders a Markdown coverage report for a `Coverage.analyze/3` result.
  """
  @spec markdown_report(map(), non_neg_integer()) :: String.t()
  def markdown_report(report, missing_count \\ @default_missing) do
    header =
      "# HSK vocabulary coverage\n\n" <>
        "#{report.stories} seed stories, #{report.used_words} distinct words used.\n\n"

    table =
      [
        "| Level | Stories | Words | Covered | Missing | Coverage | At/below level |",
        "|---:|---:|---:|---:|---:|---:|---:|"
        | Enum.map(Enum.sort_by(report.levels, fn {level, _} -> level end), fn {_level, stats} ->
            "| #{stats.level} | #{stats.stories} | #{stats.total} | #{stats.covered} | " <>
              "#{stats.missing} | #{format_percent(stats.coverage_percent)}% | " <>
              "#{stats.covered_by_level}/#{stats.total} (#{format_percent(stats.coverage_by_level_percent)}%) |"
          end)
      ]
      |> Enum.join("\n")

    totals = report.totals

    totals_line =
      "\n\n**Total:** #{totals.covered}/#{totals.total} words covered " <>
        "(#{format_percent(totals.coverage_percent)}%), #{totals.missing} missing; " <>
        "at-or-below-level #{totals.covered_by_level}/#{totals.total} " <>
        "(#{format_percent(totals.coverage_by_level_percent)}%)."

    missing_sections =
      if missing_count > 0 do
        report.levels
        |> Enum.sort_by(fn {level, _} -> level end)
        |> Enum.map(fn {_level, stats} ->
          entries = Enum.take(stats.missing_words, missing_count)

          if entries == [] do
            "\n\n## HSK #{stats.level} missing words\n\nNone."
          else
            "\n\n## HSK #{stats.level} missing words (#{stats.missing}, most frequent first)\n\n" <>
              Enum.map_join(entries, "\n", &Prompts.format_required_words([&1]))
          end
        end)
      else
        []
      end

    header <> table <> totals_line <> Enum.join(missing_sections)
  end

  @doc "Builds a JSON-serializable coverage report map."
  @spec json_report(map()) :: map()
  def json_report(report) do
    %{
      "stories" => report.stories,
      "used_words" => report.used_words,
      "totals" => stringify_map(report.totals),
      "levels" =>
        Map.new(report.levels, fn {level, stats} ->
          {to_string(level), level_json(stats)}
        end)
    }
  end

  ## Internal

  defp level_json(stats) do
    stats
    |> Map.drop([:missing_words, :missing_by_level_words])
    |> stringify_map()
    |> Map.put("missing_words", Enum.map(stats.missing_words, &entry_json/1))
    |> Map.put(
      "missing_by_level_words",
      Enum.map(stats.missing_by_level_words, &entry_json/1)
    )
  end

  defp entry_json(entry) do
    %{
      "simplified" => entry.simplified,
      "pinyin" => entry.pinyin,
      "hsk_level" => entry.hsk_level,
      "frequency_rank" => entry.frequency_rank,
      "definitions" => entry.definitions,
      "pos" => entry.pos
    }
  end

  defp stringify_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp format_percent(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 1)
  defp format_percent(value), do: to_string(value)

  defp pad(value, width) do
    String.pad_trailing(value, width)
  end
end
