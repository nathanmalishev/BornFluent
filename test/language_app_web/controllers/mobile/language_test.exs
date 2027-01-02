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

  test "dictionary supports Spanish via language param", %{conn: conn} do
    es_conn = get(conn, "/api/v1/dictionary?language=es")
    assert es_conn.status == 200
    es_body = Jason.decode!(es_conn.resp_body)
    assert body_contains?(es_body["entries"], "simplified", "hola")
    assert body_contains?(es_body["entries"], "pinyin", "hóla")
    refute body_contains?(es_body["entries"], "simplified", "你")
    refute body_contains?(es_body["entries"], "simplified", "я")

    hola = Enum.find(es_body["entries"], &(&1["simplified"] == "hola"))
    assert hola["audioKey"] =~ ~r/^es\/seed\/audio\/words\//
  end

  test "dictionary supports French via language param", %{conn: conn} do
    fr_conn = get(conn, "/api/v1/dictionary?language=fr")
    assert fr_conn.status == 200
    fr_body = Jason.decode!(fr_conn.resp_body)
    assert body_contains?(fr_body["entries"], "simplified", "bonjour")
    assert body_contains?(fr_body["entries"], "pinyin", "bonjour")
    refute body_contains?(fr_body["entries"], "simplified", "你")
    refute body_contains?(fr_body["entries"], "simplified", "я")

    bonjour = Enum.find(fr_body["entries"], &(&1["simplified"] == "bonjour"))
    assert bonjour["audioKey"] =~ ~r/^fr\/seed\/audio\/words\//
  end

  test "practice config is disabled for Russian and Spanish; Chinese keeps provider availability",
       %{
         conn: conn
       } do
    es_conn = get(conn, "/api/v1/practice/config?language=es")
    assert es_conn.status == 200
    assert Jason.decode!(es_conn.resp_body)["enabled"] == false

    ru_conn = get(conn, "/api/v1/practice/config?language=ru")
    assert ru_conn.status == 200
    assert Jason.decode!(ru_conn.resp_body)["enabled"] == false

    zh_conn = get(conn, "/api/v1/practice/config?language=zh")
    assert zh_conn.status == 200
    assert is_boolean(Jason.decode!(zh_conn.resp_body)["enabled"])
  end

  test "practice config is disabled for French", %{conn: conn} do
    fr_conn = get(conn, "/api/v1/practice/config?language=fr")
    assert fr_conn.status == 200
    assert Jason.decode!(fr_conn.resp_body)["enabled"] == false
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

  test "catalog returns Spanish stories with CEFR levels", %{conn: conn} do
    manifest_story =
      LanguageApp.Content.SeedManifest.load!(LanguageApp.Content.SeedManifest.default_path("es"))[
        "stories"
      ]
      |> hd()

    story_fixture(%{
      language_code: "es",
      hsk_level: manifest_story["hsk_level"],
      title_zh: manifest_story["title_zh"],
      title_en: manifest_story["title_en"],
      description: manifest_story["description"],
      cover_image_url: manifest_story["cover_image_url"],
      status: "published",
      source: "seed"
    })

    es_conn = get(conn, "/api/v1/catalog?language=es")
    assert es_conn.status == 200
    body = Jason.decode!(es_conn.resp_body)
    assert length(body["stories"]) >= 1
    assert Enum.any?(body["stories"], &(&1["slug"] == manifest_story["slug"]))
    assert Enum.all?(body["stories"], &(&1["hskLevel"] in 1..6))
  end

  test "catalog returns French stories with CEFR levels", %{conn: conn} do
    manifest_story =
      LanguageApp.Content.SeedManifest.load!(LanguageApp.Content.SeedManifest.default_path("fr"))[
        "stories"
      ]
      |> hd()

    story_fixture(%{
      language_code: "fr",
      hsk_level: manifest_story["hsk_level"],
      title_zh: manifest_story["title_zh"],
      title_en: manifest_story["title_en"],
      description: manifest_story["description"],
      cover_image_url: manifest_story["cover_image_url"],
      status: "published",
      source: "seed"
    })

    fr_conn = get(conn, "/api/v1/catalog?language=fr")
    assert fr_conn.status == 200
    body = Jason.decode!(fr_conn.resp_body)
    assert length(body["stories"]) >= 1
    assert Enum.any?(body["stories"], &(&1["slug"] == manifest_story["slug"]))
    assert Enum.all?(body["stories"], &(&1["hskLevel"] in 1..6))
  end

  test "French media manifest lists fr/seed keys separately" do
    dir = Path.join(System.tmp_dir!(), "fr_media_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "audio"))
    File.write!(Path.join(dir, "audio/c.mp3"), "mp3")

    old = Application.get_env(:language_app, :mobile_media_manifest_root_fr)
    Application.put_env(:language_app, :mobile_media_manifest_root_fr, dir)
    MediaManifest.reset()

    on_exit(fn ->
      case old do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root_fr)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root_fr, value)
      end

      MediaManifest.reset()
      File.rm_rf(dir)
    end)

    payload = MediaManifest.manifest("fr")
    assert payload.version =~ ~r/^[0-9a-f]{16}$/
    assert [%{"key" => "fr/seed/audio/c.mp3"}] = payload.keys
  end

  test "Spanish media manifest lists es/seed keys separately" do
    dir = Path.join(System.tmp_dir!(), "es_media_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "audio"))
    File.write!(Path.join(dir, "audio/b.mp3"), "mp3")

    old = Application.get_env(:language_app, :mobile_media_manifest_root_es)
    Application.put_env(:language_app, :mobile_media_manifest_root_es, dir)
    MediaManifest.reset()

    on_exit(fn ->
      case old do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root_es)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root_es, value)
      end

      MediaManifest.reset()
      File.rm_rf(dir)
    end)

    payload = MediaManifest.manifest("es")
    assert payload.version =~ ~r/^[0-9a-f]{16}$/
    assert [%{"key" => "es/seed/audio/b.mp3"}] = payload.keys
  end

  test "community levels for Spanish return CEFR levels 1..6", %{conn: conn} do
    story_fixture(%{
      language_code: "es",
      source: "custom",
      status: "published",
      hsk_level: 2
    })

    es_conn = get(conn, "/api/v1/community/levels?language=es")
    assert es_conn.status == 200
    levels = Jason.decode!(es_conn.resp_body)["levels"]
    assert Enum.map(levels, & &1["level"]) == [1, 2, 3, 4, 5, 6]
    assert Enum.find(levels, &(&1["level"] == 2))["count"] == 1
  end

  test "community levels for French return CEFR levels 1..6", %{conn: conn} do
    story_fixture(%{
      language_code: "fr",
      source: "custom",
      status: "published",
      hsk_level: 2
    })

    fr_conn = get(conn, "/api/v1/community/levels?language=fr")
    assert fr_conn.status == 200
    levels = Jason.decode!(fr_conn.resp_body)["levels"]
    assert Enum.map(levels, & &1["level"]) == [1, 2, 3, 4, 5, 6]
    assert Enum.find(levels, &(&1["level"] == 2))["count"] == 1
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
