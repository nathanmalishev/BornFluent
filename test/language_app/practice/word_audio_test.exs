defmodule LanguageApp.Practice.WordAudioTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Practice
  alias LanguageApp.Practice.WordAudio
  alias LanguageApp.Practice.Workers.PrepareWordAudio
  alias LanguageApp.Storage.Local

  @audio_bytes :binary.copy("M", 600)

  setup do
    prefix = "test-word-audio-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    old_word_audio = Application.get_env(:language_app, WordAudio)
    old_key = System.get_env("AZURE_SPEECH_KEY")
    old_region = System.get_env("AZURE_SPEECH_REGION")

    on_exit(fn ->
      restore_env(WordAudio, old_word_audio)
      restore_env_var("AZURE_SPEECH_KEY", old_key)
      restore_env_var("AZURE_SPEECH_REGION", old_region)
    end)

    System.delete_env("AZURE_SPEECH_KEY")
    System.delete_env("AZURE_SPEECH_REGION")

    %{prefix: prefix}
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)

  defp restore_env_var(name, nil), do: System.delete_env(name)
  defp restore_env_var(name, value), do: System.put_env(name, value)

  defp word_entry(attrs \\ %{}) do
    dictionary_entry_fixture(
      Map.merge(
        %{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          hsk_level: 1
        },
        Map.new(attrs)
      )
    )
  end

  defp audio_plug(parent, audio \\ @audio_bytes) do
    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        parent,
        {:azure_request, conn.method, conn.host, conn.request_path, Map.new(conn.req_headers),
         body}
      )

      conn
      |> Plug.Conn.put_resp_content_type("audio/mpeg")
      |> Plug.Conn.send_resp(200, audio)
    end
  end

  defp failure_plug(parent, status) do
    fn conn ->
      send(parent, {:azure_failure, status})
      Plug.Conn.send_resp(conn, status, "upstream failure")
    end
  end

  defp synth_opts(prefix, entry, plug, extra \\ []) do
    Keyword.merge(
      [
        api_key: "test-azure-key-123",
        region: "eastasia",
        voice: "zh-CN-XiaoyiNeural",
        storage_key: "#{prefix}/word-#{entry.id}.mp3",
        req_options: [plug: plug]
      ],
      extra
    )
  end

  describe "SSML and configuration" do
    test "build_ssml escapes XML special characters" do
      assert WordAudio.build_ssml("你好 & <世界> \"x\" 'y'", "zh-CN-XiaoxiaoNeural") ==
               "<speak version='1.0' xml:lang='zh-CN'><voice name='zh-CN-XiaoxiaoNeural'>你好 &amp; &lt;世界&gt; &quot;x&quot; &apos;y&apos;</voice></speak>"

      assert WordAudio.escape_xml("a & b < c > d \" e ' f") ==
               "a &amp; b &lt; c &gt; d &quot; e &apos; f"
    end

    test "reports configured? and returns :not_configured without a request", %{prefix: prefix} do
      entry = word_entry()

      refute WordAudio.configured?(api_key: nil, region: nil)
      assert WordAudio.configured?(api_key: "k", region: "eastasia")

      parent = self()
      plug = failure_plug(parent, 500)

      assert {:error, :not_configured} =
               WordAudio.ensure_audio(entry,
                 api_key: nil,
                 region: nil,
                 storage_key: "#{prefix}/nope.mp3",
                 req_options: [plug: plug]
               )

      refute_receive {:azure_failure, _}
      assert Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}") == nil
    end

    test "rejects invalid entries" do
      assert {:error, :invalid_entry} = WordAudio.ensure_audio(%{id: nil, simplified: "你好"})
      assert {:error, :invalid_entry} = WordAudio.ensure_audio(%{id: 1, simplified: ""})
      assert {:error, :invalid_entry} = WordAudio.ensure_audio("not-an-entry")
    end
  end

  describe "synthesis and caching" do
    test "generates via Azure REST, stores MP3, upserts contour, and reuses cache", %{
      prefix: prefix
    } do
      entry = word_entry()
      parent = self()
      opts = synth_opts(prefix, entry, audio_plug(parent))

      assert {:ok, result} = WordAudio.ensure_audio(entry, opts)

      key = "#{prefix}/word-#{entry.id}.mp3"
      assert result.storage_key == key
      assert result.voice == "zh-CN-XiaoxiaoNeural"
      assert result.duration_ms == 100
      assert URI.parse(result.url).path == "/uploads/#{key}"

      storage_path = Path.join(Local.root(), key)
      assert File.read!(storage_path) == @audio_bytes

      assert_receive {:azure_request, "POST", "eastasia.tts.speech.microsoft.com",
                      "/cognitiveservices/v1", headers, body}

      assert headers["ocp-apim-subscription-key"] == "test-azure-key-123"
      assert headers["content-type"] == "application/ssml+xml"

      assert headers["x-microsoft-outputformat"] ==
               "audio-24khz-48kbitrate-mono-mp3"

      assert body == WordAudio.build_ssml("你好", "zh-CN-XiaoxiaoNeural")

      contour = Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}")
      assert contour.audio_storage_key == key
      assert contour.text == "你好"
      assert contour.pinyin_numeric == "ni3 hao3"
      assert contour.voice == "zh-CN-XiaoxiaoNeural"
      assert contour.duration_ms == 100

      # Second call uses the cache — no Azure request even with bad/no credentials.
      second_plug = failure_plug(parent, 500)
      cached_opts = Keyword.put(opts, :req_options, plug: second_plug)

      assert {:ok, cached} =
               WordAudio.ensure_audio(
                 entry,
                 Keyword.merge(cached_opts, api_key: nil, region: nil)
               )

      refute_receive {:azure_failure, _}
      assert URI.parse(cached.url).path == URI.parse(result.url).path
      assert cached.storage_key == key
      assert cached.duration_ms == 100
      assert cached.voice == "zh-CN-XiaoxiaoNeural"
      assert Repo.aggregate(LanguageApp.Practice.ReferenceContour, :count) == 1

      # Practice.ensure_word_audio/2 wrapper hits the same cache.
      assert {:ok, wrapped} = Practice.ensure_word_audio(entry, cached_opts)
      assert URI.parse(wrapped.url).path == URI.parse(result.url).path
      assert wrapped.storage_key == result.storage_key

      # Explicit duration_ms option overrides the size estimate; force bypasses cache.
      forced_plug = audio_plug(parent, @audio_bytes)

      forced_opts =
        Keyword.merge(opts,
          force: true,
          duration_ms: 1234,
          req_options: [plug: forced_plug],
          storage_key: "#{prefix}/forced-#{entry.id}.mp3"
        )

      assert {:ok, forced} = WordAudio.ensure_audio(entry, forced_opts)
      assert forced.duration_ms == 1234
      assert forced.storage_key == "#{prefix}/forced-#{entry.id}.mp3"
      assert_receive {:azure_request, "POST", _, _, _, _}
    end

    test "uses the Russian default voice and ru-RU locale for Russian entries", %{
      prefix: prefix
    } do
      entry =
        word_entry(%{
          language_code: "ru",
          simplified: "привет",
          pinyin: "приве́т"
        })

      parent = self()
      opts = synth_opts(prefix, entry, audio_plug(parent))

      assert {:ok, result} = WordAudio.ensure_audio(entry, opts)
      assert result.voice == "ru-RU-SvetlanaNeural"
      assert_receive {:azure_request, "POST", _, _, _, body}
      assert body == WordAudio.build_ssml("привет", "ru-RU-SvetlanaNeural")
      assert body =~ "xml:lang='ru-RU'"
    end

    test "regenerates a cached contour whose voice does not match the entry language", %{
      prefix: prefix
    } do
      entry =
        word_entry(%{
          language_code: "ru",
          simplified: "пока",
          pinyin: "пока́"
        })

      parent = self()
      opts = synth_opts(prefix, entry, audio_plug(parent))
      assert {:ok, _result} = WordAudio.ensure_audio(entry, opts)
      assert_receive {:azure_request, "POST", _, _, _, _}

      contour = Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}")

      contour
      |> Ecto.Changeset.change(
        voice: "zh-CN-XiaoxiaoNeural",
        contour: [%{"f0" => [120, 130]}]
      )
      |> Repo.update!()

      assert {:ok, refreshed} =
               WordAudio.ensure_audio(
                 entry,
                 Keyword.put(opts, :req_options, plug: audio_plug(parent))
               )

      assert refreshed.voice == "ru-RU-SvetlanaNeural"
      assert_receive {:azure_request, "POST", _, _, _, _}

      refreshed_contour =
        Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}")

      assert refreshed_contour.voice == "ru-RU-SvetlanaNeural"
      assert refreshed_contour.contour == nil
    end

    test "always uses the default female voice even when another voice is configured", %{
      prefix: prefix
    } do
      entry = word_entry(%{simplified: "不是", pinyin: "bùshì"})
      parent = self()

      opts =
        synth_opts(prefix, entry, audio_plug(parent))
        |> Keyword.delete(:voice)
        |> Keyword.put(:voice, nil)

      assert {:ok, result} = WordAudio.ensure_audio(entry, opts)
      assert result.voice == "zh-CN-XiaoxiaoNeural"
      assert_receive {:azure_request, _, _, _, _, body1}
      assert body1 == WordAudio.build_ssml("不是", "zh-CN-XiaoxiaoNeural")

      entry2 = word_entry(%{simplified: "一起", pinyin: "yīqǐ"})
      opts2 = synth_opts(prefix, entry2, audio_plug(parent), voice: "invalid voice; drop table")
      assert {:ok, result2} = WordAudio.ensure_audio(entry2, opts2)
      assert result2.voice == "zh-CN-XiaoxiaoNeural"
      assert_receive {:azure_request, _, _, _, _, body2}
      assert body2 == WordAudio.build_ssml("一起", "zh-CN-XiaoxiaoNeural")

      entry3 = word_entry(%{simplified: "老师", pinyin: "lǎoshī"})
      opts3 = synth_opts(prefix, entry3, audio_plug(parent), voice: "zh-CN-YunxiNeural")
      assert {:ok, result3} = WordAudio.ensure_audio(entry3, opts3)
      assert result3.voice == "zh-CN-XiaoxiaoNeural"
      assert_receive {:azure_request, _, _, _, _, body3}
      assert body3 == WordAudio.build_ssml("老师", "zh-CN-XiaoxiaoNeural")
    end

    test "maps HTTP, timeout and transport failures without leaking the key", %{
      prefix: prefix
    } do
      entry = word_entry()
      parent = self()

      opts = synth_opts(prefix, entry, failure_plug(parent, 401))

      error = WordAudio.ensure_audio(entry, opts)
      assert {:error, {:azure_tts_failed, 401}} = error
      refute inspect(error) =~ "test-azure-key"
      assert_receive {:azure_failure, 401}

      timeout_plug = fn conn -> Req.Test.transport_error(conn, :timeout) end

      assert {:error, :timeout} =
               WordAudio.ensure_audio(
                 entry,
                 Keyword.put(opts, :req_options, plug: timeout_plug)
               )

      refused_plug = fn conn -> Req.Test.transport_error(conn, :econnrefused) end

      assert {:error, :request_failed} =
               WordAudio.ensure_audio(
                 entry,
                 Keyword.put(opts, :req_options, plug: refused_plug)
               )

      assert Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}") == nil
      refute File.exists?(Path.join(Local.root(), "#{prefix}/word-#{entry.id}.mp3"))
    end
  end

  describe "PrepareWordAudio worker" do
    test "performs generation via config, reuses cache, and cancels missing/unconfigured", %{
      prefix: prefix
    } do
      entry = word_entry()
      parent = self()

      Application.put_env(:language_app, WordAudio,
        api_key: "worker-azure-key",
        region: "eastasia",
        voice: "zh-CN-XiaoxiaoNeural",
        storage_key: "#{prefix}/worker-#{entry.id}.mp3",
        req_options: [plug: audio_plug(parent)]
      )

      assert {:ok, result} = perform_job(PrepareWordAudio, %{dictionary_entry_id: entry.id})
      assert result.dictionary_entry_id == entry.id
      assert result.storage_key == "#{prefix}/worker-#{entry.id}.mp3"
      assert result.duration_ms == 100
      assert result.voice == "zh-CN-XiaoxiaoNeural"
      assert_receive {:azure_request, "POST", _, _, _, _}

      assert {:ok, cached} = perform_job(PrepareWordAudio, %{dictionary_entry_id: entry.id})
      assert cached.storage_key == result.storage_key
      refute_receive {:azure_request, _, _, _, _, _}

      assert {:cancel, "word not found: 999999"} =
               perform_job(PrepareWordAudio, %{dictionary_entry_id: 999_999})

      assert {:cancel, "invalid dictionary_entry_id"} =
               perform_job(PrepareWordAudio, %{dictionary_entry_id: "abc"})

      assert {:cancel, "invalid args: %{\"foo\" => \"bar\"}"} =
               perform_job(PrepareWordAudio, %{foo: "bar"})

      Application.put_env(:language_app, WordAudio, api_key: nil, region: nil)
      entry2 = word_entry(%{simplified: "不是", pinyin: "bùshì"})

      assert {:cancel, "word audio is not configured"} =
               perform_job(PrepareWordAudio, %{dictionary_entry_id: entry2.id})
    end

    test "returns retryable error on Azure failure", %{prefix: prefix} do
      entry = word_entry()
      parent = self()

      Application.put_env(:language_app, WordAudio,
        api_key: "worker-azure-key",
        region: "eastasia",
        storage_key: "#{prefix}/worker-fail-#{entry.id}.mp3",
        req_options: [plug: failure_plug(parent, 503)]
      )

      assert {:error, {:azure_tts_failed, 503}} =
               perform_job(PrepareWordAudio, %{dictionary_entry_id: entry.id})
    end
  end
end
