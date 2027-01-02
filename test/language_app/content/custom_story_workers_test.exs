defmodule LanguageApp.Content.CustomStoryWorkersTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{DeepSeek, Pipeline, Speech}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake

  alias LanguageApp.Content.Workers.{
    GenerateAudioWorker,
    GenerateStoryWorker,
    VerifyStoryWorker
  }

  import ExUnit.CaptureLog

  alias LanguageApp.{Accounts, CustomStories, Library, Vocabulary}
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Storage.Local

  @verification_pass %{
    "passed" => true,
    "score" => 91,
    "issues" => [],
    "summary" => "Publishable."
  }

  @verification_fail %{
    "passed" => false,
    "score" => 40,
    "issues" => [
      %{
        "category" => "translation",
        "severity" => "major",
        "sentence" => "今天是星期三。",
        "description" => "Translation is wrong."
      }
    ],
    "summary" => "Needs work."
  }

  setup do
    start_supervised!(DeepSeekFake)
    start_supervised!(SpeechFake)
    DeepSeekFake.reset()
    SpeechFake.reset()

    old_deepseek = Application.get_env(:language_app, DeepSeek)
    old_speech = Application.get_env(:language_app, Speech)

    Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)
    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    on_exit(fn ->
      restore_env(DeepSeek, old_deepseek)
      restore_env(Speech, old_speech)
    end)

    ContentFixtures.insert_test_dictionary!()

    prefix = "test-custom-workers-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    user = user_fixture()
    {:ok, user} = Accounts.accept_terms(user)
    {:ok, user} = Accounts.update_credits(user, 100)
    %{prefix: prefix, user: user}
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)

  defp create_request!(user, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          "word_list" => "学校 老师",
          "hsk_level" => 1,
          "vocab_preference" => "level",
          "voice" => "zh-CN-YunxiNeural"
        },
        attrs
      )

    {:ok, request} = CustomStories.create_request(user.id, attrs)
    request
  end

  defp generate!(context, request) do
    DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

    assert {:ok, %{story_id: story_id, request_id: request_id}} =
             perform_job(GenerateStoryWorker, %{
               "request_id" => request.id,
               "key_prefix" => context.prefix
             })

    assert request_id == request.id
    story_id
  end

  defp enqueued_job!(worker, key, value) do
    [worker: worker]
    |> all_enqueued()
    |> Enum.find(&(&1.args[key] == value))
    |> then(fn
      nil -> flunk("expected an enqueued #{inspect(worker)} job with #{key}=#{inspect(value)}")
      job -> job
    end)
  end

  defp put_job_enqueuer(fun) do
    previous = Application.get_env(:language_app, :worker_job_enqueuer)
    Application.put_env(:language_app, :worker_job_enqueuer, fun)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:language_app, :worker_job_enqueuer)
      else
        Application.put_env(:language_app, :worker_job_enqueuer, previous)
      end
    end)
  end

  describe "GenerateStoryWorker custom requests" do
    test "generates a custom draft using target/preferred words and propagates voice",
         %{user: user} = context do
      {:ok, _} =
        Vocabulary.mark_word(
          user.id,
          Vocabulary.get_dictionary_entry_by_simplified("午饭").id,
          "known"
        )

      request = create_request!(user, %{"vocab_preference" => "my_words"})

      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

      assert {:ok,
              %{
                story_id: story_id,
                request_id: request_id,
                slug: slug,
                level: 1,
                regeneration_attempt: 0
              }} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert request_id == request.id
      assert slug == "custom-#{request.id}"

      story = Library.get_story_with_content(story_id)
      assert story.source == "custom"
      assert story.author_id == user.id
      assert story.status == "draft"
      assert story.verification_status == "pending"
      assert story.cover_image_url == "#{context.prefix}/covers/custom-#{request.id}.svg"

      request = CustomStories.get_request(request.id)
      assert request.status == "processing"
      assert request.story_id == story_id
      # The 90-credit reservation is settled to the story's actual token count.
      assert request.credits_charged == 52
      assert Accounts.get_user(user.id).credits == 48

      story_calls = DeepSeekFake.calls()
      assert length(story_calls) == 3
      assert Enum.all?(story_calls, &(&1.type == :story))
      story_call = hd(story_calls)
      assert story_call.type == :story
      assert story_call.opts[:target_words] == ["学校", "老师"]
      assert story_call.opts[:target_word_mode] == :primary
      assert "午饭" in story_call.opts[:preferred_words]
      assert story_call.opts[:story_format] == "story"
      assert story_call.opts[:min_tokens_total] == 30
      assert story_call.opts[:max_tokens_total] == 90

      assert story_call.opts[:max_tokens] ==
               LanguageApp.Content.StoryLength.max_output_tokens(90)

      assert story_call.opts[:min_sentences_per_chapter] == 2
      assert story_call.opts[:max_sentences_per_chapter] == 4

      audio_job = enqueued_job!(GenerateAudioWorker, "story_id", story_id)

      assert audio_job.queue == "audio"
      assert audio_job.args["voice"] == "zh-CN-YunxiNeural"
      assert audio_job.args["key_prefix"] == context.prefix
      assert audio_job.args["request_id"] == request.id

      verify_job = enqueued_job!(VerifyStoryWorker, "story_id", story_id)

      assert verify_job.queue == "verification"
      assert verify_job.args["request_id"] == request.id
      assert verify_job.args["voice"] == "zh-CN-YunxiNeural"
      assert verify_job.args["base_slug"] == "custom-#{request.id}"
      assert verify_job.args["key_prefix"] == context.prefix
      assert verify_job.args["regeneration_attempt"] == 0
    end

    test "links the custom request before enqueueing draft jobs",
         %{user: user} = context do
      request = create_request!(user)
      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)
      test_pid = self()

      put_job_enqueuer(fn
        GenerateAudioWorker, args ->
          linked = CustomStories.get_request(request.id)
          send(test_pid, {:linked_before_enqueue, linked.story_id, args["story_id"]})
          GenerateAudioWorker.new(args) |> Oban.insert()

        worker, args ->
          worker.new(args) |> Oban.insert()
      end)

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert_receive {:linked_before_enqueue, ^story_id, ^story_id}
      assert CustomStories.get_request(request.id).story_id == story_id
    end

    test "rolls back the custom draft when prerequisite enqueue fails",
         %{user: user} = context do
      request = create_request!(user)
      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

      put_job_enqueuer(fn
        GenerateAudioWorker, _args -> {:error, :audio_boom}
        worker, args -> worker.new(args) |> Oban.insert()
      end)

      assert {:error, {:prerequisite_enqueue_failed, :audio_boom}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert Repo.aggregate(Library.Story, :count, :id) == 0
      assert all_enqueued(worker: GenerateAudioWorker) == []
      assert all_enqueued(worker: VerifyStoryWorker) == []
      assert CustomStories.get_request(request.id).story_id == nil
    end

    test "audio worker uses the selected voice, verifies, publishes, and marks the request published",
         %{user: user} = context do
      request = create_request!(user)
      story_id = generate!(context, request)
      audio_job = enqueued_job!(GenerateAudioWorker, "story_id", story_id)

      assert {:ok, %{story_id: ^story_id, skipped: false, fallback_voice: false}} =
               perform_job(GenerateAudioWorker, audio_job.args)

      calls = SpeechFake.calls()

      {english_calls, chinese_calls} =
        Enum.split_with(calls, &(&1.opts[:voice] == Speech.english_voice()))

      sentence_texts = sentence_texts()
      sentence_calls = Enum.filter(chinese_calls, &(&1.text in sentence_texts))
      word_calls = Enum.filter(chinese_calls, &(&1.text not in sentence_texts))

      assert length(english_calls) == 12
      assert length(sentence_calls) > 0
      assert Enum.all?(sentence_calls, &(&1.opts[:voice] == "zh-CN-YunxiNeural"))
      assert word_calls != []
      assert Enum.all?(word_calls, &(&1.opts[:voice] == Speech.default_voice()))

      DeepSeekFake.set(verify: [@verification_pass])
      verify_job = enqueued_job!(VerifyStoryWorker, "story_id", story_id)

      assert {:ok, %{story_id: ^story_id, passed: true, status: "published"}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      story = Library.get_story_with_content(story_id)
      assert story.status == "published"
      assert story.source == "custom"
      assert story.author_id == user.id

      request = CustomStories.get_request(request.id)
      assert request.status == "published"
      assert request.error == nil

      # Community list includes it; curated library excludes custom stories.
      assert [%{story: %{id: ^story_id}, author_username: username, word_list: words}] =
               CustomStories.list_community_stories()

      assert username == user.username
      assert words == ["学校", "老师"]
      refute Enum.any?(Library.list_published_stories(), &(&1.id == story_id))
    end

    test "uses a learner story prompt for prompt-based requests", %{user: user} = context do
      request =
        create_request!(user, %{
          "kind" => "prompt",
          "format" => "dialogue",
          "prompt" => "A student gets lost in Beijing and makes a new friend.",
          "word_list" => ""
        })

      story_id = generate!(context, request)
      assert Library.get_story_with_content(story_id).source == "custom"

      assert [story_call] = DeepSeekFake.calls()

      assert story_call.opts[:story_prompt] ==
               "A student gets lost in Beijing and makes a new friend."

      assert story_call.opts[:story_format] == "dialogue"
      assert story_call.opts[:target_words] == []
    end

    test "uses any words from the user's word list for word-list-only requests",
         %{user: user} = context do
      {:ok, _} =
        Vocabulary.mark_word(
          user.id,
          Vocabulary.get_dictionary_entry_by_simplified("学校").id,
          "known"
        )

      {:ok, _} =
        Vocabulary.mark_word(
          user.id,
          Vocabulary.get_dictionary_entry_by_simplified("老师").id,
          "learning"
        )

      request =
        create_request!(user, %{
          "kind" => "known_words",
          "word_list" => "",
          "hsk_level" => 1
        })

      story_id = generate!(context, request)
      assert Library.get_story_with_content(story_id).source == "custom"

      story_calls = DeepSeekFake.calls()
      assert length(story_calls) == 3
      assert Enum.all?(story_calls, &(&1.type == :story))
      story_call = hd(story_calls)
      assert Enum.sort(story_call.opts[:target_words]) == ["学校", "老师"]
      assert story_call.opts[:preferred_words] == []
    end

    test "uses the learner-provided story name and passes it to generation",
         %{user: user} = context do
      request = create_request!(user, %{"title" => "My Trip to Beijing"})
      story_id = generate!(context, request)

      story = Library.get_story_with_content(story_id)
      assert story.title_en == "My Trip to Beijing"
      assert story.title_zh == "在学校的一天"

      story_calls = DeepSeekFake.calls()
      assert length(story_calls) == 3
      assert Enum.all?(story_calls, &(&1.type == :story))
      story_call = hd(story_calls)
      assert story_call.opts[:custom_title] == "My Trip to Beijing"
    end

    test "custom multi-voice stories use main voice for narrator and gender-aware character voices",
         %{user: user} = context do
      request = create_request!(user, %{"voice" => "zh-CN-XiaoxiaoNeural"})
      DeepSeekFake.set(story: [ContentFixtures.dialogue_story()])

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      audio_job = enqueued_job!(GenerateAudioWorker, "story_id", story_id)

      assert {:ok, %{story_id: ^story_id, skipped: false, fallback_voice: false}} =
               perform_job(GenerateAudioWorker, audio_job.args)

      story = Library.get_story_with_content(story_id)
      voices = story.cast["voices"]

      assert voices["narrator"] == "zh-CN-XiaoxiaoNeural"
      assert voices["妈妈"] != voices["narrator"]
      assert Speech.voice_gender(voices["妈妈"]) == :female
      assert voices["老师"] in Speech.voices()
      assert voices["老师"] not in [voices["narrator"], voices["妈妈"]]

      speaker_by_text =
        for chapter <- ContentFixtures.dialogue_story()["chapters"],
            sentence <- chapter["sentences"],
            into: %{} do
          {sentence["zh_text"], sentence["speaker"]}
        end

      calls = SpeechFake.calls()
      sentence_calls = Enum.filter(calls, &Map.has_key?(speaker_by_text, &1.text))
      english_calls = Enum.filter(calls, &(&1.opts[:voice] == Speech.english_voice()))

      assert length(sentence_calls) == 12
      assert length(english_calls) == 12
      assert length(calls) > 24

      for call <- sentence_calls do
        speaker = Map.fetch!(speaker_by_text, call.text)
        assert call.opts[:voice] == voices[speaker]
      end
    end

    test "falls back to the default voice when the requested voice fails",
         %{user: user} = context do
      chosen = "zh-CN-YunxiNeural"
      request = create_request!(user, %{"voice" => chosen})
      story_id = generate!(context, request)
      audio_job = enqueued_job!(GenerateAudioWorker, "story_id", story_id)

      SpeechFake.set(
        speech: fn text, opts ->
          if opts[:voice] == chosen do
            {:error, :voice_unavailable}
          else
            SpeechFake.default_result(text)
          end
        end
      )

      log =
        capture_log(fn ->
          assert {:ok, %{story_id: ^story_id, skipped: false, fallback_voice: true}} =
                   perform_job(GenerateAudioWorker, audio_job.args)
        end)

      assert log =~ "falling back"

      calls = SpeechFake.calls()
      assert Enum.any?(calls, &(&1.opts[:voice] == chosen))

      first_fallback_index = Enum.find_index(calls, &(&1.opts[:voice] != chosen))
      successful_tail = Enum.drop(calls, first_fallback_index)
      assert length(successful_tail) > 24

      {english_tail, chinese_tail} =
        Enum.split_with(successful_tail, &(&1.opts[:voice] == Speech.english_voice()))

      assert length(chinese_tail) >= 12

      assert Enum.filter(chinese_tail, &(&1.opts[:voice] == Speech.voice([])))
             |> length() >= 12

      assert Enum.filter(chinese_tail, &(&1.opts[:voice] == Speech.default_voice()))
             |> length() > 0

      assert length(english_tail) == 12

      story = Library.get_story_with_content(story_id)
      assert Enum.all?(Map.values(story.cast["voices"]), &(&1 == Speech.voice([])))
      assert Enum.all?(story.chapters, &is_binary(&1.audio_url))
    end

    test "generates a custom dialogue whose character is the compound role noun 服务员",
         %{user: user} = context do
      for {simplified, pinyin, level} <- [{"服务", "fúwù", 2}, {"员", "yuán", 3}] do
        {:ok, _} =
          Vocabulary.create_dictionary_entry(%{
            simplified: simplified,
            traditional: simplified,
            pinyin: pinyin,
            definitions: ["test gloss"],
            hsk_level: level,
            frequency_rank: 6000
          })
      end

      story =
        ContentFixtures.dialogue_story()
        |> Map.put("characters", [
          %{"name" => "服务员", "gender" => "female"},
          %{"name" => "老师", "gender" => "male"}
        ])
        |> update_in(
          ["chapters", Access.at(0), "sentences", Access.at(1)],
          fn sentence -> %{sentence | "speaker" => "服务员"} end
        )

      request =
        create_request!(user, %{
          "hsk_level" => 3,
          "format" => "dialogue",
          "word_list" => "学校 老师"
        })

      DeepSeekFake.set(story: [story])

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert Library.get_story_with_content(story_id).cast["characters"] == ["服务员", "老师"]
      assert CustomStories.get_request(request.id).status == "processing"
    end

    test "marks the request failed and records a failed custom draft when generation fails",
         %{user: user} = context do
      request =
        create_request!(user, %{"hsk_level" => 3, "word_list" => "咖啡"})

      DeepSeekFake.set(story: fn _level, _opts -> %{"title_zh" => "", "chapters" => []} end)

      job = %Oban.Job{args: %{"request_id" => request.id, "key_prefix" => context.prefix}}
      assert {:cancel, notes} = GenerateStoryWorker.perform(job)
      assert notes =~ "HSK 3 generation failed"

      request = CustomStories.get_request(request.id)
      assert request.status == "failed"
      assert request.error =~ "HSK 3 generation failed"

      failed_story =
        Repo.get_by(Library.Story,
          author_id: user.id,
          source: "custom",
          verification_status: "failed"
        )

      assert failed_story != nil
      assert failed_story.status == "draft"
      assert failed_story.verification_notes =~ "HSK 3 generation failed"

      calls = DeepSeekFake.calls()
      assert length(calls) == 4
      assert Enum.all?(calls, &(&1.type == :story))
      assert List.last(calls).feedback =~ "Deterministic validation failed"
    end

    test "fails and refunds instead of overdrawing when a longer regeneration is unfunded",
         %{user: user} = context do
      request = create_request!(user)
      {:ok, _} = CustomStories.settle_credit_charge(request, 30)
      {:ok, _} = Accounts.update_credits(user, 0)

      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

      assert {:cancel, notes} =
               GenerateStoryWorker.perform(%Oban.Job{
                 args: %{"request_id" => request.id, "key_prefix" => context.prefix}
               })

      assert notes =~ "Not enough credits"
      assert Accounts.get_user(user.id).credits == 30

      failed_request = CustomStories.get_request(request.id)
      assert failed_request.status == "failed"
      assert failed_request.credits_charged == 0
    end

    test "skips a request that is already published", %{user: user} = context do
      request = create_request!(user)

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: user.id
        })

      {:ok, _} = CustomStories.attach_story(request, story.id)
      CustomStories.mark_published_for_story(story)

      assert {:ok, %{request_id: request_id, story_id: story_id, skipped: true}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert request_id == request.id
      assert story_id == story.id
      assert DeepSeekFake.calls() == []
    end
  end

  describe "VerifyStoryWorker custom regeneration" do
    test "re-runs deterministic validation with the request's max token bounds",
         %{user: user} = context do
      request = create_request!(user)
      story_id = generate!(context, request)
      verify_job = enqueued_job!(VerifyStoryWorker, "story_id", story_id)

      request = CustomStories.get_request(request.id)
      {:ok, _} = request |> Ecto.Changeset.change(max_story_tokens: 30) |> Repo.update()

      assert {:ok, %{passed: false, regenerated: true}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      story = Library.get_story(story_id)
      assert story.verification_status == "failed"
      assert story.verification_notes =~ "maximum is 30"
      assert DeepSeekFake.calls() |> Enum.filter(&(&1.type == :verify)) == []
    end

    test "returns retryable error and keeps the request processing when regeneration enqueue fails",
         %{user: user} = context do
      request = create_request!(user)
      story_id = generate!(context, request)
      verify_job = enqueued_job!(VerifyStoryWorker, "story_id", story_id)
      DeepSeekFake.set(verify: [@verification_fail])

      put_job_enqueuer(fn
        GenerateStoryWorker, _args -> {:error, :regen_boom}
        worker, args -> worker.new(args) |> Oban.insert()
      end)

      assert {:error, {:regeneration_enqueue_failed, :regen_boom}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      request = CustomStories.get_request(request.id)
      assert request.status == "processing"
      assert request.error == nil

      refute Enum.any?(
               all_enqueued(worker: GenerateStoryWorker),
               &(&1.args["regeneration_attempt"] == 1)
             )
    end

    test "propagates request id/voice on regeneration and marks the request failed at the limit",
         %{user: user} = context do
      request = create_request!(user)

      DeepSeekFake.set(
        story: fn _level, _opts -> ContentFixtures.valid_story() end,
        verify: fn _story, _level, _opts -> @verification_fail end
      )

      assert {:ok, %{request_id: request_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      assert request_id == request.id
      story1 = CustomStories.get_request(request.id).story_id

      verify_job_1 = enqueued_job!(VerifyStoryWorker, "story_id", story1)

      assert {:ok, %{passed: false, regenerated: true, regeneration_attempt: 1}} =
               perform_job(VerifyStoryWorker, verify_job_1.args)

      regen_job_1 = enqueued_job!(GenerateStoryWorker, "regeneration_attempt", 1)

      assert regen_job_1.args["request_id"] == request.id
      assert regen_job_1.args["voice"] == "zh-CN-YunxiNeural"
      assert regen_job_1.args["key_prefix"] == context.prefix
      assert regen_job_1.args["slug"] == "custom-#{request.id}-r1"
      assert regen_job_1.args["base_slug"] == "custom-#{request.id}"
      assert regen_job_1.args["feedback"] =~ "AI verifier failed"

      assert {:ok, %{story_id: story2, regeneration_attempt: 1}} =
               perform_job(GenerateStoryWorker, regen_job_1.args)

      assert CustomStories.get_request(request.id).story_id == story2
      verify_job_2 = enqueued_job!(VerifyStoryWorker, "story_id", story2)
      assert verify_job_2.args["request_id"] == request.id
      assert verify_job_2.args["voice"] == "zh-CN-YunxiNeural"
      assert verify_job_2.args["regeneration_attempt"] == 1

      assert {:ok, %{passed: false, regenerated: true, regeneration_attempt: 2}} =
               perform_job(VerifyStoryWorker, verify_job_2.args)

      regen_job_2 = enqueued_job!(GenerateStoryWorker, "regeneration_attempt", 2)

      assert {:ok, %{story_id: story3, regeneration_attempt: 2}} =
               perform_job(GenerateStoryWorker, regen_job_2.args)

      assert CustomStories.get_request(request.id).story_id == story3
      verify_job_3 = enqueued_job!(VerifyStoryWorker, "story_id", story3)

      assert {:ok, %{passed: false, regenerated: false, regeneration_attempt: 2}} =
               perform_job(VerifyStoryWorker, verify_job_3.args)

      failed_request = CustomStories.get_request(request.id)
      assert failed_request.status == "failed"
      assert failed_request.error =~ "AI verifier failed"
      assert failed_request.error =~ "Regeneration limit reached"

      verify_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :verify))
      assert length(verify_calls) == 3
    end
  end

  describe "target-word coverage and resilience" do
    test "generates three candidates and picks the one using the most selected words",
         %{user: user} = context do
      request =
        create_request!(user, %{
          "hsk_level" => 3,
          "word_list" => "咖啡 邻居",
          "vocab_preference" => "level"
        })

      story_with_coffee =
        ContentFixtures.valid_story()
        |> update_in(["chapters", Access.at(1), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence(
            "中午，我们去喝咖啡。",
            "Zhōngwǔ, wǒmen qù hē kāfēi.",
            "At noon, we go drink coffee."
          )
        end)

      story_with_both =
        story_with_coffee
        |> update_in(["chapters", Access.at(2), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence(
            "晚上，我去邻居家。",
            "Wǎnshang, wǒ qù línjū jiā.",
            "In the evening, I go to my neighbour's home."
          )
        end)

      DeepSeekFake.set(
        story: [
          ContentFixtures.valid_story(),
          story_with_coffee,
          story_with_both
        ]
      )

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story = Library.get_story_with_content(story_id)

      texts =
        Enum.flat_map(story.chapters, fn chapter -> Enum.map(chapter.sentences, & &1.zh_text) end)

      assert Enum.any?(texts, &(&1 =~ "咖啡"))
      assert Enum.any?(texts, &(&1 =~ "邻居"))

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 3
      assert Enum.all?(story_calls, &(&1.opts[:target_word_mode] == :primary))
      assert Enum.all?(story_calls, &(Enum.sort(&1.opts[:target_words]) == ["咖啡", "邻居"]))
    end

    test "runs a rescue candidate when all candidates use zero selected words",
         %{user: user} = context do
      request = create_request!(user, %{"hsk_level" => 3, "word_list" => "咖啡"})

      story_with_coffee =
        ContentFixtures.valid_story()
        |> update_in(["chapters", Access.at(1), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence(
            "中午，我们去喝咖啡。",
            "Zhōngwǔ, wǒmen qù hē kāfēi.",
            "At noon, we go drink coffee."
          )
        end)

      DeepSeekFake.set(
        story: [
          ContentFixtures.valid_story(),
          ContentFixtures.valid_story(),
          ContentFixtures.valid_story(),
          story_with_coffee
        ]
      )

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story = Library.get_story_with_content(story_id)

      texts =
        Enum.flat_map(story.chapters, fn chapter -> Enum.map(chapter.sentences, & &1.zh_text) end)

      assert Enum.any?(texts, &(&1 =~ "咖啡"))

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 4
      assert List.last(story_calls).feedback =~ "did not use ANY"
    end

    test "uses only words from selected categories as target words",
         %{user: user} = context do
      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      teacher = Vocabulary.get_dictionary_entry_by_simplified("老师")
      today = Vocabulary.get_dictionary_entry_by_simplified("今天")

      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, teacher.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, today.id, "known")

      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, clothes} = Vocabulary.create_tag(user.id, "clothes")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, teacher.id, [clothes.id])

      request =
        create_request!(user, %{
          "kind" => "known_words",
          "word_list" => "",
          "hsk_level" => 1,
          "tag_ids" => [animals.id, clothes.id]
        })

      DeepSeekFake.set(
        story: [
          ContentFixtures.valid_story(),
          ContentFixtures.valid_story(),
          ContentFixtures.valid_story()
        ]
      )

      assert {:ok, %{story_id: _story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 3

      assert Enum.all?(story_calls, fn call ->
               Enum.sort(call.opts[:target_words]) == ["学校", "老师"] and
                 call.opts[:target_word_mode] == :primary and call.opts[:preferred_words] == []
             end)
    end

    test "merges selected category words with an explicit word list for word_list requests",
         %{user: user} = context do
      coffee = Vocabulary.get_dictionary_entry_by_simplified("咖啡")
      {:ok, _} = Vocabulary.mark_word(user.id, coffee.id, "learning")
      {:ok, drinks} = Vocabulary.create_tag(user.id, "drinks")
      {:ok, _} = Vocabulary.set_word_tags(user.id, coffee.id, [drinks.id])

      request =
        create_request!(user, %{
          "kind" => "word_list",
          "word_list" => "学校",
          "hsk_level" => 3,
          "tag_ids" => [drinks.id]
        })

      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

      assert {:ok, %{story_id: _story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 3

      assert Enum.all?(story_calls, fn call ->
               Enum.sort(call.opts[:target_words]) == ["咖啡", "学校"] and
                 call.opts[:target_word_mode] == :primary
             end)
    end

    test "relaxes HSK level checks for custom stories with hard/above-level selected words",
         %{user: user} = context do
      request =
        create_request!(user, %{
          "hsk_level" => 1,
          "word_list" => "邻居",
          "vocab_preference" => "level"
        })

      story_with_neighbour =
        ContentFixtures.valid_story()
        |> update_in(["chapters", Access.at(1), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence(
            "中午，我们去邻居家。",
            "Zhōngwǔ, wǒmen qù línjū jiā.",
            "At noon, we go to our neighbour's home."
          )
        end)

      # Under default tolerance (delta 2) this HSK-5 word at HSK 1 fails.
      index = LanguageApp.Content.Tokenizer.load_index()

      refute LanguageApp.Content.Validator.validate(story_with_neighbour, 1, index, []).valid?

      DeepSeekFake.set(
        story: [
          story_with_neighbour,
          story_with_neighbour,
          story_with_neighbour
        ]
      )

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story = Library.get_story_with_content(story_id)

      texts =
        Enum.flat_map(story.chapters, fn chapter -> Enum.map(chapter.sentences, & &1.zh_text) end)

      assert Enum.any?(texts, &(&1 =~ "邻居"))
    end

    test "accepts unknown/non-dictionary words in a custom story instead of failing",
         %{user: user} = context do
      request =
        create_request!(user, %{
          "hsk_level" => 1,
          "word_list" => "学校 老师",
          "vocab_preference" => "level"
        })

      story_with_unknown =
        ContentFixtures.valid_story()
        |> update_in(["chapters", Access.at(1), "sentences", Access.at(0)], fn _sentence ->
          ContentFixtures.sentence(
            "中午，我们去火星。",
            "Zhōngwǔ, wǒmen qù Huǒxīng.",
            "At noon, we go to Mars."
          )
        end)

      DeepSeekFake.set(
        story: [
          story_with_unknown,
          story_with_unknown,
          story_with_unknown
        ]
      )

      assert {:ok, %{story_id: story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story = Library.get_story_with_content(story_id)

      assert Enum.any?(
               story.chapters,
               fn chapter -> Enum.any?(chapter.sentences, &(&1.zh_text =~ "火星")) end
             )

      # The verifier re-validates custom stories with the same relaxed policy so
      # unknown words cannot fail publication either.
      DeepSeekFake.set(verify: [@verification_pass])
      verify_job = enqueued_job!(VerifyStoryWorker, "story_id", story_id)

      assert {:ok, %{story_id: ^story_id, passed: true}} =
               perform_job(VerifyStoryWorker, verify_job.args)
    end

    test "falls back to the saved word list when selected categories are deleted before generation",
         %{user: user} = context do
      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      request =
        create_request!(user, %{
          "kind" => "known_words",
          "word_list" => "",
          "hsk_level" => 1,
          "tag_ids" => [animals.id]
        })

      {:ok, _} = Vocabulary.delete_tag(user.id, animals.id)

      DeepSeekFake.set(story: fn _level, _opts -> ContentFixtures.valid_story() end)

      assert {:ok, %{story_id: _story_id}} =
               perform_job(GenerateStoryWorker, %{
                 "request_id" => request.id,
                 "key_prefix" => context.prefix
               })

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 3
      assert Enum.all?(story_calls, &(&1.opts[:target_words] == ["学校"]))
    end

    test "prefers a transient generation failure over deterministic failures for retries",
         %{user: user} = context do
      request = create_request!(user, %{"hsk_level" => 1, "word_list" => "学校"})
      invalid = %{"title_zh" => "", "chapters" => []}

      DeepSeekFake.set(
        story: [
          {:error, :timeout},
          invalid,
          invalid,
          invalid
        ]
      )

      job = %Oban.Job{
        args: %{"request_id" => request.id, "key_prefix" => context.prefix},
        attempt: 1,
        max_attempts: 3
      }

      assert {:error, {:generation_failed, :timeout}} = GenerateStoryWorker.perform(job)
      assert CustomStories.get_request(request.id).status == "processing"
    end

    test "fails and refunds a category-only word-list request when its category disappears",
         %{user: user} = context do
      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      request =
        create_request!(user, %{
          "kind" => "word_list",
          "word_list" => "",
          "hsk_level" => 1,
          "tag_ids" => [animals.id]
        })

      {:ok, _} = Vocabulary.delete_tag(user.id, animals.id)

      assert {:cancel, notes} =
               GenerateStoryWorker.perform(%Oban.Job{
                 args: %{"request_id" => request.id, "key_prefix" => context.prefix}
               })

      assert notes =~ "No recognized words remain"
      assert DeepSeekFake.calls() == []

      failed = CustomStories.get_request(request.id)
      assert failed.status == "failed"
      assert failed.credits_charged == 0
    end

    test "retries transient generation failures instead of failing the request permanently",
         %{user: user} = context do
      request = create_request!(user, %{"hsk_level" => 1, "word_list" => "学校"})

      DeepSeekFake.set(story: fn _level, _opts -> {:error, :timeout} end)

      job = %Oban.Job{
        args: %{"request_id" => request.id, "key_prefix" => context.prefix},
        attempt: 1,
        max_attempts: 3
      }

      assert {:error, {:generation_failed, :timeout}} = GenerateStoryWorker.perform(job)
      assert CustomStories.get_request(request.id).status == "processing"
      assert CustomStories.get_request(request.id).credits_charged == 90

      assert Repo.get_by(Library.Story,
               author_id: user.id,
               source: "custom",
               verification_status: "failed"
             ) == nil

      second_job = %{job | attempt: 2, max_attempts: 3}
      assert {:error, {:generation_failed, :timeout}} = GenerateStoryWorker.perform(second_job)
      assert CustomStories.get_request(request.id).status == "processing"

      # On the final attempt it records the failure and releases credits.
      final_job = %{job | attempt: 3, max_attempts: 3}
      assert {:cancel, notes} = GenerateStoryWorker.perform(final_job)
      assert notes =~ "HSK 1 generation failed"

      failed = CustomStories.get_request(request.id)
      assert failed.status == "failed"
      assert failed.credits_charged == 0
      assert Accounts.get_user(user.id).credits == 100
    end
  end

  test "apply_custom_title/2 overrides matching title fields" do
    story = %{"title_zh" => "模型标题", "title_en" => "Model Title"}

    assert Pipeline.apply_custom_title(story, "My Story") ==
             Map.put(story, "title_en", "My Story")

    assert Pipeline.apply_custom_title(story, "我的故事") ==
             Map.put(story, "title_zh", "我的故事")

    assert Pipeline.apply_custom_title(story, "My 故事") ==
             story
             |> Map.put("title_zh", "My 故事")
             |> Map.put("title_en", "My 故事")

    assert Pipeline.apply_custom_title(story, nil) == story
    assert Pipeline.apply_custom_title(story, "   ") == story
  end

  defp sentence_texts do
    ContentFixtures.valid_story()["chapters"]
    |> Enum.flat_map(& &1["sentences"])
    |> Enum.map(& &1["zh_text"])
  end

  test "worker configuration keeps Oban retries/default backoff and unique keys including request_id" do
    opts = GenerateStoryWorker.__opts__()

    assert opts[:queue] == :content
    assert opts[:max_attempts] == 3
    assert :request_id in opts[:unique][:keys]

    # Custom request jobs are enqueued on Oban's content queue with default retries.
    job_changeset = GenerateStoryWorker.new(%{"request_id" => 123})
    assert job_changeset.changes.queue == "content"
    assert job_changeset.changes.max_attempts == 3
  end
end
