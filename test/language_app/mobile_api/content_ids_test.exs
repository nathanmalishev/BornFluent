defmodule LanguageApp.MobileAPI.ContentIdsTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.SeedManifest
  alias LanguageApp.Library
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.DictionaryEntry

  setup do
    ContentIds.reset()
    on_exit(fn -> ContentIds.reset() end)
    :ok
  end

  defp manifest_story_count do
    length(SeedManifest.load!()["stories"])
  end

  describe "filesystem paths" do
    test "resolves dataset and manifest paths inside the application priv directory" do
      priv = :code.priv_dir(:language_app) |> List.to_string()

      assert ContentIds.hsk_path() == Path.join(priv, "data/hsk_words.json")
      assert ContentIds.manifest_path() == Path.join(priv, "repo/seed_data/stories.json")
      assert Path.type(ContentIds.hsk_path()) == :absolute
      assert Path.type(ContentIds.manifest_path()) == :absolute
      assert File.regular?(ContentIds.hsk_path())
      assert File.regular?(ContentIds.manifest_path())

      assert ContentIds.hsk_path("es") == Path.join(priv, "data/es/words.json")
      assert ContentIds.manifest_path("es") == Path.join(priv, "repo/seed_data/es/stories.json")
      assert File.regular?(ContentIds.hsk_path("es"))
      assert File.regular?(ContentIds.manifest_path("es"))
    end
  end

  describe "dictionary mobile IDs" do
    test "uses first-occurrence file order for known words" do
      assert ContentIds.dict_mobile_id("你", "nǐ") == 271
      assert ContentIds.dict_mobile_id("谢谢", "xièxie") == 410
      assert ContentIds.dict_mobile_id("今天", "jīntiān") == 181
      assert ContentIds.dict_mobile_id("学校", "xuéxiào") == 421
      assert ContentIds.dict_mobile_id("老师", "lǎoshī") == 209
      assert ContentIds.dict_mobile_id("朋友", "péngyou") == 284
      assert ContentIds.dict_mobile_id("我们", "wǒmen") == 381
    end

    test "exposes 11,008 dictionary entries with deterministic audio keys" do
      entries = ContentIds.dictionary_entries()
      assert length(entries) == 11_008

      nihao = Enum.find(entries, &(&1.simplified == "你"))
      assert nihao.id == 271
      assert nihao.pinyin == "nǐ"
      assert is_list(nihao.definitions)
      assert ContentIds.word_audio_key("你", "nǐ") =~ ~r/^seed\/audio\/words\/[0-9a-f]{24}\.mp3$/
    end

    test "falls back to the first simplified entry when pinyin is missing or wrong" do
      assert ContentIds.dict_mobile_id("你", nil) == 271
      assert ContentIds.dict_mobile_id("你", "wrong-pinyin") == 271
      assert ContentIds.dict_mobile_id("not-a-word", nil) == nil
      assert ContentIds.dict_mobile_id("思齐", nil) == nil
    end

    test "resolves mobile dictionary ID to the DB entry by exact pinyin" do
      exact =
        dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", definitions: ["you"]})

      _alternate =
        dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ-alt", definitions: ["alt"]})

      assert {:ok, %DictionaryEntry{id: id}} = ContentIds.mobile_dict_to_db_entry(271)
      assert id == exact.id
      assert ContentIds.db_entry_to_mobile_dict_id(exact) == 271
    end

    test "falls back to the lowest DB id for the simplified form" do
      first =
        dictionary_entry_fixture(%{simplified: "好", pinyin: "hǎo-alt", definitions: ["good"]})

      second =
        dictionary_entry_fixture(%{simplified: "好", pinyin: "hǎo-alt-2", definitions: ["good"]})

      assert first.id < second.id

      # Mobile id 138 is 好 / hǎo in the HSK dataset.
      assert {:ok, %DictionaryEntry{id: id}} = ContentIds.mobile_dict_to_db_entry(138)
      assert id == first.id
      assert ContentIds.db_entry_to_mobile_dict_id(first) == 138
      assert ContentIds.db_entry_to_mobile_dict_id(second) == 138
    end

    test "maps DB-only custom dictionary entries to stable custom mobile IDs" do
      custom =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      ContentIds.reset()
      mobile_id = ContentIds.db_entry_to_mobile_dict_id(custom)
      assert mobile_id == ContentIds.custom_dict_mobile_id(custom.id)
      assert mobile_id > 11_008

      assert {:ok, %DictionaryEntry{id: id}} = ContentIds.mobile_dict_to_db_entry(mobile_id)
      assert id == custom.id

      dictionary_entry = Enum.find(ContentIds.dictionary_entries(), &(&1.id == mobile_id))
      assert dictionary_entry.simplified == "你好"
      assert dictionary_entry.pinyin == "nǐ hǎo"
      assert dictionary_entry.definitions == ["hello"]

      assert ContentIds.dictionary_entry_data(mobile_id) == dictionary_entry

      # HSK-backed entries still map to their deterministic file-order ID.
      hsk_entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ"})
      assert ContentIds.db_entry_to_mobile_dict_id(hsk_entry) == 271
      assert {:ok, %{id: hsk_id}} = ContentIds.mobile_dict_to_db_entry(271)
      assert hsk_id == hsk_entry.id
    end

    test "refreshes on lookup miss in a fresh request process after DB changes" do
      assert ContentIds.mobile_dict_to_db_entry(271) == :error

      entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ"})

      task =
        Task.async(fn ->
          ContentIds.mobile_dict_to_db_entry(271)
        end)

      assert {:ok, %DictionaryEntry{id: id}} = Task.await(task)
      assert id == entry.id
    end

    test "dictionary definition and audio updates refresh payloads without rebuilding ID cache" do
      custom =
        dictionary_entry_fixture(%{
          simplified: "缓存词",
          pinyin: "huǎncúncí",
          definitions: ["cache word"],
          hsk_level: 1
        })

      ContentIds.reset()
      mobile_id = ContentIds.custom_dict_mobile_id(custom.id)

      assert Enum.find(ContentIds.dictionary_entries(), &(&1.id == mobile_id)).definitions == [
               "cache word"
             ]

      assert ContentIds.build_count() == 1

      {:ok, updated} =
        Vocabulary.update_dictionary_entry(custom, %{definitions: ["cache word", "buffer"]})

      refreshed = Enum.find(ContentIds.dictionary_entries(), &(&1.id == mobile_id))
      assert refreshed.definitions == ["cache word", "buffer"]
      assert ContentIds.dictionary_entry_data(mobile_id).definitions == ["cache word", "buffer"]
      assert ContentIds.build_count() == 1

      {:ok, updated} =
        Vocabulary.update_dictionary_entry(updated, %{audio_url: "seed/audio/words/cached.mp3"})

      assert updated.audio_url == "seed/audio/words/cached.mp3"
      assert Enum.find(ContentIds.dictionary_entries(), &(&1.id == mobile_id))
      assert ContentIds.build_count() == 1
    end

    test "returns :error for unknown or invalid mobile dictionary IDs" do
      assert ContentIds.mobile_dict_to_db_entry(0) == :error
      assert ContentIds.mobile_dict_to_db_entry(-1) == :error
      assert ContentIds.mobile_dict_to_db_entry(999_999) == :error
      assert ContentIds.mobile_dict_to_db_entry("271") == :error
      assert ContentIds.db_entry_to_mobile_dict_id(nil) == nil
      assert ContentIds.db_entry_to_mobile_dict_id(999_999) == nil
    end
  end

  describe "seed story IDs" do
    test "maps seed stories, chapters, and sentences" do
      story = seed_story("seed/covers/authored-hsk1-01.svg", "你好！", 1)
      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      assert ContentIds.seed_story_mobile_id(story) == 1
      assert ContentIds.story_mobile_id(story) == 1
      assert ContentIds.seed_chapter_mobile_id(chapter) == 101
      assert ContentIds.chapter_mobile_id(chapter) == 101
      assert ContentIds.seed_sentence_mobile_id(sentence) == 101_001
      assert ContentIds.sentence_mobile_id(sentence) == 101_001

      assert {:ok, %{id: story_id}} = ContentIds.mobile_story_to_db_story(1)
      assert story_id == story.id
      assert {:ok, %{id: chapter_id}} = ContentIds.mobile_chapter_to_db_chapter(101)
      assert chapter_id == chapter.id
      assert {:ok, %{id: sentence_id}} = ContentIds.mobile_sentence_to_db_sentence(101_001)
      assert sentence_id == sentence.id

      second = seed_story("seed/covers/authored-hsk1-02.svg", "你饿吗？", 1)
      second_chapter = chapter_fixture(second, %{position: 0})
      second_sentence = sentence_fixture(second_chapter, %{position: 0})
      ContentIds.reset()

      assert ContentIds.seed_story_mobile_id(second) == 2
      assert ContentIds.seed_chapter_mobile_id(second_chapter) == 201
      assert ContentIds.seed_sentence_mobile_id(second_sentence) == 201_001
    end

    test "falls back to (hsk_level, title_zh) when cover key is not present" do
      story = seed_story("seed/covers/other.svg", "你好！", 1)
      assert ContentIds.seed_story_mobile_id(story) == 1
    end

    test "resolves unknown story/content IDs to :error" do
      assert ContentIds.mobile_story_to_db_story(999) == :error
      assert ContentIds.mobile_chapter_to_db_chapter(999_999) == :error
      assert ContentIds.mobile_sentence_to_db_sentence(999_999_999) == :error
      assert ContentIds.mobile_story_to_db_story("1") == :error
      assert ContentIds.seed_story_mobile_id(nil) == nil
      assert ContentIds.seed_chapter_mobile_id(nil) == nil
      assert ContentIds.seed_sentence_mobile_id(nil) == nil
    end

    test "uses the compact manifest index when fresh and falls back on invalid cache" do
      index_path = ContentIds.manifest_index_path()
      on_exit(fn -> File.rm(index_path) end)

      assert ContentIds.write_manifest_index!() == :ok

      # Replace the indexed story slug with a sentinel while keeping the
      # manifest metadata (path/mtime/size) untouched, so a reader that hits
      # the compact index returns the sentinel instead of the manifest value.
      payload = index_path |> File.read!() |> :erlang.binary_to_term()

      sentinel_index =
        Map.update!(payload.index, :manifest_stories, fn [first | rest] ->
          [Map.put(first, "slug", "sentinel-slug") | rest]
        end)

      sentinel_index =
        Map.update!(sentinel_index, :manifest_by_mobile_id, fn by_id ->
          Map.update!(by_id, 1, &Map.put(&1, "slug", "sentinel-slug"))
        end)

      File.write!(index_path, :erlang.term_to_binary(%{payload | index: sentinel_index}))
      ContentIds.reset()

      assert ContentIds.manifest_story(1)["slug"] == "sentinel-slug"
      assert length(ContentIds.manifest_stories()) == manifest_story_count()

      File.write!(index_path, "not a valid term")
      ContentIds.reset()

      assert ContentIds.manifest_story(1)["slug"] == "authored-hsk1-01"
      assert length(ContentIds.manifest_stories()) == manifest_story_count()
    end

    test "falls back to the manifest when the cached index is structurally invalid" do
      index_path = ContentIds.manifest_index_path()
      on_exit(fn -> File.rm(index_path) end)

      assert ContentIds.write_manifest_index!() == :ok

      %{path: path, mtime: mtime, size: size, index: valid_index} =
        index_path |> File.read!() |> :erlang.binary_to_term()

      for invalid_index <- [nil, %{}, %{valid_index | manifest_stories: :not_a_list}] do
        File.write!(
          index_path,
          :erlang.term_to_binary(%{
            path: path,
            mtime: mtime,
            size: size,
            index: invalid_index
          })
        )

        ContentIds.reset()

        assert ContentIds.manifest_story(1)["slug"] == "authored-hsk1-01"
        assert length(ContentIds.manifest_stories()) == manifest_story_count()
      end
    end

    test "resolves manifest metadata and slug" do
      story = seed_story("seed/covers/authored-hsk1-01.svg", "你好！", 1)

      assert ContentIds.seed_slug(story) == "authored-hsk1-01"
      assert ContentIds.manifest_story(1)["slug"] == "authored-hsk1-01"
      assert length(ContentIds.manifest_stories()) == manifest_story_count()
    end

    test "preserves legacy mobile story order for existing seed stories" do
      fixture = legacy_mobile_story_order()
      manifest = SeedManifest.load!()
      slugs = Enum.map(manifest["stories"], & &1["slug"])

      assert length(fixture["zh"]) == 123
      assert length(Enum.uniq(fixture["zh"])) == 123
      assert Enum.take(slugs, length(fixture["zh"])) == fixture["zh"]
      assert length(slugs) > length(fixture["zh"])

      # Regression anchors for the reported unrelated-sentence bug: these
      # sentences used to be sent with shifted mobile IDs, so the app looked
      # up a totally different story's sentence.
      assert manifest_sentence(manifest, "authored-hsk2-04", 0, 0) ==
               {"李君，你去过上海吗？", 3_701_001}

      assert manifest_sentence(manifest, "authored-hsk2-08", 0, 0) ==
               {"今天天气真热！", 4_101_001}

      assert manifest_sentence(manifest, "hsk3-7", 1, 3) ==
               {"你回来了！快坐下，饭马上就好。", 10_202_004}

      assert manifest_sentence(manifest, "hsk9-2", 1, 3) ==
               {"老人没有停下，继续寻找，终于在学校操场旁边看见一个中年男子。", 12_102_004}
    end

    test "preserves legacy mobile story order for existing Spanish seed stories" do
      fixture = legacy_mobile_story_order()

      manifest = SeedManifest.load!(SeedManifest.default_path("es"))
      slugs = Enum.map(manifest["stories"], & &1["slug"])

      assert length(fixture["es"]) == 37
      assert length(Enum.uniq(fixture["es"])) == 37
      assert slugs == fixture["es"]

      assert manifest_sentence(manifest, "es1-1", 0, 0) ==
               {"Soy una mujer y vivo en una casa pequeña.", 101_001}

      assert manifest_sentence(manifest, "es6-6", 0, 0) ==
               {"En el estante más alto había un texto invisible.", 3_701_001}
    end

    test "resolves Spanish dictionary IDs and es/seed word audio keys" do
      ContentIds.put_language("es")

      try do
        entries = ContentIds.dictionary_entries()
        assert length(entries) == 549

        hola = Enum.find(entries, &(&1.simplified == "hola"))
        assert hola
        assert hola.pinyin == "hóla"

        assert ContentIds.word_audio_key("hola", "hóla") =~
                 ~r/^es\/seed\/audio\/words\/[0-9a-f]{24}\.mp3$/

        assert ContentIds.dict_mobile_id("hola", "hóla") == hola.id
      after
        ContentIds.put_language("zh")
      end
    end

    test "preserves legacy mobile story order for existing French seed stories" do
      fixture = legacy_mobile_story_order()

      manifest = SeedManifest.load!(SeedManifest.default_path("fr"))
      slugs = Enum.map(manifest["stories"], & &1["slug"])

      assert length(fixture["fr"]) == 19
      assert length(Enum.uniq(fixture["fr"])) == 19
      assert slugs == fixture["fr"]

      assert manifest_sentence(manifest, "fr1-1", 0, 0) ==
               {"J'habite dans une petite maison avec ma famille.", 101_001}

      assert manifest_sentence(manifest, "fr6-3", 0, 0) ==
               {"Il existe une bibliothèque avec tous les livres oubliés.", 1_901_001}
    end

    test "resolves French dictionary IDs and fr/seed word audio keys" do
      ContentIds.put_language("fr")

      try do
        entries = ContentIds.dictionary_entries()
        assert length(entries) == 520

        bonjour = Enum.find(entries, &(&1.simplified == "bonjour"))
        assert bonjour
        assert bonjour.pinyin == "bonjour"

        assert ContentIds.word_audio_key("bonjour", "bonjour") =~
                 ~r/^fr\/seed\/audio\/words\/[0-9a-f]{24}\.mp3$/

        assert ContentIds.dict_mobile_id("bonjour", "bonjour") == bonjour.id

        ContentIds.reset()
        assert ContentIds.build_count() == 0

        assert ContentIds.dict_mobile_id("bonjour", "bonjour") == bonjour.id
        assert ContentIds.build_count() == 1
      after
        ContentIds.put_language("zh")
      end
    end

    test "preserves legacy mobile story order for existing Russian seed stories" do
      fixture = legacy_mobile_story_order()

      manifest = SeedManifest.load!(SeedManifest.default_path("ru"))
      slugs = Enum.map(manifest["stories"], & &1["slug"])

      assert length(fixture["ru"]) == 9
      assert length(Enum.uniq(fixture["ru"])) == 9
      assert Enum.take(slugs, length(fixture["ru"])) == fixture["ru"]
      assert length(slugs) > length(fixture["ru"])
    end

    test "maps DB seed sentences to the mobile IDs of the same legacy story and sentence" do
      story = seed_story("seed/covers/authored-hsk2-04.svg", "你去过上海吗？", 2)
      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0, zh_text: "李君，你去过上海吗？"})

      ContentIds.reset()

      assert ContentIds.seed_story_mobile_id(story) == 37
      assert ContentIds.seed_chapter_mobile_id(chapter) == 3_701
      assert ContentIds.seed_sentence_mobile_id(sentence) == 3_701_001

      assert {:ok, %{id: sentence_id, zh_text: "李君，你去过上海吗？"}} =
               ContentIds.mobile_sentence_to_db_sentence(3_701_001)

      assert sentence_id == sentence.id
    end

    test "custom outbound content and repeated inbound misses do not issue per-object aggregate queries" do
      # Build the cache before creating custom content.
      _ = ContentIds.manifest_stories()

      custom_story =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/no-nplus1.svg"
        })

      chapter = chapter_fixture(custom_story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      parent = self()
      handler_id = "content-ids-query-counter-#{System.unique_integer([:positive])}"

      :ok =
        :telemetry.attach(
          handler_id,
          [:language_app, :repo, :query],
          fn _event, _measurements, %{query: query}, _config ->
            send(parent, {:repo_query, query})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert ContentIds.seed_chapter_mobile_id(chapter) == nil
      assert ContentIds.chapter_mobile_id(chapter) == ContentIds.custom_chapter_id(chapter.id)
      assert ContentIds.seed_sentence_mobile_id(sentence) == nil
      assert ContentIds.sentence_mobile_id(sentence) == ContentIds.custom_sentence_id(sentence.id)

      outbound_queries = collect_repo_queries()
      assert Enum.count(outbound_queries, &(&1 =~ ~r/count\(/i)) == 0

      assert ContentIds.mobile_dict_to_db_entry(999_999) == :error
      assert ContentIds.mobile_dict_to_db_entry(999_999) == :error

      inbound_queries = collect_repo_queries()
      assert Enum.count(inbound_queries, &(&1 =~ ~r/count\(/i)) == 1
    end

    test "extra non-manifest seed rows do not trigger perpetual cache reloads on misses" do
      story = seed_story("seed/covers/authored-hsk1-01.svg", "你好！", 1)
      mapped_chapter = chapter_fixture(story, %{position: 0})
      mapped_sentence = sentence_fixture(mapped_chapter, %{position: 0})
      extra_chapter = chapter_fixture(story, %{position: 99})
      extra_sentence = sentence_fixture(extra_chapter, %{position: 0})

      ContentIds.reset()
      assert ContentIds.seed_chapter_mobile_id(mapped_chapter) == 101
      assert ContentIds.seed_sentence_mobile_id(mapped_sentence) == 101_001

      parent = self()
      handler_id = "content-ids-extra-rows-#{System.unique_integer([:positive])}"

      :ok =
        :telemetry.attach(
          handler_id,
          [:language_app, :repo, :query],
          fn _event, _measurements, %{query: query}, _config ->
            send(parent, {:repo_query, query})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      task =
        Task.async(fn ->
          assert ContentIds.seed_chapter_mobile_id(extra_chapter) == nil
          assert ContentIds.seed_sentence_mobile_id(extra_sentence) == nil
          send(parent, :second_pass)
          assert ContentIds.seed_chapter_mobile_id(extra_chapter) == nil
          assert ContentIds.seed_sentence_mobile_id(extra_sentence) == nil
          :ok
        end)

      assert :ok = Task.await(task)

      {_before, after_second} = collect_queries_around_marker()
      assert after_second == []

      assert ContentIds.seed_chapter_mobile_id(mapped_chapter) == 101
      assert ContentIds.seed_sentence_mobile_id(mapped_sentence) == 101_001
    end

    test "reset clears the cache after DB changes" do
      story = seed_story("seed/covers/authored-hsk1-02.svg", "你饿吗？", 1)
      assert ContentIds.seed_story_mobile_id(story) == 2

      Repo.delete_all(LanguageApp.Library.Chapter)
      _ = Repo.delete_all(LanguageApp.Library.Story)
      ContentIds.reset()

      assert ContentIds.mobile_story_to_db_story(2) == :error
      assert ContentIds.seed_story_mobile_id(story) == 2
    end
  end

  describe "custom offset IDs" do
    test "round-trips without colliding with seed ranges" do
      assert ContentIds.custom_story_id(42) == 1_000_042
      assert ContentIds.decode_custom_story_id(1_000_042) == {:ok, 42}
      assert ContentIds.custom_chapter_id(77) == 10_000_077
      assert ContentIds.decode_custom_chapter_id(10_000_077) == {:ok, 77}
      assert ContentIds.custom_sentence_id(99) == 100_000_099
      assert ContentIds.decode_custom_sentence_id(100_000_099) == {:ok, 99}

      assert ContentIds.decode_custom_story_id(123) == :error
      assert ContentIds.decode_custom_story_id(10_000_077) == :error
      assert ContentIds.decode_custom_chapter_id(12_303) == :error
      assert ContentIds.decode_custom_sentence_id(12_303_006) == :error
      assert ContentIds.decode_custom_story_id("1000001") == :error
    end

    test "resolves custom mobile IDs to DB rows and back" do
      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/test.svg"
        })

      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter)

      mobile_story = ContentIds.story_mobile_id(story)
      mobile_chapter = ContentIds.chapter_mobile_id(chapter)
      mobile_sentence = ContentIds.sentence_mobile_id(sentence)

      assert mobile_story == ContentIds.custom_story_id(story.id)
      assert mobile_chapter == ContentIds.custom_chapter_id(chapter.id)
      assert mobile_sentence == ContentIds.custom_sentence_id(sentence.id)

      assert {:ok, %{id: story_id}} = ContentIds.mobile_story_to_db_story(mobile_story)
      assert story_id == story.id
      assert {:ok, %{id: chapter_id}} = ContentIds.mobile_chapter_to_db_chapter(mobile_chapter)
      assert chapter_id == chapter.id

      assert {:ok, %{id: sentence_id}} =
               ContentIds.mobile_sentence_to_db_sentence(mobile_sentence)

      assert sentence_id == sentence.id
    end
  end

  defp collect_repo_queries(acc \\ []) do
    receive do
      {:repo_query, query} -> collect_repo_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp collect_queries_around_marker do
    collect_queries_around_marker([], [], false)
  end

  defp collect_queries_around_marker(before_acc, after_acc, second?) do
    receive do
      {:repo_query, query} ->
        if second? do
          collect_queries_around_marker(before_acc, [query | after_acc], true)
        else
          collect_queries_around_marker([query | before_acc], after_acc, false)
        end

      :second_pass ->
        collect_queries_around_marker(before_acc, after_acc, true)
    after
      0 -> {Enum.reverse(before_acc), Enum.reverse(after_acc)}
    end
  end

  defp legacy_mobile_story_order do
    Path.expand("../../fixtures/legacy_mobile_story_order.json", __DIR__)
    |> File.read!()
    |> Jason.decode!()
  end

  defp manifest_sentence(manifest, slug, chapter_index, sentence_index) do
    stories = manifest["stories"]

    story_index =
      case Enum.find_index(stories, &(&1["slug"] == slug)) do
        nil -> flunk("missing manifest story #{inspect(slug)}")
        index -> index + 1
      end

    story = Enum.at(stories, story_index - 1)
    chapter = Enum.at(story["chapters"], chapter_index)
    sentence = Enum.at(chapter["sentences"], sentence_index)

    chapter_mobile_id = story_index * 100 + chapter_index + 1
    mobile_id = chapter_mobile_id * 1000 + sentence_index + 1

    assert chapter["position"] in [nil, chapter_index]
    assert sentence["position"] in [nil, sentence_index]

    {sentence["zh_text"], mobile_id}
  end

  defp seed_story(cover, title_zh, hsk_level) do
    attrs = %{
      title_zh: title_zh,
      title_en: "Test",
      description: "Seed story",
      hsk_level: hsk_level,
      cover_image_url: cover,
      status: "published",
      source: "seed",
      verification_status: "passed"
    }

    {:ok, story} = Library.system_create_story(attrs)
    story
  end
end
