defmodule Mix.Tasks.Release.Backup do
  @shortdoc "Create a WAL-safe SQLite backup and upload it to storage"
  @moduledoc """
  Creates a consistent SQLite snapshot using `VACUUM INTO` and uploads it to
  configured storage (private R2 in production) under `backups/db/`.

      mix release.backup
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    case args do
      [] ->
        case LanguageApp.Backup.run() do
          {:ok, result} ->
            Mix.shell().info(
              "Backup uploaded: #{result.key} (#{result.bytes} bytes) from #{result.source}"
            )

          {:error, reason} ->
            Mix.raise("Backup failed: #{inspect(reason)}")
        end

      _ ->
        Mix.raise("release.backup does not take arguments")
    end
  end
end
