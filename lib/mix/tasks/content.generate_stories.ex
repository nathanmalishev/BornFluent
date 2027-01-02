defmodule Mix.Tasks.Content.GenerateStories do
  @shortdoc "Generate verified seed stories with audio and covers via DeepSeek + Azure"
  @moduledoc """
  Runs the real content pipeline (`LanguageApp.Content.Pipeline`) for the
  requested HSK levels and saves a seed manifest so `mix ecto.reset` can
  restore stories without paid API calls.

      mix content.generate_stories --levels 1-9 --count 2
      mix content.generate_stories --levels 1-3 --count 1 --force
      mix content.generate_stories --levels 1-3 --add 1
      mix content.generate_stories --levels 1,3,5 --count 1 --manifest /tmp/stories.json

  Options:

    * `--levels` - comma/range list such as `1-9`, `1,3,5`, `1-3,7-9`
      (default `1-9`)
    * `--count` - target stories per level (default 1)
    * `--add` - add N new sequential slots per level after the highest
      existing `hsk<level>-<index>` in the manifest (mutually exclusive with
      `--count`; preserves all existing manifest entries; `--force` is ignored
      in add mode)
    * `--force` - regenerate existing slots for the requested levels
      (default: skip slots already present in the manifest)
    * `--manifest` - output manifest path (default
      `priv/repo/seed_data/stories.json`)
    * `--concurrency` - TTS concurrency budget (default 4; divided across concurrent stories)
    * `--story-concurrency` - stories generated in parallel (default 2)
    * `--max-attempts` - generation attempts per story (default 4)
    * `--coverage` - assign each new story slot a disjoint batch of currently
      missing HSK words for its level (most frequent first) and require the
      story to include them (Chinese only). Use `mix content.coverage` to see
      the current gaps.
    * `--words-per-story` - required missing words per coverage story
      (default 20; requires `--coverage`)

  Requires `DEEPSEEK_API_KEY` and (for audio) `AZURE_SPEECH_KEY` /
  `AZURE_SPEECH_REGION` in the environment or untracked `.env`. The HSK
  dictionary is imported automatically if empty.

  Each story is generated, deterministically validated, independently
  AI-verified, rendered to MP3 with word timings, given an SVG cover, and
  persisted as a published seed story only when all checks pass. The manifest
  is saved after every successful story. Exits non-zero if any story failed.
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.{SeedGenerator, SeedManifest}
  alias LanguageApp.Languages

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          levels: :string,
          count: :integer,
          add: :integer,
          force: :boolean,
          manifest: :string,
          language: :string,
          concurrency: :integer,
          story_concurrency: :integer,
          max_attempts: :integer,
          coverage: :boolean,
          words_per_story: :integer
        ]
      )

    if invalid != [] do
      Mix.raise("invalid options: #{inspect(invalid)}")
    end

    if rest != [] do
      Mix.raise("unexpected arguments: #{inspect(rest)}")
    end

    language = opts[:language] || "zh"

    unless Languages.get(language) do
      Mix.raise("unsupported language: #{inspect(language)} (expected zh, ru, es, or fr)")
    end

    language = Languages.code(language)

    default_levels =
      if Languages.data(language)[:level_system] == "cefr", do: "1-6", else: "1-9"

    levels =
      try do
        parse_levels(opts[:levels] || default_levels, language)
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end

    coverage = Keyword.get(opts, :coverage, false)
    words_per_story = opts[:words_per_story]

    if coverage and language != "zh" do
      Mix.raise("--coverage is only supported for zh")
    end

    if coverage and Keyword.get(opts, :force, false) do
      Mix.raise("--coverage cannot be combined with --force")
    end

    if words_per_story != nil and not coverage do
      Mix.raise("--words-per-story requires --coverage")
    end

    if words_per_story != nil and words_per_story < 1 do
      Mix.raise("--words-per-story must be >= 1")
    end

    if coverage do
      try do
        SeedGenerator.validate_coverage_batch_size!(words_per_story || 20, [])
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end
    end

    add = opts[:add]

    if add != nil and Keyword.has_key?(opts, :count) do
      Mix.raise("use either --count or --add, not both")
    end

    if add != nil and add < 1, do: Mix.raise("--add must be >= 1")

    count = opts[:count] || 1
    if count < 1, do: Mix.raise("--count must be >= 1")

    manifest_path = opts[:manifest] || SeedManifest.default_path(language)
    force = Keyword.get(opts, :force, false)
    concurrency = opts[:concurrency] || 4
    story_concurrency = opts[:story_concurrency] || 2
    max_attempts = opts[:max_attempts] || 4

    mode =
      if add != nil do
        "add=#{add}"
      else
        "count=#{count} force=#{force}"
      end

    coverage_note =
      if coverage do
        " coverage=true words_per_story=#{words_per_story || 20}"
      else
        ""
      end

    Mix.shell().info(
      "Generating seed stories: levels=#{Enum.join(levels, ",")} #{mode} " <>
        "manifest=#{manifest_path} tts_concurrency=#{concurrency} story_concurrency=#{story_concurrency} max_attempts=#{max_attempts}#{coverage_note}"
    )

    generate_opts = [
      levels: levels,
      language: language,
      count: count,
      force: force,
      manifest_path: manifest_path,
      progress: fn message -> Mix.shell().info(message) end,
      story_concurrency: story_concurrency,
      coverage: coverage,
      coverage_batch_size: words_per_story || 20,
      pipeline_opts: [tts_concurrency: concurrency, max_attempts: max_attempts]
    ]

    generate_opts = if add != nil, do: Keyword.put(generate_opts, :add, add), else: generate_opts

    result = SeedGenerator.generate(generate_opts)

    Mix.shell().info("""
    Seed generation summary:
      generated: #{result.generated}
      skipped:   #{result.skipped}
      failed:    #{result.failed}
      manifest:  #{result.manifest_path}
      stories by level: #{format_counts(result.manifest["stories"] || [], language)}
    """)

    if result.failed > 0 do
      Mix.raise(
        "#{result.failed} story generation(s) failed; see output above and manifest #{result.manifest_path}"
      )
    end
  end

  @doc """
  Parses a level specification like `"1-9"`, `"1,3,5"` or `"1-3,7-9"` into a
  sorted unique list of integers 1..9. Raises `ArgumentError` on invalid input.
  """
  @spec parse_levels(String.t(), String.t()) :: [integer()]
  def parse_levels(spec, language \\ "zh") when is_binary(spec) do
    language = Languages.code_or_default(language)
    min_level = Languages.min_level(language)
    max_level = Languages.max_level(language)
    parts = spec |> String.split(",") |> Enum.map(&String.trim/1)

    if parts == [] or Enum.any?(parts, &(&1 == "")) do
      raise ArgumentError, "levels must not be empty or contain empty items"
    end

    levels =
      Enum.flat_map(parts, fn part ->
        cond do
          Regex.match?(~r/^\d+-\d+$/, part) ->
            [from_str, to_str] = String.split(part, "-", parts: 2)
            from = parse_level(from_str, language, min_level, max_level)
            to = parse_level(to_str, language, min_level, max_level)

            if from > to do
              raise ArgumentError, "invalid level range #{inspect(part)}"
            end

            Enum.to_list(from..to)

          true ->
            [parse_level(part, language, min_level, max_level)]
        end
      end)

    levels = levels |> Enum.uniq() |> Enum.sort()

    if levels == [] or Enum.any?(levels, &(&1 < min_level or &1 > max_level)) do
      raise ArgumentError, level_error_message(language, min_level, max_level, levels)
    end

    levels
  end

  defp parse_level(piece, language, min_level, max_level) do
    case Languages.parse_level(language, piece) do
      value when is_integer(value) and value >= min_level and value <= max_level ->
        value

      _ ->
        raise ArgumentError, level_error_message(language, min_level, max_level, piece)
    end
  end

  defp level_error_message("zh", 1, 9, value) do
    "HSK levels must be integers between 1 and 9, got: #{inspect(value)}"
  end

  defp level_error_message(language, min_level, max_level, value) do
    "levels must be between #{min_level} and #{max_level} for #{language}, got: #{inspect(value)}"
  end

  defp format_counts(stories, language) do
    stories
    |> Enum.frequencies_by(& &1["hsk_level"])
    |> Enum.sort_by(fn {level, _} -> level end)
    |> Enum.map_join(", ", fn {level, count} ->
      "#{Languages.level_label(language, level)}: #{count}"
    end)
  end
end
