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
    test "builds a presigned R2 GET URL with region auto and stable daily cache window" do
      url = R2.signed_get_url("covers/hsk1-hello.jpg", config: @config, now: @now)
      uri = URI.parse(url)

      assert uri.scheme == "https"
      assert uri.host == "acct123.r2.cloudflarestorage.com"
      assert uri.path == "/lang-media/covers/hsk1-hello.jpg"

      params = URI.decode_query(uri.query)

      assert params["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"

      assert params["X-Amz-Credential"] ==
               "AKIAFIXEDKEYID/20260101/auto/s3/aws4_request"

      # Signing time is quantized to the start of the UTC day and the expiry
      # covers the rest of the window plus the default 1 hour TTL.
      assert params["X-Amz-Date"] == "20260101T000000Z"
      assert params["X-Amz-Expires"] == "90000"
      assert params["X-Amz-SignedHeaders"] == "host"
      assert params["X-Amz-Signature"] =~ ~r/^[0-9a-f]{64}$/
    end

    test "respects a custom expires_in and cache_window" do
      url =
        R2.signed_get_url("audio/a.mp3",
          config: @config,
          now: @now,
          expires_in: 900,
          cache_window: 0
        )

      params = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert params["X-Amz-Date"] == "20260101T093000Z"
      assert params["X-Amz-Expires"] == "900"

      windowed =
        R2.signed_get_url("audio/a.mp3", config: @config, now: @now, expires_in: 900)

      windowed_params = windowed |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert windowed_params["X-Amz-Expires"] == "87300"
    end

    test "is stable within a cache window and changes at the window boundary" do
      first = R2.signed_get_url("a/b.txt", config: @config, now: @now)
      second = R2.signed_get_url("a/b.txt", config: @config, now: @now)
      assert first == second

      same_day = R2.signed_get_url("a/b.txt", config: @config, now: ~U[2026-01-01 23:59:59Z])
      assert first == same_day

      next_day = R2.signed_get_url("a/b.txt", config: @config, now: ~U[2026-01-02 00:00:01Z])
      refute first == next_day
    end

    test "falls back to exact-time signing when the combined expiry exceeds R2's limit" do
      url =
        R2.signed_get_url("audio/a.mp3", config: @config, now: @now, expires_in: 604_800)

      params = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert params["X-Amz-Date"] == "20260101T093000Z"
      assert params["X-Amz-Expires"] == "604800"

      # Exactly at the limit still quantizes to the cache window.
      boundary =
        R2.signed_get_url("audio/a.mp3", config: @config, now: @now, expires_in: 518_400)

      boundary_params = boundary |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert boundary_params["X-Amz-Date"] == "20260101T000000Z"
      assert boundary_params["X-Amz-Expires"] == "604800"
    end

    test "rejects expires_in values outside the R2 presign limit" do
      for bad <- [0, -1, 604_801, "3600"] do
        assert_raise ArgumentError, ~r/expires_in must be an integer/, fn ->
          R2.signed_get_url("a/b.txt", config: @config, now: @now, expires_in: bad)
        end
      end

      assert_raise ArgumentError, ~r/expires_in must be an integer/, fn ->
        R2.signed_put_url("a/b.txt", config: @config, now: @now, expires_in: 604_801)
      end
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

  describe "head/2" do
    test "sends SigV4-signed HEAD headers and parses etag/content-length" do
      parent = self()

      plug = fn conn ->
        send(parent, {:head_request, conn.method, conn.req_headers})

        conn
        |> Plug.Conn.put_resp_header("etag", "\"abc123\"")
        |> Plug.Conn.put_resp_header("content-length", "42")
        |> Plug.Conn.send_resp(200, "")
      end

      assert {:ok, %{etag: "\"abc123\"", content_length: 42}} =
               R2.head("seed/covers/hsk1-1.svg",
                 config: @config,
                 now: @now,
                 req_options: [plug: plug]
               )

      assert_receive {:head_request, "HEAD", headers}
      headers = Map.new(headers)

      assert headers["authorization"] =~
               "AWS4-HMAC-SHA256 Credential=AKIAFIXEDKEYID/20260101/auto/s3/aws4_request"

      assert headers["authorization"] =~ "SignedHeaders=host;x-amz-content-sha256;x-amz-date"
      assert headers["x-amz-date"] == "20260101T093000Z"

      assert headers["x-amz-content-sha256"] ==
               :crypto.hash(:sha256, "") |> Base.encode16(case: :lower)

      refute inspect(headers) =~ @config.secret_access_key
    end

    test "returns :missing for 404 and {:error, reason} for other failures" do
      missing_plug = fn conn -> Plug.Conn.send_resp(conn, 404, "") end

      assert R2.head("seed/covers/missing.svg",
               config: @config,
               now: @now,
               req_options: [plug: missing_plug]
             ) == :missing

      error_plug = fn conn -> Plug.Conn.send_resp(conn, 500, "upstream error") end

      assert {:error, {:http_error, 500, _body}} =
               R2.head("seed/covers/error.svg",
                 config: @config,
                 now: @now,
                 req_options: [plug: error_plug]
               )
    end

    test "returns nil etag/content_length when headers are absent" do
      plug = fn conn -> Plug.Conn.send_resp(conn, 200, "") end

      assert {:ok, %{etag: nil, content_length: content_length}} =
               R2.head("a/b.txt", config: @config, now: @now, req_options: [plug: plug])

      assert content_length in [nil, 0]
    end

    test "raises on invalid keys and missing configuration without leaking secrets" do
      assert_raise ArgumentError, fn ->
        R2.head("../secret", config: @config, now: @now)
      end

      error =
        assert_raise RuntimeError, ~r/R2_ACCESS_KEY_ID/, fn ->
          R2.head("a/b.txt", config: %{@config | access_key_id: nil}, now: @now)
        end

      refute Exception.message(error) =~ @config.secret_access_key
    end
  end

  describe "get/2" do
    test "sends SigV4-signed GET headers and returns the body" do
      parent = self()

      plug = fn conn ->
        send(parent, {:get_request, conn.method, Map.new(conn.req_headers)})
        Plug.Conn.send_resp(conn, 200, ~s({"version":1}))
      end

      assert {:ok, ~s({"version":1})} =
               R2.get("seed/_seed_assets_manifest.json",
                 config: @config,
                 now: @now,
                 req_options: [plug: plug]
               )

      assert_receive {:get_request, "GET", headers}

      assert headers["authorization"] =~
               "AWS4-HMAC-SHA256 Credential=AKIAFIXEDKEYID/20260101/auto/s3/aws4_request"
    end

    test "returns :missing for 404 and errors for other failures" do
      missing_plug = fn conn -> Plug.Conn.send_resp(conn, 404, "") end

      assert R2.get("a/b.txt", config: @config, now: @now, req_options: [plug: missing_plug]) ==
               :missing

      error_plug = fn conn -> Plug.Conn.send_resp(conn, 500, "upstream error") end

      assert {:error, {:http_error, 500, "upstream error"}} =
               R2.get("a/b.txt", config: @config, now: @now, req_options: [plug: error_plug])
    end
  end

  describe "put/4" do
    test "sends a SigV4-signed PUT with body, content-type, and cache-control" do
      parent = self()

      plug = fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(parent, {:put_request, conn.method, Map.new(conn.req_headers), body})
        Plug.Conn.send_resp(conn, 200, "")
      end

      assert {:ok, "seed/covers/hsk1-1.svg"} =
               R2.put("seed/covers/hsk1-1.svg", "<svg/>", "image/svg+xml",
                 config: @config,
                 now: @now,
                 req_options: [plug: plug]
               )

      assert_receive {:put_request, "PUT", headers, "<svg/>"}
      assert headers["content-type"] == "image/svg+xml"
      assert headers["cache-control"] == "public, max-age=0, must-revalidate"

      assert headers["authorization"] =~
               "AWS4-HMAC-SHA256 Credential=AKIAFIXEDKEYID/20260101/auto/s3/aws4_request"

      assert headers["authorization"] =~
               "SignedHeaders=cache-control;content-type;host;x-amz-content-sha256;x-amz-date"

      assert headers["x-amz-date"] == "20260101T093000Z"
    end

    test "allows overriding or omitting cache-control on put" do
      parent = self()

      plug = fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(parent, {:put_request, Map.new(conn.req_headers), body})
        Plug.Conn.send_resp(conn, 200, "")
      end

      assert {:ok, "a/custom.txt"} =
               R2.put("a/custom.txt", "body", "text/plain",
                 config: @config,
                 now: @now,
                 cache_control: "private, max-age=60",
                 req_options: [plug: plug]
               )

      assert_receive {:put_request, custom_headers, _body}
      assert custom_headers["cache-control"] == "private, max-age=60"

      assert {:ok, "a/none.txt"} =
               R2.put("a/none.txt", "body", "text/plain",
                 config: @config,
                 now: @now,
                 cache_control: nil,
                 req_options: [plug: plug]
               )

      assert_receive {:put_request, no_cache_headers, _body}
      refute Map.has_key?(no_cache_headers, "cache-control")
    end

    test "returns HTTP errors" do
      plug = fn conn -> Plug.Conn.send_resp(conn, 403, "denied") end

      assert {:error, {:http_error, 403, "denied"}} =
               R2.put("a/b.txt", "body", "text/plain",
                 config: @config,
                 now: @now,
                 req_options: [plug: plug]
               )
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

      url =
        Storage.signed_get_url("stories/1/audio.mp3",
          now: @now,
          expires_in: 120,
          cache_window: 0
        )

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
