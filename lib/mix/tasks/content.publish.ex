defmodule Mix.Tasks.Content.Publish do
  @shortdoc "Generate the next N seed stories per HSK level and deploy to Fly"
  @moduledoc """
  One-command content publish automation:

      mix content.publish
      mix content.publish --levels 1-3 --add 1 --no-deploy
      mix content.publish --levels 1-9 --add 2

  For every requested HSK level this task generates the next `--add` sequential
  story slots (`hsk<level>-<index>`) after the highest existing slot in the
  seed manifest using the real content pipeline (DeepSeek story generation,
  deterministic validation, independent AI verifier, Azure Speech audio +
  timings, and SVG covers). Existing manifest entries are preserved and the
  manifest/assets are saved locally after every successful story.

  Defaults:

    * `--levels` - `1-9`
    * `--add` - `1` new story slot per level
    * `--concurrency` - `4` TTS concurrency budget (divided across stories)
    * `--story-concurrency` - `2` stories generated in parallel
    * `--max-attempts` - `4` generation attempts per story
    * `--manifest` - `priv/repo/seed_data/stories.json`
    * `--no-deploy` / `--skip-deploy` - generate locally only; never invokes
      the Fly CLI
    * `--coverage` - assign each new story slot a disjoint batch of currently
      missing HSK words for its level and require the story to include them
      (Chinese only)
    * `--words-per-story` - required missing words per coverage story
      (default 20; requires `--coverage`)

  Requires the same provider environment variables as
  `mix content.generate_stories` (`DEEPSEEK_API_KEY`, `AZURE_SPEECH_KEY`,
  `AZURE_SPEECH_REGION`; loaded from untracked `.env` in dev by
  `config/runtime.exs`).

  If any story fails, this task prints a summary, exits non-zero, and does NOT
  deploy. If nothing new was generated it skips deploy. Otherwise (unless
  `--no-deploy`/`--skip-deploy` was passed) it runs:

      fly deploy --app bornfluent --config fly.toml --ha=false --yes

  streaming the Fly CLI output. On boot, `LanguageApp.Release.setup/0` runs
  migrations, incrementally restores only newly added manifest stories (new
  story rows get new IDs; existing stories and user progress are untouched),
  and uploads missing/changed seed media from the release image to R2.

  The deploy uses the local working tree files (manifest + seed assets); this
  task does not run `git add`, `git commit`, or `git push`. Commit the updated
  manifest and `priv/static/uploads/seed/**` assets afterwards if you want the
  generated content tracked for reproducibility.
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.{SeedGenerator, SeedManifest}
  alias LanguageApp.Languages

  @default_levels "1-9"
  @default_add 1
  @default_concurrency 4
  @default_story_concurrency 2
  @default_max_attempts 4
  @fly_app "bornfluent"
  @fly_config "fly.toml"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)
    run(args, [])
  end

  @doc false
  def run(args, runtime_opts) when is_list(runtime_opts) do
    config = parse_args(args)
    generator = Keyword.get(runtime_opts, :generator, &SeedGenerator.generate/1)
    deployer = Keyword.get(runtime_opts, :deployer, &deploy!/0)
    progress = Keyword.get(runtime_opts, :progress, fn message -> Mix.shell().info(message) end)

    Mix.shell().info(
      "Publishing new seed stories: levels=#{Enum.join(config.levels, ",")} add=#{config.add} " <>
        "manifest=#{config.manifest_path} tts_concurrency=#{config.concurrency} " <>
        "story_concurrency=#{config.story_concurrency} max_attempts=#{config.max_attempts} " <>
        "deploy=#{if config.skip_deploy, do: "skipped", else: "fly"}"
    )

    result =
      generator.(
        levels: config.levels,
        language: Map.get(config, :language, "zh"),
        add: config.add,
        manifest_path: config.manifest_path,
        progress: progress,
        story_concurrency: config.story_concurrency,
        coverage: config.coverage,
        coverage_batch_size: config.words_per_story,
        pipeline_opts: [tts_concurrency: config.concurrency, max_attempts: config.max_attempts]
      )

    generated = Map.get(result, :generated, 0)
    failed = Map.get(result, :failed, 0)

    if failed > 0 do
      print_summary(result, config, "skipped (generation failed)")

      Mix.raise(
        "#{failed} story generation(s) failed; skipping deploy and leaving production unchanged. " <>
          "See output above and manifest #{Map.get(result, :manifest_path, config.manifest_path)}"
      )
    end

    deploy_status =
      cond do
        generated == 0 ->
          Mix.shell().info("No new stories were generated; skipping deploy.")
          "skipped (no new stories)"

        config.skip_deploy ->
          Mix.shell().info(
            "Deploy skipped (--no-deploy/--skip-deploy). Generated stories and assets are saved locally; " <>
              "manifest: #{Map.get(result, :manifest_path, config.manifest_path)}"
          )

          "skipped (--no-deploy)"

        true ->
          Mix.shell().info(
            "Deploying to Fly: boot migrations, incremental seed restore, and R2 media sync will make " <>
              "the new stories live while preserving existing users and progress ..."
          )

          deployer.()

          Mix.shell().info(
            "Deploy finished. New stories are synced on boot; existing stories, users and progress are preserved."
          )

          "fly deploy succeeded"
      end

    print_summary(result, config, deploy_status)
    :ok
  end

  @doc """
  Parses and validates `mix content.publish` CLI arguments into a config map.

  Raises `Mix.Error` on unknown options, positional arguments, invalid levels,
  or non-positive numeric options.
  """
  @spec parse_args([String.t()]) :: map()
  def parse_args(args) when is_list(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          levels: :string,
          add: :integer,
          concurrency: :integer,
          story_concurrency: :integer,
          max_attempts: :integer,
          manifest: :string,
          language: :string,
          deploy: :boolean,
          skip_deploy: :boolean,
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
      opts[:levels] ||
        if(Languages.data(language)[:level_system] == "cefr", do: "1-6", else: @default_levels)

    levels =
      try do
        Mix.Tasks.Content.GenerateStories.parse_levels(default_levels, language)
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end

    add = opts[:add] || @default_add
    if add < 1, do: Mix.raise("--add must be >= 1")

    concurrency = positive_option!(opts, :concurrency, @default_concurrency, "--concurrency")

    story_concurrency =
      positive_option!(
        opts,
        :story_concurrency,
        @default_story_concurrency,
        "--story-concurrency"
      )

    max_attempts = positive_option!(opts, :max_attempts, @default_max_attempts, "--max-attempts")

    manifest_path = opts[:manifest] || SeedManifest.default_path(language)
    coverage = Keyword.get(opts, :coverage, false)
    words_per_story = opts[:words_per_story]

    if coverage and language != "zh" do
      Mix.raise("--coverage is only supported for zh")
    end

    if words_per_story != nil and not coverage do
      Mix.raise("--words-per-story requires --coverage")
    end

    words_per_story = positive_option!(opts, :words_per_story, 20, "--words-per-story")

    if coverage do
      try do
        SeedGenerator.validate_coverage_batch_size!(words_per_story, [])
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end
    end

    skip_deploy =
      Keyword.get(opts, :skip_deploy, false) or Keyword.get(opts, :deploy, true) == false

    config = %{
      levels: levels,
      add: add,
      concurrency: concurrency,
      story_concurrency: story_concurrency,
      max_attempts: max_attempts,
      manifest_path: manifest_path,
      skip_deploy: skip_deploy,
      coverage: coverage,
      words_per_story: words_per_story
    }

    if language == "zh", do: config, else: Map.put(config, :language, language)
  end

  @doc "Returns the arguments passed to the `fly` CLI for deployment."
  @spec deploy_args() :: [String.t()]
  def deploy_args do
    ["deploy", "--app", @fly_app, "--config", @fly_config, "--ha=false", "--yes"]
  end

  @doc """
  Runs `fly deploy` and streams the CLI output to stdout/stderr.

  Raises `Mix.Error` when the Fly CLI is not found or exits non-zero.

  Options: `:executable` (path to fly; defaults to
  `System.find_executable("fly")`) and `:exec` (`fn executable, args ->
  exit_status | {:error, reason} end`, default streams via `System.cmd/3`;
  injected in tests so no Fly call is made).
  """
  @spec deploy!(keyword()) :: :ok
  def deploy!(opts \\ []) do
    executable =
      if Keyword.has_key?(opts, :executable) do
        Keyword.get(opts, :executable)
      else
        System.find_executable("fly")
      end

    if is_nil(executable) do
      Mix.raise(
        "fly CLI not found on PATH. Install flyctl or rerun with --no-deploy/--skip-deploy to generate locally only."
      )
    end

    args = deploy_args()
    Mix.shell().info("Running: #{Path.basename(executable)} #{Enum.join(args, " ")}")
    exec = Keyword.get(opts, :exec, &default_exec/2)

    case exec.(executable, args) do
      status when status in [0, :ok] ->
        :ok

      {:error, reason} ->
        Mix.raise("fly deploy could not run: #{inspect(reason)}")

      status when is_integer(status) ->
        Mix.raise(
          "fly deploy failed with exit status #{status}. Fix the error above and rerun; " <>
            "local manifest/assets were saved but production was not confirmed updated."
        )

      other ->
        Mix.raise("fly deploy failed: #{inspect(other)}")
    end
  end

  ## Internal

  defp positive_option!(opts, key, default, flag) do
    value = opts[key] || default

    if value < 1 do
      Mix.raise("#{flag} must be >= 1")
    end

    value
  end

  defp print_summary(result, config, deploy_status) do
    manifest = Map.get(result, :manifest) || %{}
    stories = manifest["stories"] || []

    Mix.shell().info("""
    Publish summary:
      generated: #{Map.get(result, :generated, 0)}
      skipped:   #{Map.get(result, :skipped, 0)}
      failed:    #{Map.get(result, :failed, 0)}
      manifest:  #{Map.get(result, :manifest_path, config.manifest_path)}
      levels:    #{Enum.join(config.levels, ",")}
      add:       #{config.add}
      stories by level: #{format_counts(stories)}
      deploy:    #{deploy_status}
    """)
  end

  defp format_counts(stories) do
    stories
    |> SeedManifest.count_by_level()
    |> Enum.sort_by(fn {level, _count} -> String.to_integer(level) end)
    |> Enum.map_join(", ", fn {level, count} -> "HSK #{level}: #{count}" end)
  end

  defp default_exec(executable, args) do
    {_output, status} =
      System.cmd(executable, args,
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    status
  end
end
