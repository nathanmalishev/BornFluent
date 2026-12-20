defmodule LanguageApp.StorageTest do
  use ExUnit.Case, async: false

  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  defp temp_prefix do
    "test-tmp-#{System.unique_integer([:positive])}"
  end

  defp cleanup_prefix(prefix) do
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)
  end

  describe "configuration" do
    test "uses the local adapter in test" do
      assert Storage.adapter() == LanguageApp.Storage.Local
      assert Local.root() == Path.expand("priv/static/uploads", File.cwd!())
      assert Local.url_prefix() == "/uploads"
    end

    test "local storage root exists" do
      assert File.dir?(Local.root())
      assert Local.ensure_root!() == :ok
    end
  end

  describe "local adapter" do
    test "put/3 writes a file, signed URLs point at /uploads with signatures, and delete/1 removes it" do
      prefix = temp_prefix()
      cleanup_prefix(prefix)
      key = "#{prefix}/nested/hello.txt"
      path = Path.join(Local.root(), key)

      assert {:ok, ^key} = Storage.put(key, "hello storage", "text/plain")
      assert File.exists?(path)
      assert File.read!(path) == "hello storage"

      get_url = Storage.signed_get_url(key)
      put_url = Storage.signed_put_url(key)
      get_uri = URI.parse(get_url)
      put_uri = URI.parse(put_url)

      assert get_uri.path == "/uploads/#{key}"
      assert put_uri.path == "/uploads/#{key}"

      get_params = URI.decode_query(get_uri.query)
      put_params = URI.decode_query(put_uri.query)

      assert get_params["expires"] =~ ~r/^\d+$/
      assert get_params["signature"] =~ ~r/^[0-9a-f]{64}$/
      assert put_params["signature"] =~ ~r/^[0-9a-f]{64}$/
      refute get_params["signature"] == put_params["signature"]

      assert Storage.delete(key) == :ok
      refute File.exists?(path)
      # deleting again is idempotent
      assert Storage.delete(key) == :ok
    end

    test "local signed URLs expire and reject tampering or method changes" do
      now = ~U[2026-01-01 09:30:00Z]
      key = "covers/signed.jpg"

      get_url = Storage.signed_get_url(key, now: now, expires_in: 60, cache_window: 0)
      params = get_url |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert Local.verify("GET", key, params, now: ~U[2026-01-01 09:30:30Z]) == {:ok, key}
      assert Local.verify("GET", key, params, now: ~U[2026-01-01 09:31:01Z]) == {:error, :expired}
      assert Local.verify("PUT", key, params, now: now) == {:error, :invalid_signature}

      tampered = Map.put(params, "signature", String.duplicate("0", 64))
      assert Local.verify("GET", key, tampered, now: now) == {:error, :invalid_signature}

      put_url = Storage.signed_put_url(key, now: now, expires_in: 60, content_type: "image/jpeg")
      put_params = put_url |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert Local.verify("PUT", key, put_params, now: now, content_type: "image/jpeg") ==
               {:ok, key}

      assert Local.verify("PUT", key, put_params, now: now, content_type: "text/plain") ==
               {:error, :invalid_content_type}
    end

    test "local signed GET URLs are stable within a cache window" do
      key = "covers/stable.jpg"
      morning = ~U[2026-01-01 09:11:00Z]
      evening = ~U[2026-01-01 23:45:00Z]

      first = Storage.signed_get_url(key, now: morning)
      second = Storage.signed_get_url(key, now: evening)
      assert first == second

      params = first |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      # Valid through the end of the UTC-day window plus the default 1 hour TTL.
      assert Local.verify("GET", key, params, now: ~U[2026-01-01 23:59:59Z]) == {:ok, key}
      assert Local.verify("GET", key, params, now: ~U[2026-01-02 00:59:59Z]) == {:ok, key}
      assert Local.verify("GET", key, params, now: ~U[2026-01-02 01:00:01Z]) == {:error, :expired}

      next_day = Storage.signed_get_url(key, now: ~U[2026-01-02 00:00:01Z])
      refute first == next_day
    end

    test "put/3 overwrites existing content atomically" do
      prefix = temp_prefix()
      cleanup_prefix(prefix)
      key = "#{prefix}/file.bin"

      assert {:ok, ^key} = Storage.put(key, <<1, 2, 3>>)
      assert {:ok, ^key} = Storage.put(key, <<4, 5>>)
      assert File.read!(Path.join(Local.root(), key)) == <<4, 5>>
    end

    test "signed_get_url/2 percent-encodes unicode and spaces" do
      uri = URI.parse(Storage.signed_get_url("covers/你好 世界.jpg"))
      assert uri.path == "/uploads/covers/%E4%BD%A0%E5%A5%BD%20%E4%B8%96%E7%95%8C.jpg"
      assert uri.query =~ "signature="
    end

    test "path_for/1 resolves under the configured root" do
      assert Local.path_for("covers/a.jpg") == Path.join(Local.root(), "covers/a.jpg")
    end
  end

  describe "validate_key!/1" do
    test "normalizes leading slashes" do
      assert Storage.validate_key!("/covers/a.jpg") == "covers/a.jpg"
      assert Storage.validate_key!("a/b.txt") == "a/b.txt"
    end

    test "rejects empty, traversal, and unsafe keys" do
      for bad <- [
            "",
            "/",
            "///",
            "..",
            "../etc/passwd",
            "a/../b",
            "a/./b",
            "a//b",
            "a\\b",
            "a/",
            "a\0b",
            "a\nb"
          ] do
        assert_raise ArgumentError, fn -> Storage.validate_key!(bad) end
      end

      assert_raise ArgumentError, fn -> Storage.validate_key!(123) end
      assert_raise ArgumentError, fn -> Storage.validate_key!(nil) end
    end

    test "rejects keys longer than 1024 bytes" do
      assert_raise ArgumentError, fn -> Storage.validate_key!(String.duplicate("a", 1025)) end
    end

    test "invalid keys are rejected by put/delete/signed URLs" do
      assert_raise ArgumentError, fn -> Storage.put("../escape.txt", "x") end
      assert_raise ArgumentError, fn -> Storage.delete("../escape.txt") end
      assert_raise ArgumentError, fn -> Storage.signed_get_url("../escape.txt") end
      assert_raise ArgumentError, fn -> Storage.signed_put_url("../escape.txt") end
    end
  end
end
