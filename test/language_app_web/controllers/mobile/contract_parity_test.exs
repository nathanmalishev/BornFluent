defmodule LanguageAppWeb.Mobile.ContractParityTest do
  @moduledoc """
  ExUnit mirror of the mobile app's `api.contract.test.ts` acceptance flow
  against the seeded Phoenix mobile API (`/api/v1`).
  """
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.DevSeed
  alias LanguageApp.MobileAPI.MediaManifest
  alias LanguageApp.Practice.Assessment.Fake, as: AssessmentFake
  alias LanguageApp.Storage.Local

  @password "password1234"

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "mobile-contract-#{System.unique_integer([:positive])}")

    uploads_root = Path.join(tmp_root, "uploads")
    seed_root = Path.join(uploads_root, "seed")
    File.mkdir_p!(Path.join(seed_root, "audio"))
    File.write!(Path.join(seed_root, "audio/sample.mp3"), String.duplicate("0123456789", 50))

    original_storage = Application.get_env(:language_app, LanguageApp.Storage, [])
    original_manifest_root = Application.get_env(:language_app, :mobile_media_manifest_root)

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      original_storage
      |> Keyword.put(:adapter, Local)
      |> Keyword.put(
        :local,
        Keyword.put(Keyword.get(original_storage, :local, []), :root, uploads_root)
      )
    )

    Application.put_env(:language_app, :mobile_media_manifest_root, seed_root)

    on_exit(fn ->
      Application.put_env(:language_app, LanguageApp.Storage, original_storage)

      case original_manifest_root do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root, value)
      end

      MediaManifest.reset()
      File.rm_rf(tmp_root)
    end)

    start_supervised!(DeepSeekFake)
    DeepSeekFake.reset()
    original_deepseek = Application.get_env(:language_app, LanguageApp.Content.DeepSeek)
    Application.put_env(:language_app, LanguageApp.Content.DeepSeek, adapter: DeepSeekFake)

    on_exit(fn ->
      case original_deepseek do
        nil -> Application.delete_env(:language_app, LanguageApp.Content.DeepSeek)
        value -> Application.put_env(:language_app, LanguageApp.Content.DeepSeek, value)
      end
    end)

    start_supervised!(AssessmentFake)
    AssessmentFake.reset()

    # Dictionary entries used by seeded vocabulary, catalog tokens, validation,
    # and community story tokens.
    entries =
      Map.new(
        [
          {"谢谢", "xièxie", 1},
          {"我们", "wǒmen", 1},
          {"今天", "jīntiān", 1},
          {"学校", "xuéxiào", 1},
          {"朋友", "péngyou", 1},
          {"老师", "lǎoshī", 1},
          {"你", "nǐ", 1},
          {"好", "hǎo", 1},
          {"苹果", "píngguǒ", 3},
          {"香蕉", "xiāngjiāo", 1},
          {"猫", "māo", 2}
        ],
        fn {simplified, pinyin, level} ->
          entry =
            dictionary_entry_fixture(%{
              simplified: simplified,
              pinyin: pinyin,
              definitions: ["definition of #{simplified}"],
              hsk_level: level
            })

          {simplified, entry}
        end
      )

    story1 =
      story_fixture(%{
        status: "published",
        source: "seed",
        cover_image_url: "seed/covers/authored-hsk1-01.svg",
        title_zh: "你好！",
        title_en: "Hello!",
        hsk_level: 1
      })

    chapter1 =
      chapter_fixture(story1, %{
        position: 0,
        audio_url: "seed/audio/authored-hsk1-01/chapter-1.mp3",
        audio_duration_ms: 36_144
      })

    sentence1 =
      sentence_fixture(chapter1, %{
        position: 0,
        hsk_level: 1,
        zh_text: "你好！",
        pinyin: "Nǐ hǎo!",
        en_text: "Hello!",
        speaker: "思齐",
        audio_url: "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3",
        english_audio_url: "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3",
        audio_start_ms: 0,
        audio_end_ms: 1872
      })

    token_fixture(sentence1, %{
      position: 0,
      surface: "你",
      pinyin: "nǐ",
      hsk_level: 1,
      dictionary_entry_id: entries["你"].id,
      char_start: 0,
      char_end: 1,
      start_ms: 50,
      end_ms: 450
    })

    story2 =
      story_fixture(%{
        status: "published",
        source: "seed",
        cover_image_url: "seed/covers/authored-hsk1-02.svg",
        title_zh: "你饿吗？",
        title_en: "Are You Hungry?",
        hsk_level: 1
      })

    chapter2 = chapter_fixture(story2, %{position: 0})

    sentence_fixture(chapter2, %{
      position: 0,
      hsk_level: 1,
      zh_text: "你饿吗？",
      pinyin: "Nǐ è ma?",
      en_text: "Are you hungry?"
    })

    DevSeed.seed!(ensure_content: false)

    {:ok, demo} = Accounts.authenticate_user("demo", @password)
    demo_token = mobile_token_for(demo)

    %{
      demo: demo,
      demo_token: demo_token,
      entries: entries,
      tmp_root: tmp_root
    }
  end

  test "health, ping, auth lifecycle, validation envelopes, and 401s", %{demo_token: demo_token} do
    health = get(build_conn(), "/health")
    assert health.status == 200
    assert text_response(health, 200) == "ok"

    ping = get(build_conn(), "/ping")
    assert ping.status == 200
    assert json_response(ping, 200)["status"] == "ok"

    login =
      post(build_conn(), "/api/v1/auth/login", %{
        "username" => "demo",
        "password" => @password
      })

    assert login.status == 200
    login_body = json_response(login, 200)
    assert is_binary(login_body["token"])
    token = login_body["token"]

    me = get(put_bearer(build_conn(), token), "/api/v1/me")
    assert me.status == 200
    me_body = json_response(me, 200)
    assert me_body["user"]["username"] == "demo"
    assert me_body["user"]["credits"] == 150
    assert is_map(me_body["settings"])

    bad_login =
      post(build_conn(), "/api/v1/auth/login", %{
        "username" => "demo",
        "password" => "wrong-password"
      })

    assert bad_login.status == 401

    username = "contract_#{System.unique_integer([:positive])}"

    register =
      post(build_conn(), "/api/v1/auth/register", %{
        "username" => username,
        "password" => @password,
        "password_confirmation" => @password
      })

    assert register.status == 201
    register_body = json_response(register, 201)
    new_token = register_body["token"]
    assert is_binary(new_token)
    assert register_body["user"]["username"] == username

    new_me = get(put_bearer(build_conn(), new_token), "/api/v1/me")
    assert json_response(new_me, 200)["user"]["username"] == username

    logout = delete(put_bearer(build_conn(), new_token), "/api/v1/auth/session")
    assert logout.status == 204
    assert logout.resp_body == ""

    after_logout = get(put_bearer(build_conn(), new_token), "/api/v1/me")
    assert after_logout.status == 401

    restored = get(put_bearer(build_conn(), token), "/api/v1/me")
    assert restored.status == 200
    assert json_response(restored, 200)["user"]["username"] == "demo"

    invalid =
      post(build_conn(), "/api/v1/auth/register", %{
        "username" => "x",
        "password" => "short"
      })

    assert invalid.status == 422
    invalid_body = json_response(invalid, 422)
    assert invalid_body["error"]
    assert invalid_body["error"]["code"]

    for path <- ["/api/v1/sync", "/api/v1/me", "/api/v1/community/liked"] do
      conn = get(build_conn(), path)
      assert conn.status == 401, "expected 401 for #{path}"
      assert json_response(conn, 401)["error"]["code"]
    end

    _ = demo_token
  end

  test "catalog, dictionary, and media with ETag, Range, 416, and traversal rejection" do
    catalog = get(build_conn(), "/api/v1/catalog")
    assert catalog.status == 200
    [etag] = get_resp_header(catalog, "etag")
    catalog_body = json_response(catalog, 200)
    assert length(catalog_body["stories"]) > 0
    assert is_list(catalog_body["stories"]) and hd(catalog_body["stories"])["chapters"]
    assert catalog_body["version"]

    not_modified =
      build_conn()
      |> put_req_header("if-none-match", etag)
      |> get("/api/v1/catalog")

    assert not_modified.status == 304

    dictionary = get(build_conn(), "/api/v1/dictionary")
    assert dictionary.status == 200
    dictionary_body = json_response(dictionary, 200)
    assert length(dictionary_body["entries"]) > 1000
    assert hd(dictionary_body["entries"])["audioKey"] =~ ~r/^seed\/audio\/words\//

    manifest = get(build_conn(), "/api/v1/media-manifest")
    assert manifest.status == 200
    manifest_body = json_response(manifest, 200)
    assert length(manifest_body["keys"]) > 0

    media_key =
      Enum.find_value(manifest_body["keys"], fn k ->
        if String.ends_with?(k["key"], ".mp3"), do: k["key"]
      end)

    assert media_key

    full = get(build_conn(), "/api/v1/media/#{media_key}")
    assert full.status == 200
    assert get_resp_header(full, "accept-ranges") == ["bytes"]
    [content_length] = get_resp_header(full, "content-length")
    total = String.to_integer(content_length)
    assert total > 0

    range =
      build_conn()
      |> put_req_header("range", "bytes=0-99")
      |> get("/api/v1/media/#{media_key}")

    assert range.status == 206
    assert [content_range] = get_resp_header(range, "content-range")
    assert content_range =~ ~r/^bytes 0-99\//
    assert byte_size(range.resp_body) == 100

    bad_range =
      build_conn()
      |> put_req_header("range", "bytes=#{total + 10}-")
      |> get("/api/v1/media/#{media_key}")

    assert bad_range.status == 416

    traversal = get(build_conn(), "/api/v1/media/..%2F..%2Fpackage.json")
    assert traversal.status in [400, 403, 404]
  end

  test "sync get/post round-trip", %{demo_token: demo_token} do
    sync = get(put_bearer(build_conn(), demo_token), "/api/v1/sync")
    assert sync.status == 200
    sync_body = json_response(sync, 200)
    assert length(sync_body["wordProgress"]) > 0
    story_ids = Enum.map(sync_body["storyProgress"], & &1["storyId"])
    assert 1 in story_ids

    post_sync =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/sync", %{
        "baseRevision" => sync_body["revision"],
        "settings" => sync_body["settings"],
        "wordProgress" => sync_body["wordProgress"],
        "categories" => sync_body["categories"],
        "storyProgress" => sync_body["storyProgress"],
        "listeningMisses" => sync_body["listeningMisses"]
      })

    assert post_sync.status == 200
    posted = json_response(post_sync, 200)
    assert posted["serverState"]["revision"] >= sync_body["revision"]
  end

  test "community list, upvote toggle, liked, levels, and custom endpoints", %{
    demo_token: demo_token
  } do
    list = get(put_bearer(build_conn(), demo_token), "/api/v1/community/stories")
    assert list.status == 200
    list_body = json_response(list, 200)
    assert length(list_body["stories"]) > 0
    story_entry = hd(list_body["stories"])
    assert story_entry["story"]["id"]
    assert story_entry["story"]["chapters"]
    assert story_entry["author_username"]
    assert is_list(story_entry["word_list"])

    before_count = story_entry["upvotes_count"]
    mobile_id = story_entry["story"]["id"]

    up =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/community/stories/#{mobile_id}/upvote")

    assert up.status == 200
    up_body = json_response(up, 200)
    assert up_body["upvoted"] == not story_entry["upvoted"]
    assert up_body["upvotes_count"] == before_count + if(up_body["upvoted"], do: 1, else: -1)

    down =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/community/stories/#{mobile_id}/upvote")

    assert down.status == 200
    down_body = json_response(down, 200)
    assert down_body["upvoted"] == story_entry["upvoted"]
    assert down_body["upvotes_count"] == before_count

    liked = get(put_bearer(build_conn(), demo_token), "/api/v1/community/liked")
    assert liked.status == 200
    assert is_list(json_response(liked, 200)["stories"])

    levels = get(build_conn(), "/api/v1/community/levels")
    assert levels.status == 200
    assert is_list(json_response(levels, 200)["levels"])

    options = get(put_bearer(build_conn(), demo_token), "/api/v1/custom/options")
    assert options.status == 200
    options_body = json_response(options, 200)
    assert length(options_body["voices"]) > 0
    assert options_body["max_story_tokens"] == %{"min" => 30, "max" => 500, "default" => 90}
    assert options_body["credit_cost_per_token"] == 1

    validation =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/custom/word-list/validate", %{"text" => "苹果 香蕉 猫"})

    assert validation.status == 200
    validation_body = json_response(validation, 200)
    assert is_list(validation_body["recognized"])
    assert length(validation_body["recognized"]) > 0

    requests = get(put_bearer(build_conn(), demo_token), "/api/v1/custom/requests")
    assert requests.status == 200
    requests_body = json_response(requests, 200)
    assert is_number(requests_body["credits"])
    assert is_list(requests_body["requests"])

    invalid_create =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/custom/requests", %{
        "kind" => "word_list",
        "format" => "story",
        "hsk_level" => 99,
        "max_story_tokens" => 10
      })

    assert invalid_create.status == 422
    assert json_response(invalid_create, 422)["error"]["code"] == "validation_error"
  end

  test "listening grade fail/pass and misses", %{demo_token: demo_token} do
    catalog = get(build_conn(), "/api/v1/catalog") |> json_response(200)

    sentence =
      catalog["stories"]
      |> hd()
      |> Map.fetch!("chapters")
      |> hd()
      |> Map.fetch!("sentences")
      |> hd()

    DeepSeekFake.set(grade: [%{"score" => 30}, %{"score" => 100}])

    fail =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/listening/grade", %{
        "sentence_id" => sentence["id"],
        "answer" => "definitely wrong"
      })

    assert fail.status == 200
    fail_body = json_response(fail, 200)
    assert fail_body["score"] < 80
    assert fail_body["passed"] == false

    pass =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/listening/grade", %{
        "sentence_id" => sentence["id"],
        "answer" => sentence["zhText"]
      })

    assert pass.status == 200
    pass_body = json_response(pass, 200)
    assert pass_body["score"] >= 80
    assert pass_body["passed"] == true

    misses = get(put_bearer(build_conn(), demo_token), "/api/v1/listening/misses")
    assert misses.status == 200
    misses_body = json_response(misses, 200)
    assert misses_body["missed_counts"]
    assert is_list(misses_body["focus_sentence_ids"])
  end

  test "practice config and multipart assess", %{demo_token: demo_token, tmp_root: tmp_root} do
    config = get(build_conn(), "/api/v1/practice/config")
    assert config.status == 200
    assert is_boolean(json_response(config, 200)["enabled"])

    catalog = get(build_conn(), "/api/v1/catalog") |> json_response(200)

    word_target_id =
      catalog["stories"]
      |> hd()
      |> Map.fetch!("chapters")
      |> hd()
      |> Map.fetch!("sentences")
      |> hd()
      |> Map.fetch!("tokens")
      |> Enum.find_value(fn token ->
        if token["dictionaryEntryId"], do: token["dictionaryEntryId"]
      end)

    assert word_target_id

    upload_path = Path.join(tmp_root, "contract-test.webm")
    File.write!(upload_path, <<1, 2, 3>>)

    upload = %Plug.Upload{
      path: upload_path,
      filename: "test.webm",
      content_type: "audio/webm"
    }

    assess =
      put_bearer(build_conn(), demo_token)
      |> post("/api/v1/practice/assess", %{
        "kind" => "word",
        "target_id" => Integer.to_string(word_target_id),
        "audio" => upload
      })

    assert assess.status in [200, 503]

    if assess.status == 503 do
      assert json_response(assess, 503)["error"]["code"] == "assessment_unavailable"
    else
      body = json_response(assess, 200)
      assert is_integer(body["attempt_id"])
      assert body["result"]["kind"] == "word"
    end
  end
end
