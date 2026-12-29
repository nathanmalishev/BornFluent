defmodule LanguageApp.BackupTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Backup

  test "run creates a WAL-safe SQLite snapshot and uploads committed database contents" do
    db_path = Application.get_env(:language_app, LanguageApp.Repo)[:database]

    table = "backup_probe_#{System.unique_integer([:positive])}"
    marker = "committed-#{System.unique_integer([:positive])}"

    {:ok, writer} = Exqlite.Sqlite3.open(db_path, mode: [:readwrite])

    try do
      :ok = Exqlite.Sqlite3.execute(writer, "CREATE TABLE #{table} (marker TEXT)")

      {:ok, stmt} =
        Exqlite.Sqlite3.prepare(writer, "INSERT INTO #{table} (marker) VALUES (?)")

      :ok = Exqlite.Sqlite3.bind(stmt, [marker])
      :done = Exqlite.Sqlite3.step(writer, stmt)
      :ok = Exqlite.Sqlite3.release(writer, stmt)
    after
      Exqlite.Sqlite3.close(writer)
    end

    on_exit(fn ->
      cleanup(db_path, "DROP TABLE IF EXISTS #{table}")
    end)

    parent = self()

    put_fun = fn key, binary, content_type ->
      send(parent, {:uploaded, key, binary, content_type})
      {:ok, key}
    end

    now = ~U[2026-12-29 03:00:00Z]
    assert {:ok, result} = Backup.run(put_fun: put_fun, prefix: "test-backups", now: now)
    assert result.key == "test-backups/language_app_2026-12-29T03-00-00Z.sqlite"
    assert result.bytes > 0

    key = result.key
    assert_receive {:uploaded, ^key, binary, "application/octet-stream"}
    assert binary_part(binary, 0, 16) == "SQLite format 3\0"
    assert byte_size(binary) == result.bytes

    snapshot_path =
      Path.join(
        System.tmp_dir!(),
        "backup_test_snapshot_#{System.unique_integer([:positive])}.sqlite"
      )

    File.write!(snapshot_path, binary)
    on_exit(fn -> File.rm(snapshot_path) end)

    {:ok, reader} = Exqlite.Sqlite3.open(snapshot_path, mode: [:readonly])

    try do
      {:ok, stmt} = Exqlite.Sqlite3.prepare(reader, "SELECT marker FROM #{table}")

      assert {:row, [^marker]} = Exqlite.Sqlite3.step(reader, stmt)
      :ok = Exqlite.Sqlite3.release(reader, stmt)
    after
      Exqlite.Sqlite3.close(reader)
    end
  end

  defp cleanup(db_path, sql) do
    case Exqlite.Sqlite3.open(db_path, mode: [:readwrite]) do
      {:ok, conn} ->
        _ = Exqlite.Sqlite3.execute(conn, sql)
        Exqlite.Sqlite3.close(conn)

      _ ->
        :ok
    end
  end
end
