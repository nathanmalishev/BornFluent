defmodule LanguageApp.Backup.Worker do
  @moduledoc "Scheduled WAL-safe SQLite backup worker."
  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 60, states: :incomplete]

  require Logger

  alias LanguageApp.Backup

  @impl Oban.Worker
  def perform(_job) do
    case Backup.run() do
      {:ok, result} ->
        Logger.info("SQLite backup complete: key=#{result.key} bytes=#{result.bytes}")
        {:ok, result}

      {:error, reason} ->
        Logger.error("SQLite backup failed: #{inspect(reason)}")
        {:error, reason}
    end
  end
end
