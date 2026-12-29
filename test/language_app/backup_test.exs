defmodule LanguageApp.BackupTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Backup

  test "run creates a WAL-safe SQLite snapshot and uploads it" do
    user_fixture()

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
  end
end
