defmodule LanguageApp.Content.PipelineTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{Pipeline, Speech, Timing, Tokenizer}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
  alias LanguageApp.Repo
  alias LanguageApp.Storage.Local
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.DictionaryEntry

  @verification_pass %{
    "passed" => true,
    "score" => 92,
    "issues" => [
      %{
        "category" => "style",
        "severity" => "minor",
        "sentence" => "",
        "description" => "Could repeat one word more."
      }
    ],
    "summary" => "Natural and level-appropriate."
  }

  @verification_fail %{
    "passed" => false,
    "score" => 55,
    "issues" => [
      %{
        "category" => "grammar",
        "severity" => "major",
        "sentence" => "今天是星期三。",
        "description" => "Awkward phrasing in the opening sentence."
      }
    ],
    "summary" => "Needs revision."
  }

  setup do
    start_supervised!(DeepSeekFake)
    start_supervised!(SpeechFake)
    DeepSeekFake.reset()
    SpeechFake.reset()

    for entry <- ContentFixtures.valid_story_entries() do
      {:ok, _} =
        Vocabulary.create_dictionary_entry(%{
          simplified: entry.simplified,
          traditional: entry.simplified,
          pinyin: entry.pinyin,
          definitions: ["test gloss"],
          hsk_level: entry.hsk_level,
          frequency_rank: entry.frequency_rank
        })
    end

    # Extra entries used for out-of-level scenarios.
    for {simplified, pinyin, level} <- [
          {"公园", "gōngyuán", 2},
          {"咖啡", "kāfēi", 3},
          {"邻居", "línjū", 5}
        ] do
      {:ok, _} =
        Vocabulary.create_dictionary_entry(%{
          simplified: simplified,
          traditional: simplified,
          pinyin: pinyin,
          definitions: ["test gloss"],
          hsk_level: level,
          frequency_rank: 5000
        })
    end

    prefix = "test-content-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    %{prefix: prefix, index: Tokenizer.load_index()}
  end

  defp pipeline_opts(context, extra \\ []) do
    Keyword.merge(
      [
        slug: "test-story",
        key_prefix: context.prefix,
        deepseek: DeepSeekFake,
        speech: SpeechFake,
        dictionary_index: context.index,
        max_attempts: 3
      ],
      extra
    )
  end

  defp sentence_texts do
    ContentFixtures.valid_story()["chapters"]
    |> Enum.flat_map(& &1["sentences"])
    |> Enum.map(& &1["zh_text"])
  end

  defp out_of_level_story do
    ContentFixtures.valid_story()
    |> update_in(["chapters", Access.at(0), "sentences", Access.at(0)], fn sentence ->
      %{
        sentence
        | "zh_text" => "今天，我看到邻居。",
          "pinyin" => "Jīntiān, wǒ kàndào línjū.",
          "en_text" => "Today, I saw my neighbor."
      }
    end)
  end

  describe "generate_story/2 success" do
    test "validates, verifies, generates audio/timings/cover and auto-publishes", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      assert record["status"] == "published"
      assert record["verification_status"] == "passed"
      assert record["slug"] == "test-story"
      assert record["hsk_level"] == 1
      assert record["title_zh"] == "在学校的一天"
      assert is_binary(record["verified_at"])
      assert is_binary(record["published_at"])
      assert record["cover_image_url"] == "#{context.prefix}/covers/test-story.svg"
      assert record["verification"]["score"] == 92
      assert record["verification"]["passed"] == true
      assert record["generation"]["attempts"] == 1
      assert record["verification_notes"] =~ "AI verifier passed"
      assert record["verification_notes"] =~ "score 92"

      assert length(record["chapters"]) == 3

      # Audio keys, durations and cumulative sentence offsets.
      for {chapter, chapter_idx} <- Enum.with_index(record["chapters"]) do
        chapter_no = chapter_idx + 1

        assert chapter["audio_url"] ==
                 "#{context.prefix}/audio/test-story/chapter-#{chapter_no}.mp3"

        assert is_integer(chapter["audio_duration_ms"]) and chapter["audio_duration_ms"] > 0

        sentences = chapter["sentences"]
        assert length(sentences) == 4

        {expected_offset, _} =
          Enum.reduce(sentences, {0, nil}, fn sentence, {offset, _} ->
            sentence_no = sentence["position"] + 1

            assert sentence["audio_url"] ==
                     "#{context.prefix}/audio/test-story/chapter-#{chapter_no}/sentence-#{sentence_no}.mp3"

            assert sentence["english_audio_url"] ==
                     "#{context.prefix}/audio/test-story/chapter-#{chapter_no}/sentence-#{sentence_no}-en.mp3"

            assert File.exists?(Path.join(Local.root(), sentence["english_audio_url"]))

            assert sentence["audio_start_ms"] == offset
            assert is_integer(sentence["audio_end_ms"])
            assert sentence["audio_end_ms"] > sentence["audio_start_ms"]
            duration = sentence["audio_end_ms"] - sentence["audio_start_ms"]

            # Token timings are integers within the sentence clip, monotonic.
            starts = Enum.map(sentence["tokens"], & &1["start_ms"])
            assert Enum.all?(starts, &is_integer/1)

            for token <- sentence["tokens"] do
              assert is_integer(token["start_ms"]) and is_integer(token["end_ms"])
              assert token["start_ms"] >= 0
              assert token["end_ms"] >= token["start_ms"]
              assert token["end_ms"] <= duration
              assert is_integer(token["char_start"]) and is_integer(token["char_end"])
              assert token["char_end"] > token["char_start"]
            end

            assert starts == Enum.sort(starts)
            assert sentence["audio_end_ms"] == offset + duration
            {offset + duration, duration}
          end)

        assert expected_offset == chapter["audio_duration_ms"]
      end

      # Files were stored through Storage (Local adapter).
      cover_path = Path.join(Local.root(), record["cover_image_url"])
      assert File.exists?(cover_path)
      assert File.read!(cover_path) =~ "<svg"
      assert File.read!(cover_path) =~ "在学校的一天"

      for chapter <- record["chapters"] do
        chapter_path = Path.join(Local.root(), chapter["audio_url"])
        assert File.exists?(chapter_path)

        chapter_bytes = File.read!(chapter_path)

        sentence_bytes =
          chapter["sentences"]
          |> Enum.map(fn sentence ->
            File.read!(Path.join(Local.root(), sentence["audio_url"]))
          end)
          |> IO.iodata_to_binary()

        # Chapter audio is the raw byte concatenation of its sentence clips.
        assert chapter_bytes == sentence_bytes
        assert byte_size(sentence_bytes) > 0
      end

      # Each distinct dictionary word also gets a standalone pronunciation clip.
      assert length(record["word_audio"]) > 0

      for word <- record["word_audio"] do
        assert word["audio_url"] =~ "#{context.prefix}/audio/words/"
        assert File.exists?(Path.join(Local.root(), word["audio_url"]))

        entry =
          Vocabulary.get_dictionary_entry_by_simplified(word["simplified"], word["pinyin"])

        assert entry.audio_url == word["audio_url"]
      end

      # One generation call and one independent verification call.
      calls = DeepSeekFake.calls()
      assert Enum.map(calls, & &1.type) == [:story, :verify]
      [story_call, verify_call] = calls
      assert story_call.level == 1
      assert verify_call.level == 1
      assert length(SpeechFake.calls()) == 24 + length(record["word_audio"])
    end

    test "sentence offsets match Timing.sentence_offsets/1", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])
      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      for chapter <- record["chapters"] do
        durations =
          Enum.map(chapter["sentences"], fn s -> s["audio_end_ms"] - s["audio_start_ms"] end)

        expected = Timing.sentence_offsets(durations)

        assert Enum.map(chapter["sentences"], fn s ->
                 Map.take(s, ["audio_start_ms", "audio_end_ms"])
               end) ==
                 Enum.map(expected, fn o ->
                   %{"audio_start_ms" => o.audio_start_ms, "audio_end_ms" => o.audio_end_ms}
                 end)
      end
    end
  end

  describe "coverage-targeted generation (required_words)" do
    test "passes required words to generation/verification and records coverage", context do
      required = [%{simplified: "学校", pinyin: "xuéxiào", definitions: ["school"]}]
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      assert {:ok, record} =
               Pipeline.generate_story(1, pipeline_opts(context, required_words: required))

      assert record["coverage"] == %{
               "required_words" => ["学校"],
               "present_words" => ["学校"],
               "missing_words" => [],
               "required_count" => 1,
               "present_count" => 1
             }

      [story_call, verify_call] = DeepSeekFake.calls()
      assert story_call.type == :story
      assert [%{simplified: "学校"}] = story_call.opts[:required_words]
      assert verify_call.type == :verify
      assert [%{simplified: "学校"}] = verify_call.opts[:required_words]
    end

    test "retries with missing required words in feedback and succeeds", context do
      required = [%{simplified: "咖啡", pinyin: "kāfēi", definitions: ["coffee"]}]

      with_coffee =
        ContentFixtures.valid_story()
        |> update_in(
          ["chapters", Access.at(0), "sentences", Access.at(0)],
          fn sentence ->
            %{
              sentence
              | "zh_text" => "今天，我在学校喝咖啡。",
                "pinyin" => "Jīntiān, wǒ zài xuéxiào hē kāfēi.",
                "en_text" => "Today, I drink coffee at school."
            }
          end
        )

      DeepSeekFake.set(
        story: [ContentFixtures.valid_story(), with_coffee],
        verify: [@verification_pass]
      )

      assert {:ok, record} =
               Pipeline.generate_story(1, pipeline_opts(context, required_words: required))

      assert record["generation"]["attempts"] == 2
      assert record["coverage"]["required_words"] == ["咖啡"]
      assert record["coverage"]["present_words"] == ["咖啡"]

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 2
      assert Enum.at(story_calls, 1).feedback =~ "missing_required_word"
      assert Enum.at(story_calls, 1).feedback =~ "咖啡"
    end

    test "bounded failure when required words never appear", context do
      required = [%{simplified: "咖啡", pinyin: "kāfēi", definitions: ["coffee"]}]

      DeepSeekFake.set(
        story: fn _level, _opts -> ContentFixtures.valid_story() end,
        verify: [@verification_pass]
      )

      assert {:error, failure} =
               Pipeline.generate_story(
                 1,
                 pipeline_opts(context, required_words: required, max_attempts: 2)
               )

      assert failure.stage == :deterministic_validation
      assert Enum.any?(failure.errors, &(&1.code == :missing_required_word))
      assert Enum.all?(DeepSeekFake.calls(), &(&1.type == :story))
    end
  end

  describe "retries with feedback" do
    test "retries generation when deterministic validation finds out-of-level words", context do
      DeepSeekFake.set(
        story: [out_of_level_story(), ContentFixtures.valid_story()],
        verify: [@verification_pass]
      )

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      assert record["status"] == "published"
      assert record["generation"]["attempts"] == 2

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 2
      # First call has no feedback; second includes deterministic feedback.
      assert story_calls |> Enum.at(0) |> Map.get(:feedback) == nil
      feedback = story_calls |> Enum.at(1) |> Map.get(:feedback)
      assert feedback =~ "out_of_level"
      assert feedback =~ "邻居"
      assert feedback =~ "HSK 5"
    end

    test "retries generation when the AI verifier rejects a story", context do
      second_story =
        ContentFixtures.valid_story()
        |> Map.put("title_zh", "学校的一天")
        |> Map.put("title_en", "A Day at School")

      DeepSeekFake.set(
        story: [ContentFixtures.valid_story(), second_story],
        verify: [@verification_fail, @verification_pass]
      )

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      assert record["title_zh"] == "学校的一天"
      assert record["generation"]["attempts"] == 2

      calls = DeepSeekFake.calls()
      story_calls = Enum.filter(calls, &(&1.type == :story))
      verify_calls = Enum.filter(calls, &(&1.type == :verify))
      assert length(story_calls) == 2
      assert length(verify_calls) == 2

      feedback = Enum.at(story_calls, 1).feedback
      assert feedback =~ "AI verifier rejected"
      assert feedback =~ "Awkward phrasing"
      assert feedback =~ "score 55"
    end

    test "retries after a generation adapter error and succeeds", context do
      DeepSeekFake.set(
        story: [{:error, :timeout}, ContentFixtures.valid_story()],
        verify: [@verification_pass]
      )

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context, max_attempts: 2))
      assert record["generation"]["attempts"] == 2

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert Enum.at(story_calls, 1).feedback =~ "generation call failed"
    end
  end

  describe "bounded failures" do
    test "stops after max_attempts deterministic failures and never verifies or publishes",
         context do
      DeepSeekFake.set(
        story: fn _level, _opts -> out_of_level_story() end,
        verify: [@verification_pass]
      )

      assert {:error, failure} =
               Pipeline.generate_story(
                 1,
                 pipeline_opts(context, max_attempts: 2, slug: "never-published")
               )

      assert failure.stage == :deterministic_validation
      assert length(failure.attempts) == 2
      assert Enum.any?(failure.errors, &(&1.code == :out_of_level))

      calls = DeepSeekFake.calls()
      assert Enum.all?(calls, &(&1.type == :story))
      assert length(calls) == 2

      # No story was persisted/published and no storage files were written.
      refute Repo.get_by(LanguageApp.Library.Story, title_zh: "在学校的一天")
      refute File.exists?(Path.join(Local.root(), "#{context.prefix}/covers/never-published.svg"))
    end

    test "stops after max_attempts verifier rejections", context do
      DeepSeekFake.set(
        story: fn _level, _opts -> ContentFixtures.valid_story() end,
        verify: fn _story, _level, _opts -> @verification_fail end
      )

      assert {:error, failure} =
               Pipeline.generate_story(1, pipeline_opts(context, max_attempts: 2))

      assert failure.stage == :verification
      assert failure.verification.score == 55
      assert length(failure.attempts) == 2
      assert Enum.count(DeepSeekFake.calls(), &(&1.type == :verify)) == 2
      assert SpeechFake.calls() == []
    end

    test "assigns consistent distinct voices per character and narrator", context do
      DeepSeekFake.set(story: [ContentFixtures.dialogue_story()], verify: [@verification_pass])

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      cast = record["cast"]
      assert cast["characters"] == ["妈妈", "老师"]

      assert cast["genders"] == %{
               "narrator" => "female",
               "妈妈" => "female",
               "老师" => "male"
             }

      voices = cast["voices"]
      assert Map.keys(voices) |> Enum.sort() == ["narrator", "妈妈", "老师"]
      assert length(Enum.uniq(Map.values(voices))) == 3
      assert Enum.all?(Map.values(voices), &(&1 in Speech.voices()))
      assert Speech.voice_gender(voices["narrator"]) == :female
      assert Speech.voice_gender(voices["妈妈"]) == :female
      assert Speech.voice_gender(voices["老师"]) == :male

      speaker_by_text =
        for chapter <- ContentFixtures.dialogue_story()["chapters"],
            sentence <- chapter["sentences"],
            into: %{} do
          {sentence["zh_text"], sentence["speaker"]}
        end

      calls = SpeechFake.calls()
      sentence_calls = Enum.filter(calls, &Map.has_key?(speaker_by_text, &1.text))
      english_calls = Enum.filter(calls, &(&1.opts[:voice] == Speech.english_voice()))

      word_calls =
        Enum.reject(calls, fn call ->
          Map.has_key?(speaker_by_text, call.text) or
            call.opts[:voice] == Speech.english_voice()
        end)

      assert length(sentence_calls) == 12
      assert length(english_calls) == 12
      assert length(word_calls) == length(record["word_audio"])

      for call <- sentence_calls do
        speaker = Map.fetch!(speaker_by_text, call.text)
        assert call.opts[:voice] == voices[speaker]
      end

      assert Enum.all?(word_calls, &(&1.opts[:voice] == Speech.default_voice()))
      assert Enum.any?(sentence_calls, &(&1.opts[:voice] == voices["妈妈"]))
      assert Enum.any?(sentence_calls, &(&1.opts[:voice] == voices["老师"]))
    end

    test "persist_draft stores cast characters and sentence speakers", context do
      DeepSeekFake.set(story: [ContentFixtures.dialogue_story()])

      assert {:ok, draft} = Pipeline.generate_draft(1, pipeline_opts(context))

      assert {:ok, story} = Pipeline.persist_draft(1, draft, pipeline_opts(context))
      assert story.cast["characters"] == ["妈妈", "老师"]

      full = Library.get_story_with_content(story.id)
      speakers = full.chapters |> Enum.flat_map(& &1.sentences) |> Enum.map(& &1.speaker)
      assert "妈妈" in speakers
      assert "老师" in speakers
      assert Enum.all?(speakers, &(&1 in ["narrator", "妈妈", "老师"]))
    end

    test "persist_draft stores sentence HSK from tokens differing from story level", context do
      story_fixture =
        ContentFixtures.valid_story()
        |> update_in(["chapters", Access.at(0), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence("我去公园。", "Wǒ qù gōngyuán.", "I go to the park.")
        end)

      DeepSeekFake.set(story: [story_fixture])

      assert {:ok, draft} = Pipeline.generate_draft(1, pipeline_opts(context))
      assert {:ok, story} = Pipeline.persist_draft(1, draft, pipeline_opts(context))

      full = Library.get_story_with_content(story.id)
      first_sentence = full.chapters |> hd() |> Map.get(:sentences) |> hd()
      assert first_sentence.hsk_level == 2
    end

    test "persist_draft rolls back the story tree when after_persist fails", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()])
      assert {:ok, draft} = Pipeline.generate_draft(1, pipeline_opts(context))

      opts = pipeline_opts(context, after_persist: fn _story -> {:error, :boom} end)

      assert {:error, {:after_persist_failed, :boom}} =
               Pipeline.persist_draft(1, draft, opts)

      assert Repo.aggregate(Library.Story, :count, :id) == 0
      assert Repo.aggregate(Library.Chapter, :count, :id) == 0
      assert Repo.aggregate(Library.Sentence, :count, :id) == 0
      assert Repo.aggregate(Library.Token, :count, :id) == 0
    end

    test "uses one voice for every sentence in a story and honors a pinned voice", context do
      sentence_texts = sentence_texts()

      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      assert {:ok, record} = Pipeline.generate_story(1, pipeline_opts(context))

      calls = SpeechFake.calls()
      sentence_calls = Enum.filter(calls, &(&1.text in sentence_texts))

      word_calls =
        Enum.filter(calls, fn call ->
          call.text not in sentence_texts and call.opts[:voice] != Speech.english_voice()
        end)

      assert length(word_calls) == length(record["word_audio"])
      assert Enum.all?(word_calls, &(&1.opts[:voice] == Speech.default_voice()))

      [voice] =
        sentence_calls
        |> Enum.map(& &1.opts[:voice])
        |> Enum.uniq()

      assert voice in Speech.voices()

      SpeechFake.reset()
      Repo.update_all(DictionaryEntry, set: [audio_url: nil])
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      assert {:ok, _record} =
               Pipeline.generate_story(
                 1,
                 pipeline_opts(context, speech_opts: [voice: "zh-CN-YunxiNeural"])
               )

      pinned_calls = SpeechFake.calls()
      pinned_sentence_calls = Enum.filter(pinned_calls, &(&1.text in sentence_texts))

      pinned_word_calls =
        Enum.filter(pinned_calls, fn call ->
          call.text not in sentence_texts and call.opts[:voice] != Speech.english_voice()
        end)

      assert pinned_sentence_calls
             |> Enum.map(& &1.opts[:voice])
             |> Enum.uniq() == ["zh-CN-YunxiNeural"]

      assert pinned_word_calls != []
      assert Enum.all?(pinned_word_calls, &(&1.opts[:voice] == Speech.default_voice()))

      assert pinned_calls
             |> Enum.filter(&(&1.opts[:voice] == Speech.english_voice()))
             |> length() == 12
    end

    test "fails cleanly when the speech provider fails", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])
      SpeechFake.set(speech: fn _text, _opts -> {:error, :tts_unavailable} end)

      assert {:error, failure} = Pipeline.generate_story(1, pipeline_opts(context))
      assert failure.stage == :audio
      assert inspect(failure.reason) =~ "tts_unavailable"
    end
  end
end
