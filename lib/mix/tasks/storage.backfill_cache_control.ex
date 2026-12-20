defmodule Mix.Tasks.Storage.BackfillCacheControl do
  @shortdoc "Re-upload seed assets so existing R2 objects get cache-control metadata"
  @moduledoc """
  Re-uploads seed assets from the packaged seed directory to Cloudflare R2 so
  existing objects receive the current `cache-control` metadata
  (`public, max-age=0, must-revalidate` by default).

      mix storage.backfill_cache_control
      mix storage.backfill_cache_control --dry-run
      mix storage.backfill_cache_control --prefix seed/audio/words --concurrency 16

  Needed once after upgrading to cache-control metadata: boot-time
  `LanguageApp.Content.SeedAssets.sync!/1` skips objects whose ETag already
  matches the local file, so existing R2 objects keep their old metadata until
  re-uploaded. Object bytes are unchanged; the MD5 manifest stays valid, so
  boot sync continues to skip these files.

  Requires `R2_ACCOUNT_ID`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`, and
  `R2_SECRET_ACCESS_KEY` (loaded from `.env` in dev/test, or already configured
  in production). Inside a production release without Mix, run:

      /app/bin/language_app eval 'LanguageApp.Release.backfill_cache_control()'
  """

  use Mix.Task

  alias LanguageApp.Content.SeedAssetCacheBackfill
  alias LanguageApp.Storage
  alias LanguageApp.Storage.R2

  @r2_env %{
    account_id: "R2_ACCOUNT_ID",
    bucket: "R2_BUCKET",
    access_key_id: "R2_ACCESS_KEY_ID",
    secret_access_key: "R2_SECRET_ACCESS_KEY"
  }

  @impl Mix.Task
  def run(args) do
    # Load compile-time + runtime config (.env in dev/test) without booting
    # the database, Oban, or the HTTP endpoint.
    Mix.Task.run("app.config")
    Application.ensure_all_started(:req)

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          dry_run: :boolean,
          prefix: :string,
          concurrency: :integer,
          root: :string
        ]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")
    if rest != [], do: Mix.raise("unexpected arguments: #{inspect(rest)}")

    if concurrency = opts[:concurrency] do
      if concurrency < 1, do: Mix.raise("--concurrency must be >= 1")
    end

    ensure_r2_adapter!()

    report = SeedAssetCacheBackfill.run(opts)

    if opts[:dry_run] do
      Mix.shell().info("Backfill cache-control (dry run): total=#{report.total}")
    else
      Mix.shell().info(
        "Backfill cache-control: total=#{report.total} uploaded=#{report.uploaded} " <>
          "failed=#{length(report.failed)}"
      )
    end

    if report.failed != [] do
      Enum.each(report.failed, fn {key, reason} ->
        Mix.shell().error("  #{key}: #{inspect(reason, limit: 20, printable_limit: 200)}")
      end)

      Mix.raise("#{length(report.failed)} seed asset(s) failed to backfill; rerun to retry")
    end

    :ok
  end

  defp ensure_r2_adapter! do
    if Storage.adapter() == R2 do
      :ok
    else
      missing =
        for {_key, env_name} <- @r2_env, blank?(System.get_env(env_name)), do: env_name

      if missing != [] do
        Mix.raise(
          "R2 storage is not configured: set #{Enum.join(missing, ", ")} " <>
            "(see .env.example) or use the production release command instead"
        )
      end

      Application.put_env(:language_app, Storage,
        adapter: R2,
        r2: [
          account_id: System.fetch_env!("R2_ACCOUNT_ID"),
          bucket: System.fetch_env!("R2_BUCKET"),
          access_key_id: System.fetch_env!("R2_ACCESS_KEY_ID"),
          secret_access_key: System.fetch_env!("R2_SECRET_ACCESS_KEY")
        ]
      )

      :ok
    end
  end

  defp blank?(value), do: value in [nil, ""] or String.trim(value) == ""
end
