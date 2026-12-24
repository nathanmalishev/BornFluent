defmodule LanguageAppWeb.Mobile.MediaManifestTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.MobileAPI.{MediaManifest, SeedReadiness}

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "media-manifest-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(tmp_root, "audio"))
    File.mkdir_p!(Path.join(tmp_root, "covers"))

    File.write!(Path.join(tmp_root, "audio/b.mp3"), "bbb")
    File.write!(Path.join(tmp_root, "audio/a.mp3"), "aa")
    File.write!(Path.join(tmp_root, "covers/c.svg"), "<svg/>")

    original = Application.get_env(:language_app, :mobile_media_manifest_root)
    Application.put_env(:language_app, :mobile_media_manifest_root, tmp_root)
    MediaManifest.reset()

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root, value)
      end

      MediaManifest.reset()
      File.rm_rf(tmp_root)
    end)

    %{root: tmp_root}
  end

  test "returns sorted key entries with byte sizes and full sha256" do
    conn = get(build_conn(), "/api/v1/media-manifest")

    assert conn.status == 200
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

    body = json_response(conn, 200)
    assert is_binary(body["version"]) and byte_size(body["version"]) == 16
    assert [key_a, key_b, key_c] = body["keys"]

    assert key_a == %{
             "key" => "seed/audio/a.mp3",
             "bytes" => 2,
             "sha256" => sha256("aa")
           }

    assert key_b == %{
             "key" => "seed/audio/b.mp3",
             "bytes" => 3,
             "sha256" => sha256("bbb")
           }

    assert key_c == %{
             "key" => "seed/covers/c.svg",
             "bytes" => 6,
             "sha256" => sha256("<svg/>")
           }

    expected_version =
      [key_a, key_b, key_c]
      |> Enum.map_join("\n", fn k -> "#{k["key"]}:#{k["bytes"]}:#{k["sha256"]}" end)
      |> sha256()
      |> binary_part(0, 16)

    assert body["version"] == expected_version
  end

  test "version is stable across calls and the result is cached (not rescanned)" do
    conn1 = get(build_conn(), "/api/v1/media-manifest")
    body1 = json_response(conn1, 200)
    assert MediaManifest.build_count() == 1

    # Change a file on disk without resetting: cached result should stay stable.
    File.write!(Path.join(MediaManifest.root(), "audio/a.mp3"), "changed-content")

    conn2 = get(build_conn(), "/api/v1/media-manifest")
    body2 = json_response(conn2, 200)

    assert MediaManifest.build_count() == 1
    assert body1 == body2
    assert body1["version"] == body2["version"]

    MediaManifest.reset()
    assert MediaManifest.build_count() == 0

    conn3 = get(build_conn(), "/api/v1/media-manifest")
    body3 = json_response(conn3, 200)
    assert MediaManifest.build_count() == 1
    assert body3["version"] != body1["version"]
    assert Enum.find(body3["keys"], &(&1["key"] == "seed/audio/a.mp3"))["bytes"] == 15
  end

  test "missing root returns an empty manifest with a stable version" do
    missing =
      Path.join(System.tmp_dir!(), "missing-manifest-#{System.unique_integer([:positive])}")

    Application.put_env(:language_app, :mobile_media_manifest_root, missing)
    MediaManifest.reset()

    conn = get(build_conn(), "/api/v1/media-manifest")
    body = json_response(conn, 200)

    assert body["keys"] == []
    assert is_binary(body["version"]) and body["version"] != ""
  end

  test "supports HEAD with no body and ignores unknown query params" do
    conn = head(build_conn(), "/api/v1/media-manifest?foo=bar")
    assert conn.status == 200
    assert conn.resp_body in ["", nil]
    assert get_resp_header(conn, "content-type") == ["application/json; charset=utf-8"]
  end

  test "warm/0 builds the manifest cache in a background task" do
    MediaManifest.reset()
    assert {:ok, pid} = MediaManifest.warm()
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
    assert MediaManifest.build_count() == 1
  end

  describe "remote seed readiness" do
    setup do
      original_storage = Application.get_env(:language_app, LanguageApp.Storage, [])

      Application.put_env(
        :language_app,
        LanguageApp.Storage,
        Keyword.put(original_storage, :adapter, LanguageApp.StorageStub)
      )

      SeedReadiness.reset()

      on_exit(fn ->
        Application.put_env(:language_app, LanguageApp.Storage, original_storage)
        SeedReadiness.reset()
      end)

      :ok
    end

    test "returns 503 with Retry-After and no manifest scan before readiness" do
      conn = get(build_conn(), "/api/v1/media-manifest")

      assert conn.status == 503
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert [retry_after] = get_resp_header(conn, "retry-after")
      assert retry_after != ""
      body = json_response(conn, 503)
      assert body["error"]["code"] == "media_unavailable"
      assert MediaManifest.build_count() == 0

      head_conn = head(build_conn(), "/api/v1/media-manifest")
      assert head_conn.status == 503
      assert head_conn.resp_body in ["", nil]
    end

    test "serves the manifest after readiness is marked ready" do
      SeedReadiness.mark_ready()

      conn = get(build_conn(), "/api/v1/media-manifest")
      assert conn.status == 200
      body = json_response(conn, 200)
      assert length(body["keys"]) == 3
    end
  end

  test "local storage is ready even when the readiness flag is cleared" do
    SeedReadiness.reset()
    conn = get(build_conn(), "/api/v1/media-manifest")
    assert conn.status == 200
  end

  test "supports ETag 304 round-trip" do
    conn = get(build_conn(), "/api/v1/media-manifest")
    [etag] = get_resp_header(conn, "etag")

    not_modified =
      build_conn()
      |> put_req_header("if-none-match", etag)
      |> get("/api/v1/media-manifest")

    assert not_modified.status == 304
    assert not_modified.resp_body == ""
  end

  defp sha256(binary) do
    :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
  end
end
