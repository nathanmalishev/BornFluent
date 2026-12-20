defmodule LanguageApp.Content.SeedAssetsTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias LanguageApp.Content.SeedAssets

  defp temp_root do
    root =
      Path.join(
        System.tmp_dir!(),
        "seed_assets_test_#{System.unique_integer([:positive, :monotonic])}"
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

  defp md5_hex(binary) do
    :crypto.hash(:md5, binary) |> Base.encode16(case: :lower)
  end

  describe "default_root/0 and files/1" do
    test "resolves the committed seed assets directory and maps keys/content types" do
      root = SeedAssets.default_root()
      assert File.dir?(root)
      assert Path.basename(root) == "seed"

      entries = SeedAssets.files(root)
      keys = Enum.map(entries, & &1.key)

      assert keys == Enum.sort(keys)
      assert length(Enum.uniq(keys)) == length(keys)
      assert length(entries) >= 388
      assert Enum.all?(entries, &File.regular?(&1.path))

      cover = Enum.find(entries, &(&1.key == "seed/covers/hsk1-1.svg"))

      assert %{
               key: "seed/covers/hsk1-1.svg",
               path: path,
               content_type: "image/svg+xml",
               size: size
             } = cover

      assert path == Path.join(root, "covers/hsk1-1.svg")
      assert size > 0

      audio = Enum.find(entries, &(&1.key == "seed/audio/hsk1-1/chapter-1.mp3"))
      assert audio.content_type == "audio/mpeg"
      assert audio.path == Path.join(root, "audio/hsk1-1/chapter-1.mp3")
    end

    test "maps extensions to content types" do
      assert SeedAssets.content_type("cover.svg") == "image/svg+xml"
      assert SeedAssets.content_type("chapter.mp3") == "audio/mpeg"
      assert SeedAssets.content_type("cover.png") == "image/png"
      assert SeedAssets.content_type("photo.JPG") == "image/jpeg"
      assert SeedAssets.content_type("file.unknown") == "application/octet-stream"
    end

    test "discovers nested regular files and ignores directories" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")
      write_asset(root, "audio/story/chapter-1.mp3", "mp3 bytes")
      write_asset(root, "misc/data.bin", <<0, 1, 2>>)
      File.mkdir_p!(Path.join(root, "empty-dir"))

      entries = SeedAssets.files(root)

      assert Map.new(entries, &{&1.key, &1.content_type}) == %{
               "seed/audio/story/chapter-1.mp3" => "audio/mpeg",
               "seed/covers/a.svg" => "image/svg+xml",
               "seed/misc/data.bin" => "application/octet-stream"
             }

      assert Enum.map(entries, & &1.key) == [
               "seed/audio/story/chapter-1.mp3",
               "seed/covers/a.svg",
               "seed/misc/data.bin"
             ]
    end

    test "raises when the root directory does not exist" do
      missing =
        Path.join(System.tmp_dir!(), "missing-seed-root-#{System.unique_integer([:positive])}")

      assert_raise ArgumentError, ~r/seed asset directory not found/, fn ->
        SeedAssets.files(missing)
      end
    end
  end

  describe "sync/1 and sync!/1" do
    test "uploads missing/changed/multipart/no-etag files, skips matching ETag, and reports HEAD failures" do
      root = temp_root()

      same_content = "same content"
      changed_old = "old content"

      write_asset(root, "covers/new.svg", "brand new")
      write_asset(root, "covers/same.svg", same_content)
      write_asset(root, "covers/changed.svg", "new content")
      write_asset(root, "covers/multipart.svg", "multipart")
      write_asset(root, "covers/noetag.svg", "no etag")
      write_asset(root, "covers/headfail.svg", "head fails")

      responses = %{
        "seed/covers/new.svg" => :missing,
        "seed/covers/same.svg" =>
          {:ok, %{etag: "\"#{md5_hex(same_content)}\"", content_length: 12}},
        "seed/covers/changed.svg" =>
          {:ok,
           %{
             etag: "\"#{changed_old |> md5_hex() |> String.upcase()}\"",
             content_length: 11
           }},
        "seed/covers/multipart.svg" =>
          {:ok, %{etag: "\"0123456789abcdef0123456789abcdef-2\"", content_length: 9}},
        "seed/covers/noetag.svg" => {:ok, %{etag: nil, content_length: 7}},
        "seed/covers/headfail.svg" => {:error, :boom}
      }

      parent = self()

      head_fun = fn key ->
        send(parent, {:head, key})
        Map.fetch!(responses, key)
      end

      put_fun = fn key, binary, content_type ->
        send(parent, {:put, key, binary, content_type})
        {:ok, key}
      end

      summary =
        SeedAssets.sync(
          root: root,
          head_fun: head_fun,
          put_fun: put_fun,
          concurrency: 3
        )

      assert summary == %{
               uploaded: 4,
               skipped: 1,
               failed: [{"seed/covers/headfail.svg", :boom}]
             }

      puts =
        for _ <- 1..4 do
          assert_receive {:put, key, binary, content_type}
          {key, binary, content_type}
        end
        |> Map.new(fn {key, binary, content_type} -> {key, {binary, content_type}} end)

      assert puts == %{
               "seed/covers/new.svg" => {"brand new", "image/svg+xml"},
               "seed/covers/changed.svg" => {"new content", "image/svg+xml"},
               "seed/covers/multipart.svg" => {"multipart", "image/svg+xml"},
               "seed/covers/noetag.svg" => {"no etag", "image/svg+xml"}
             }

      refute_received {:put, "seed/covers/same.svg", _, _}
      refute_received {:put, "seed/covers/headfail.svg", _, _}

      for key <- Map.keys(responses), do: assert_received({:head, ^key})
    end

    test "sync!/1 returns the summary when all uploads succeed" do
      root = temp_root()
      write_asset(root, "covers/only.svg", "<svg/>")

      summary =
        SeedAssets.sync!(
          root: root,
          head_fun: fn _key -> :missing end,
          put_fun: fn key, _binary, _content_type -> {:ok, key} end
        )

      assert summary == %{uploaded: 1, skipped: 0, failed: []}
    end

    test "records put failures and sync!/1 raises loudly" do
      root = temp_root()
      write_asset(root, "covers/fail.svg", "x")
      write_asset(root, "covers/ok.svg", "y")

      head_fun = fn _key -> :missing end

      put_fun = fn
        "seed/covers/fail.svg", _binary, _content_type -> {:error, :r2_unavailable}
        key, _binary, _content_type -> {:ok, key}
      end

      summary = SeedAssets.sync(root: root, head_fun: head_fun, put_fun: put_fun)

      assert summary == %{
               uploaded: 1,
               skipped: 0,
               failed: [{"seed/covers/fail.svg", :r2_unavailable}]
             }

      log =
        capture_log(fn ->
          error =
            assert_raise RuntimeError, fn ->
              SeedAssets.sync!(root: root, head_fun: head_fun, put_fun: put_fun)
            end

          assert error.message =~ "seed asset sync failed for 1 file(s)"
          assert error.message =~ "seed/covers/fail.svg"
        end)

      assert log =~ "seed asset sync failed for 1 file(s)"
    end

    test "is a no-op when the storage adapter is not R2 and no fakes are injected" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")

      assert SeedAssets.sync(root: root) == %{uploaded: 0, skipped: 0, failed: []}
    end

    test "uses the cached manifest to skip unchanged files without network calls" do
      root = temp_root()
      write_asset(root, "covers/same.svg", "same")
      write_asset(root, "covers/new.svg", "new")

      parent = self()

      manifest = %{
        "version" => 1,
        "files" => %{
          "seed/covers/same.svg" => md5_hex("same"),
          "seed/covers/gone.svg" => md5_hex("gone")
        }
      }

      head_fun = fn key ->
        send(parent, {:head, key})
        :missing
      end

      put_fun = fn key, _binary, _content_type ->
        send(parent, {:put, key})
        {:ok, key}
      end

      manifest_put_fun = fn payload ->
        send(parent, {:manifest_put, payload})
        {:ok, "seed/_seed_assets_manifest.json"}
      end

      summary =
        SeedAssets.sync(
          root: root,
          head_fun: head_fun,
          put_fun: put_fun,
          manifest_get_fun: fn -> {:ok, Jason.encode!(manifest)} end,
          manifest_put_fun: manifest_put_fun
        )

      assert summary == %{uploaded: 1, skipped: 1, failed: []}
      refute_received {:head, "seed/covers/same.svg"}
      assert_received {:head, "seed/covers/new.svg"}
      assert_received {:put, "seed/covers/new.svg"}
      assert_received {:manifest_put, payload}

      decoded = Jason.decode!(payload)
      assert decoded["version"] == 1

      assert decoded["files"] == %{
               "seed/covers/same.svg" => md5_hex("same"),
               "seed/covers/new.svg" => md5_hex("new")
             }

      summary =
        SeedAssets.sync(
          root: root,
          head_fun: head_fun,
          put_fun: put_fun,
          manifest_get_fun: fn -> {:ok, payload} end,
          manifest_put_fun: manifest_put_fun
        )

      assert summary == %{uploaded: 0, skipped: 2, failed: []}
      refute_received {:head, _}
      refute_received {:put, _}
      refute_received {:manifest_put, _}
    end

    test "falls back to HEAD checks when the manifest is missing or malformed" do
      root = temp_root()
      write_asset(root, "covers/a.svg", "<svg/>")

      head_fun = fn _key -> {:ok, %{etag: "\"#{md5_hex("<svg/>")}\"", content_length: 6}} end

      for manifest_get_fun <- [
            fn -> :missing end,
            fn -> {:ok, "not json"} end,
            fn -> {:error, :boom} end
          ] do
        summary =
          SeedAssets.sync(
            root: root,
            head_fun: head_fun,
            put_fun: fn _key, _binary, _content_type -> flunk("should not upload") end,
            manifest_get_fun: manifest_get_fun,
            manifest_put_fun: fn _payload -> {:ok, "seed/_seed_assets_manifest.json"} end
          )

        assert summary == %{uploaded: 0, skipped: 1, failed: []}
      end
    end
  end
end
