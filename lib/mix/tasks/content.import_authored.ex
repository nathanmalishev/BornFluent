defmodule Mix.Tasks.Content.ImportAuthored do
  @shortdoc "Import pre-authored Markdown stories through the content pipeline and deploy"
  @moduledoc """
  Imports pre-authored Markdown stories through the real content pipeline
  (pinyin/English enrichment, deterministic validation, independent AI
  verification, Azure Speech audio/timings, SVG covers), saves the seed
  manifest locally, and optionally deploys to Fly.

      mix content.import_authored --file /path/to/stories.md --no-deploy
      mix content.import_authored --file /path/to/stories.md --levels 1-3
      mix content.import_authored --file /path/to/stories.md --levels 1 --limit 1 --no-deploy

  Options:

    * `--file` - required Markdown source path
    * `--levels` - comma/range list (default `1-3`)
    * `--limit` - optional maximum number of stories to import
    * `--manifest` - manifest path (default `priv/repo/seed_data/stories.json`)
    * `--concurrency` - TTS concurrency budget (default 4)
    * `--story-concurrency` - stories processed concurrently (default 2)
    * `--max-attempts` - enrichment attempts per story (default 3)
    * `--no-deploy` / `--skip-deploy` - generate locally only; never invoke Fly

  Requires `DEEPSEEK_API_KEY` and `AZURE_SPEECH_KEY` / `AZURE_SPEECH_REGION`
  in the environment or untracked `.env`. Stories that already exist in the
  manifest are skipped (no paid API calls), so reruns are idempotent. Existing
  manifest entries are preserved.

  If any story fails, this task exits non-zero and does NOT deploy. Otherwise
  (unless deploy is skipped) it runs

      fly deploy --app bornfluent --config fly.toml --ha=false --yes

  On boot, production migrations/seed restore add the new manifest stories and
  `SeedAssets` uploads their audio/covers to R2.
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.{AuthoredImporter, SeedManifest}

  @default_levels "1-3"
  @default_concurrency 4
  @default_story_concurrency 2
  @default_max_attempts 3

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)
    run(args, [])
  end

  @doc false
  def run(args, runtime_opts) when is_list(runtime_opts) do
    config = parse_args(args)
    importer = Keyword.get(runtime_opts, :importer, &AuthoredImporter.generate/1)
    deployer = Keyword.get(runtime_opts, :deployer, fn -> Mix.Tasks.Content.Publish.deploy!() end)

    progress =
      Keyword.get(runtime_opts, :progress, fn message -> Mix.shell().info(message) end)

    Mix.shell().info(
      "Importing authored stories: file=#{config.file} levels=#{Enum.join(config.levels, ",")} " <>
        "limit=#{inspect(config.limit)} manifest=#{config.manifest_path} " <>
        "tts_concurrency=#{config.concurrency} story_concurrency=#{config.story_concurrency} " <>
        "max_attempts=#{config.max_attempts} deploy=#{if config.skip_deploy, do: "skipped", else: "fly"}"
    )

    result =
      importer.(
        file: config.file,
        levels: config.levels,
        limit: config.limit,
        manifest_path: config.manifest_path,
        progress: progress,
        story_concurrency: config.story_concurrency,
        pipeline_opts: [
          tts_concurrency: config.concurrency,
          max_attempts: config.max_attempts
        ]
      )

    generated = Map.get(result, :generated, 0)
    failed = Map.get(result, :failed, 0)

    deploy_status =
      cond do
        failed > 0 ->
          "skipped (import failed)"

        generated == 0 ->
          Mix.shell().info("No new stories were generated; skipping deploy.")
          "skipped (no new stories)"

        config.skip_deploy ->
          Mix.shell().info(
            "Deploy skipped (--no-deploy/--skip-deploy). Imported stories and assets are saved locally; " <>
              "manifest: #{Map.get(result, :manifest_path, config.manifest_path)}"
          )

          "skipped (--no-deploy)"

        true ->
          Mix.shell().info(
            "Deploying to Fly: boot migrations, incremental seed restore, and R2 media sync will make " <>
              "the imported stories live while preserving existing users and progress ..."
          )

          deployer.()

          Mix.shell().info(
            "Deploy finished. New stories are synced on boot; existing stories, users and progress are preserved."
          )

          "fly deploy succeeded"
      end

    print_summary(result, config, deploy_status)

    if failed > 0 do
      Mix.raise(
        "#{failed} authored story import(s) failed; skipping deploy and leaving production unchanged. " <>
          "See output above and manifest #{Map.get(result, :manifest_path, config.manifest_path)}"
      )
    end

    :ok
  end

  @doc "Parses and validates CLI arguments."
  @spec parse_args([String.t()]) :: map()
  def parse_args(args) when is_list(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          file: :string,
          levels: :string,
          limit: :integer,
          manifest: :string,
          concurrency: :integer,
          story_concurrency: :integer,
          max_attempts: :integer,
          deploy: :boolean,
          skip_deploy: :boolean
        ]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")
    if rest != [], do: Mix.raise("unexpected arguments: #{inspect(rest)}")

    file =
      case opts[:file] do
        path when is_binary(path) and path != "" -> path
        _ -> Mix.raise("--file is required")
      end

    levels =
      try do
        Mix.Tasks.Content.GenerateStories.parse_levels(opts[:levels] || @default_levels)
      rescue
        error in ArgumentError -> Mix.raise(Exception.message(error))
      end

    limit =
      case opts[:limit] do
        nil -> nil
        value when value >= 0 -> value
        _ -> Mix.raise("--limit must be >= 0")
      end

    %{
      file: file,
      levels: levels,
      limit: limit,
      manifest_path: opts[:manifest] || SeedManifest.default_path(),
      concurrency: positive_option!(opts, :concurrency, @default_concurrency, "--concurrency"),
      story_concurrency:
        positive_option!(
          opts,
          :story_concurrency,
          @default_story_concurrency,
          "--story-concurrency"
        ),
      max_attempts:
        positive_option!(opts, :max_attempts, @default_max_attempts, "--max-attempts"),
      skip_deploy:
        Keyword.get(opts, :skip_deploy, false) or Keyword.get(opts, :deploy, true) == false
    }
  end

  defp positive_option!(opts, key, default, flag) do
    value = opts[key] || default
    if value < 1, do: Mix.raise("#{flag} must be >= 1")
    value
  end

  defp print_summary(result, config, deploy_status) do
    manifest = Map.get(result, :manifest) || %{}
    stories = manifest["stories"] || []

    Mix.shell().info("""
    Authored import summary:
      generated: #{Map.get(result, :generated, 0)}
      skipped:   #{Map.get(result, :skipped, 0)}
      failed:    #{Map.get(result, :failed, 0)}
      manifest:  #{Map.get(result, :manifest_path, config.manifest_path)}
      levels:    #{Enum.join(config.levels, ",")}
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
end
