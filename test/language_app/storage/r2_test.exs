defmodule LanguageApp.Storage.R2Test do
  use ExUnit.Case, async: false

  alias LanguageApp.Storage
  alias LanguageApp.Storage.R2

  @config %{
    account_id: "acct123",
    bucket: "lang-media",
    access_key_id: "AKIAFIXEDKEYID",
    secret_access_key: "fixed-secret-key"
  }

  @now ~U[2026-01-01 09:30:00Z]

  describe "signed_get_url/2" do
    test "builds a presigned R2 GET URL with region auto and default 1 hour expiry" do
      url = R2.signed_get_url("covers/hsk1-hello.jpg", config: @config, now: @now)
      uri = URI.parse(url)

      assert uri.scheme == "https"
      assert uri.host == "acct123.r2.cloudflarestorage.com"
      assert uri.path == "/lang-media/covers/hsk1-hello.jpg"

      params = URI.decode_query(uri.query)

      assert params["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"

      assert params["X-Amz-Credential"] ==
               "AKIAFIXEDKEYID/20260101/auto/s3/aws4_request"

      assert params["X-Amz-Date"] == "20260101T093000Z"
      assert params["X-Amz-Expires"] == "3600"
      assert params["X-Amz-SignedHeaders"] == "host"
      assert params["X-Amz-Signature"] =~ ~r/^[0-9a-f]{64}$/
    end

    test "respects a custom expires_in" do
      url = R2.signed_get_url("audio/a.mp3", config: @config, now: @now, expires_in: 900)
      params = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert params["X-Amz-Expires"] == "900"
    end

    test "is deterministic for fixed credentials and time" do
      first = R2.signed_get_url("a/b.txt", config: @config, now: @now)
      second = R2.signed_get_url("a/b.txt", config: @config, now: @now)
      assert first == second

      later = R2.signed_get_url("a/b.txt", config: @config, now: ~U[2026-01-01 09:30:01Z])
      refute first == later
    end

    test "percent-encodes unicode and spaces in keys" do
      url = R2.signed_get_url("audio/你好 世界.mp3", config: @config, now: @now)
      uri = URI.parse(url)
      assert uri.path == "/lang-media/audio/%E4%BD%A0%E5%A5%BD%20%E4%B8%96%E7%95%8C.mp3"
    end

    test "never uses a public base URL" do
      url = R2.signed_get_url("covers/a.jpg", config: @config, now: @now)
      assert String.starts_with?(url, "https://acct123.r2.cloudflarestorage.com/lang-media/")
      refute url =~ "r2.dev"
      refute url =~ "public"
    end
  end

  describe "signed_put_url/2" do
    test "presigns a PUT URL with host-only signed headers by default" do
      url = R2.signed_put_url("uploads/user-1/page.jpg", config: @config, now: @now)
      uri = URI.parse(url)
      assert uri.path == "/lang-media/uploads/user-1/page.jpg"
      params = URI.decode_query(uri.query)
      assert params["X-Amz-SignedHeaders"] == "host"
      assert params["X-Amz-Signature"] =~ ~r/^[0-9a-f]{64}$/
    end

    test "signs content-type when provided" do
      url =
        R2.signed_put_url("uploads/user-1/page.jpg",
          config: @config,
          now: @now,
          content_type: "image/jpeg"
        )

      params = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert params["X-Amz-SignedHeaders"] == "content-type;host"
    end
  end

  describe "configuration" do
    test "raises a clear error naming the missing env var" do
      assert_raise RuntimeError, ~r/R2_ACCOUNT_ID/, fn ->
        R2.signed_get_url("a/b.txt", config: Map.delete(@config, :account_id))
      end

      assert_raise RuntimeError, ~r/R2_BUCKET/, fn ->
        R2.signed_get_url("a/b.txt", config: Map.put(@config, :bucket, ""))
      end

      assert_raise RuntimeError, ~r/R2_SECRET_ACCESS_KEY/, fn ->
        R2.signed_get_url("a/b.txt", config: Map.put(@config, :secret_access_key, nil))
      end
    end

    test "error messages do not leak secret values" do
      error =
        assert_raise RuntimeError, fn ->
          R2.signed_get_url("a/b.txt", config: %{@config | account_id: nil})
        end

      refute Exception.message(error) =~ @config.secret_access_key
    end

    test "Storage.signed_get_url/2 dispatches to the configured R2 adapter" do
      old_config = Application.get_env(:language_app, Storage)

      on_exit(fn ->
        Application.put_env(:language_app, Storage, old_config)
      end)

      Application.put_env(:language_app, Storage, adapter: R2, r2: @config)

      url = Storage.signed_get_url("stories/1/audio.mp3", now: @now, expires_in: 120)

      assert String.starts_with?(
               url,
               "https://acct123.r2.cloudflarestorage.com/lang-media/stories/1/audio.mp3?"
             )

      assert url =~ "X-Amz-Expires=120"
    end

    test "invalid keys are rejected before signing" do
      assert_raise ArgumentError, fn ->
        R2.signed_get_url("../secret", config: @config, now: @now)
      end
    end
  end
end
