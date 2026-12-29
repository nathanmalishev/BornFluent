defmodule LanguageApp.Backup do
  @moduledoc """
  WAL-safe SQLite backup to object storage (private R2 in production).

  Uses SQLite's `VACUUM INTO` to write a consistent snapshot while WAL mode is
  active, then uploads the snapshot through `LanguageApp.Storage`. Intended for
  an Oban cron job and manual `mix release.backup` runs.
  """

  require Logger

  alias LanguageApp.Storage

  @default_prefix "backups/db"

  @type result :: %{
          key: String.t(),
          bytes: non_neg_integer(),
          source: String.t()
        }

  @doc """
  Creates and uploads a SQLite backup.

  Options:

    * `:put_fun` - optional `fn key, binary, content_type -> {:ok, key} | {:error, reason} end`
    * `:prefix` - object key prefix (default `"backups/db"`)
    * `:now` - timestamp used in the key (default `DateTime.utc_now/0`)
  """
  @spec run(keyword()) :: {:ok, result()} | {:error, term()}
  def run(opts \\ []) do
    prefix = Keyword.get(opts, :prefix, @default_prefix)
    now = Keyword.get(opts, :now, DateTime.utc_now())

    timestamp =
      now |> DateTime.truncate(:second) |> DateTime.to_iso8601() |> String.replace(~r/[:.]/u, "-")

    key = "#{prefix}/language_app_#{timestamp}.sqlite"

    tmp =
      Path.join(
        System.tmp_dir!(),
        "language_app_backup_#{System.unique_integer([:positive, :monotonic])}.sqlite"
      )

    try do
      with :ok <- vacuum_into(tmp),
           {:ok, binary} <- File.read(tmp),
           {:ok, _} <- upload(key, binary, opts) do
        {:ok, %{key: key, bytes: byte_size(binary), source: database_path()}}
      end
    after
      File.rm(tmp)
    end
  end

  @doc "Backup object key prefix."
  def default_prefix, do: @default_prefix

  defp vacuum_into(path) do
    db_path = database_path()
    escaped = String.replace(path, "'", "''")

    with {:ok, conn} <- Exqlite.Sqlite3.open(db_path) do
      try do
        case Exqlite.Sqlite3.execute(conn, "VACUUM INTO '#{escaped}'") do
          :ok -> :ok
          {:error, reason} -> {:error, {:vacuum_failed, reason}}
        end
      after
        Exqlite.Sqlite3.close(conn)
      end
    else
      {:error, reason} -> {:error, {:db_open_failed, reason}}
    end
  rescue
    error -> {:error, {:vacuum_failed, Exception.message(error)}}
  end

  defp upload(key, binary, opts) do
    put_fun =
      Keyword.get(opts, :put_fun, fn key, body, content_type ->
        Storage.put(key, body, content_type)
      end)

    put_fun.(key, binary, "application/octet-stream")
  end

  defp database_path do
    Application.get_env(:language_app, LanguageApp.Repo, [])[:database] ||
      System.get_env("DATABASE_PATH") || "unknown"
  end
end

defmodule LanguageApp.Backup.Worker do
  @moduledoc "Scheduled WAL-safe SQLite backup worker."
  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 86_400]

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
