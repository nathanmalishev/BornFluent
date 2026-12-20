defmodule LanguageApp.Content.SeedAssetCacheBackfillTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.SeedAssetCacheBackfill
  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  defp temp_root do
    root =
      Path.join(
        System.tmp_dir!(),
        "seed_backfill_test_#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)
    root
  end

  defp write_asset(root, relative_path, content) do
    path = Path.join(root, relative_path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end

  describe "run/1" do
    test "re-uploads every seed asset with its key, bytes, and content type" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")
      write_asset(root, "audio/story/chapter-1.mp3", "mp3 bytes")

      parent = self()

      put_fun = fn key, binary, content_type ->
        send(parent, {:put, key, binary, content_type})
        {:ok, key}
      end

      report = SeedAssetCacheBackfill.run(root: root, put_fun: put_fun)

      assert report == %{total: 2, uploaded: 2, failed: []}

      assert_received {:put, "seed/covers/a.svg", "<svg/>", "image/svg+xml"}
      assert_received {:put, "seed/audio/story/chapter-1.mp3", "mp3 bytes", "audio/mpeg"}
    end

    test "filters by key prefix" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")
      write_asset(root, "audio/words/a.mp3", "word")
      write_asset(root, "audio/story/chapter-1.mp3", "chapter")

      parent = self()

      put_fun = fn key, _binary, _content_type ->
        send(parent, {:put, key})
        {:ok, key}
      end

      report =
        SeedAssetCacheBackfill.run(root: root, prefix: "seed/audio/words", put_fun: put_fun)

      assert report == %{total: 1, uploaded: 1, failed: []}
      assert_received {:put, "seed/audio/words/a.mp3"}
      refute_received {:put, "seed/covers/a.svg"}
      refute_received {:put, "seed/audio/story/chapter-1.mp3"}
    end

    test "dry_run counts matching entries without uploading" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")
      write_asset(root, "covers/b.svg", "<svg/>")

      report =
        SeedAssetCacheBackfill.run(
          root: root,
          dry_run: true,
          put_fun: fn _key, _binary, _content_type -> flunk("dry run must not upload") end
        )

      assert report == %{total: 2, uploaded: 0, failed: []}
    end

    test "collects failures and continues with remaining entries" do
      root = temp_root()
      write_asset(root, "covers/good.svg", "<svg/>")
      write_asset(root, "covers/bad.svg", "<svg/>")

      put_fun = fn
        "seed/covers/good.svg", _binary, _content_type -> {:ok, "seed/covers/good.svg"}
        "seed/covers/bad.svg", _binary, _content_type -> {:error, :denied}
      end

      report = SeedAssetCacheBackfill.run(root: root, put_fun: put_fun)

      assert report.total == 2
      assert report.uploaded == 1
      assert report.failed == [{"seed/covers/bad.svg", :denied}]
    end

    test "captures exceptions raised by put_fun as failures" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")

      put_fun = fn _key, _binary, _content_type -> raise "boom" end

      report = SeedAssetCacheBackfill.run(root: root, put_fun: put_fun)

      assert [{"seed/covers/a.svg", {:put_exception, "boom"}}] = report.failed
    end
  end

  describe "mix storage.backfill_cache_control --dry-run" do
    test "prints the matching entry count without touching storage" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")

      old_config = Application.get_env(:language_app, Storage)

      on_exit(fn ->
        Application.put_env(:language_app, Storage, old_config)

        Enum.each(
          ~w(R2_ACCOUNT_ID R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY),
          &System.delete_env/1
        )
      end)

      System.put_env("R2_ACCOUNT_ID", "acct123")
      System.put_env("R2_BUCKET", "lang-media")
      System.put_env("R2_ACCESS_KEY_ID", "key")
      System.put_env("R2_SECRET_ACCESS_KEY", "secret")

      output =
        capture_io(fn ->
          Mix.Tasks.Storage.BackfillCacheControl.run(["--dry-run", "--root", root])
        end)

      assert output =~ "Backfill cache-control (dry run): total=1"
      assert Storage.adapter() == LanguageApp.Storage.R2
    end

    test "raises a clear error when R2 is not configured" do
      saved =
        Map.new(
          ~w(R2_ACCOUNT_ID R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY),
          &{&1, System.get_env(&1)}
        )

      on_exit(fn ->
        Enum.each(saved, fn
          {name, nil} -> System.delete_env(name)
          {name, value} -> System.put_env(name, value)
        end)
      end)

      Enum.each(Map.keys(saved), &System.delete_env/1)

      assert_raise Mix.Error,
                   ~r/R2_ACCOUNT_ID.*R2_BUCKET.*R2_ACCESS_KEY_ID.*R2_SECRET_ACCESS_KEY/s,
                   fn ->
                     Mix.Tasks.Storage.BackfillCacheControl.run(["--dry-run"])
                   end
    end
  end

  test "local adapter is used by default in test" do
    assert Storage.adapter() == Local
  end
end
