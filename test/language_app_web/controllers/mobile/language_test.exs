defmodule LanguageAppWeb.Mobile.LanguageTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.MobileAPI.MediaManifest

  test "dictionary defaults to Chinese and supports Russian via language param", %{conn: conn} do
    zh_conn = get(conn, "/api/v1/dictionary")
    assert zh_conn.status == 200
    zh_body = Jason.decode!(zh_conn.resp_body)
    assert body_contains?(zh_body["entries"], "simplified", "你")

    ru_conn = get(conn, "/api/v1/dictionary?language=ru")
    assert ru_conn.status == 200
    ru_body = Jason.decode!(ru_conn.resp_body)
    assert body_contains?(ru_body["entries"], "simplified", "я")
    assert body_contains?(ru_body["entries"], "pinyin", "я́")
    refute body_contains?(ru_body["entries"], "simplified", "你")

    ru_entry = Enum.find(ru_body["entries"], &(&1["simplified"] == "я"))
    assert ru_entry["audioKey"] =~ ~r/^ru\/seed\/audio\/words\//

    bad_conn = get(conn, "/api/v1/dictionary?language=xx")
    assert bad_conn.status == 422
    assert Jason.decode!(bad_conn.resp_body)["error"]["fields"]["language"]
  end

  test "practice config is disabled for Russian and Chinese keeps provider availability", %{
    conn: conn
  } do
    ru_conn = get(conn, "/api/v1/practice/config?language=ru")
    assert ru_conn.status == 200
    assert Jason.decode!(ru_conn.resp_body)["enabled"] == false

    zh_conn = get(conn, "/api/v1/practice/config?language=zh")
    assert zh_conn.status == 200
    assert is_boolean(Jason.decode!(zh_conn.resp_body)["enabled"])
  end

  test "Russian media manifest lists ru/seed keys separately" do
    dir = Path.join(System.tmp_dir!(), "ru_media_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "audio"))
    File.write!(Path.join(dir, "audio/a.mp3"), "mp3")

    old = Application.get_env(:language_app, :mobile_media_manifest_root_ru)
    Application.put_env(:language_app, :mobile_media_manifest_root_ru, dir)
    MediaManifest.reset()

    on_exit(fn ->
      case old do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root_ru)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root_ru, value)
      end

      MediaManifest.reset()
      File.rm_rf(dir)
    end)

    payload = MediaManifest.manifest("ru")
    assert payload.version =~ ~r/^[0-9a-f]{16}$/
    assert [%{"key" => "ru/seed/audio/a.mp3"}] = payload.keys
  end

  test "community levels for Russian return CEFR levels 1..6", %{conn: conn} do
    story_fixture(%{
      language_code: "ru",
      source: "custom",
      status: "published",
      hsk_level: 2
    })

    ru_conn = get(conn, "/api/v1/community/levels?language=ru")
    assert ru_conn.status == 200
    levels = Jason.decode!(ru_conn.resp_body)["levels"]
    assert Enum.map(levels, & &1["level"]) == [1, 2, 3, 4, 5, 6]
    assert Enum.find(levels, &(&1["level"] == 2))["count"] == 1
  end

  defp body_contains?(entries, key, value) when is_list(entries) do
    Enum.any?(entries, fn entry -> Map.get(entry, key) == value end)
  end
end
