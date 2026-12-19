defmodule LanguageApp.Content.WorkersTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureLog

  alias LanguageApp.Content.{DeepSeek, Pipeline, Speech}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake

  alias LanguageApp.Content.Workers.{
    GenerateAudioWorker,
    GenerateStoryWorker,
    VerifyStoryWorker
  }

  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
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

    prefix = "test-workers-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    %{prefix: prefix, slug: "worker-story-#{System.unique_integer([:positive])}"}
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)

  defp with_speech_env(key, value, fun) do
    previous = System.get_env(key)

    try do
      System.put_env(key, value)
      fun.()
    after
      if previous, do: System.put_env(key, previous), else: System.delete_env(key)
    end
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

  defp create_story_via_worker(context) do
    DeepSeekFake.set(story: [ContentFixtures.valid_story()])

    args = %{
      "hsk_level" => 1,
      "slug" => context.slug,
      "key_prefix" => context.prefix
    }

    assert {:ok, %{story_id: story_id}} = perform_job(GenerateStoryWorker, args)
    story_id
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

  describe "GenerateStoryWorker" do
    test "generates a draft, persists tokens, stores a cover, and enqueues audio + verification",
         context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()])

      args = %{
        "hsk_level" => 1,
        "slug" => context.slug,
        "key_prefix" => context.prefix
      }

      assert {:ok, %{story_id: story_id, slug: slug, level: 1}} =
               perform_job(GenerateStoryWorker, args)

      assert slug == context.slug

      story = Library.get_story_with_content(story_id)

      assert story.status == "draft"
      assert story.source == "generated"
      assert story.verification_status == "pending"
      assert story.hsk_level == 1
      assert story.title_zh == "在学校的一天"
      assert story.cover_image_url == "#{context.prefix}/covers/#{context.slug}.svg"
      assert File.exists?(Path.join(Local.root(), story.cover_image_url))

      assert length(story.chapters) == 3

      for chapter <- story.chapters do
        assert length(chapter.sentences) == 4

        for sentence <- chapter.sentences do
          assert sentence.zh_text != ""
          assert sentence.pinyin != ""
          assert sentence.en_text != ""
          assert sentence.tokens != []

          for token <- sentence.tokens do
            assert is_integer(token.char_start) and is_integer(token.char_end)
            assert token.char_end > token.char_start
            assert token.dictionary_entry_id != nil
            assert token.hsk_level == 1
            assert token.start_ms == nil
            assert token.end_ms == nil
          end
        end
      end

      # Audio and verification jobs were enqueued.
      audio_jobs = all_enqueued(worker: GenerateAudioWorker)
      verify_jobs = all_enqueued(worker: VerifyStoryWorker)

      assert [audio_job] = audio_jobs
      assert audio_job.queue == "audio"
      assert audio_job.args["story_id"] == story_id
      assert audio_job.args["key_prefix"] == context.prefix

      assert [verify_job] = verify_jobs
      assert verify_job.queue == "verification"
      assert verify_job.args["story_id"] == story_id

      # No verifier call happens in this worker (separate queue).
      assert DeepSeekFake.calls() |> Enum.filter(&(&1.type == :verify)) == []
    end

    test "rolls back the draft and returns retryable error when audio enqueue fails", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()])

      put_job_enqueuer(fn
        GenerateAudioWorker, _args -> {:error, :audio_boom}
        worker, args -> worker.new(args) |> Oban.insert()
      end)

      args = %{
        "hsk_level" => 1,
        "slug" => context.slug,
        "key_prefix" => context.prefix
      }

      assert {:error, {:prerequisite_enqueue_failed, :audio_boom}} =
               perform_job(GenerateStoryWorker, args)

      assert Repo.aggregate(Library.Story, :count, :id) == 0
      assert all_enqueued(worker: GenerateAudioWorker) == []
      assert all_enqueued(worker: VerifyStoryWorker) == []
    end

    test "rolls back the draft and audio job when verification enqueue fails", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()])

      put_job_enqueuer(fn
        VerifyStoryWorker, _args -> {:error, :verify_boom}
        worker, args -> worker.new(args) |> Oban.insert()
      end)

      args = %{
        "hsk_level" => 1,
        "slug" => context.slug,
        "key_prefix" => context.prefix
      }

      assert {:error, {:prerequisite_enqueue_failed, :verify_boom}} =
               perform_job(GenerateStoryWorker, args)

      assert Repo.aggregate(Library.Story, :count, :id) == 0
      assert all_enqueued(worker: GenerateAudioWorker) == []
      assert all_enqueued(worker: VerifyStoryWorker) == []
    end

    test "keeps a failed draft with notes and cancels when generation keeps failing", context do
      DeepSeekFake.set(story: fn _level, _opts -> out_of_level_story() end)

      job = %Oban.Job{
        args: %{"hsk_level" => 1, "slug" => context.slug, "key_prefix" => context.prefix}
      }

      result = GenerateStoryWorker.perform(job)

      assert {:cancel, notes} = result
      assert notes =~ "deterministic_validation"
      assert notes =~ "邻居"

      failed_story = Repo.get_by(Library.Story, verification_status: "failed")
      assert failed_story != nil
      assert failed_story.status == "draft"
      assert failed_story.source == "generated"
      assert failed_story.hsk_level == 1
      assert failed_story.verification_notes =~ "HSK 1 generation failed"
      assert failed_story.verification_notes =~ "邻居"

      assert is_binary(failed_story.verification_notes)

      # Only generation calls were made (max_attempts default 3), no verifier/audio.
      calls = DeepSeekFake.calls()
      assert length(calls) == 3
      assert Enum.all?(calls, &(&1.type == :story))
      assert SpeechFake.calls() == []
    end

    test "cancels with invalid hsk_level" do
      assert {:cancel, message} =
               GenerateStoryWorker.perform(%Oban.Job{args: %{"hsk_level" => 99}})

      assert message =~ "invalid hsk_level"
    end
  end

  describe "GenerateAudioWorker" do
    test "generates sentence clips, taps timings, concatenates chapter audio, and is idempotent",
         context do
      story_id = create_story_via_worker(context)

      assert {:ok, %{story_id: ^story_id, skipped: false}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => story_id,
                 "key_prefix" => context.prefix
               })

      story = Library.get_story_with_content(story_id)
      assert length(story.chapters) == 3

      unique_entries =
        story.chapters
        |> Enum.flat_map(& &1.sentences)
        |> Enum.flat_map(& &1.tokens)
        |> Enum.map(& &1.dictionary_entry_id)
        |> Enum.uniq()

      expected_calls = 24 + length(unique_entries)
      assert length(SpeechFake.calls()) == expected_calls

      assert Enum.all?(unique_entries, fn entry_id ->
               entry = LanguageApp.Vocabulary.get_dictionary_entry(entry_id)

               is_binary(entry.audio_url) and
                 File.exists?(Path.join(Local.root(), entry.audio_url))
             end)

      for chapter <- story.chapters do
        assert chapter.audio_url =~ "#{context.prefix}/audio/"
        assert chapter.audio_url =~ ".mp3"
        assert File.exists?(Path.join(Local.root(), chapter.audio_url))
        assert chapter.audio_duration_ms > 0

        offsets =
          Enum.map(chapter.sentences, fn sentence ->
            assert sentence.audio_url =~ "/chapter-"
            assert File.exists?(Path.join(Local.root(), sentence.audio_url))
            assert sentence.english_audio_url =~ "-en.mp3"
            assert File.exists?(Path.join(Local.root(), sentence.english_audio_url))
            assert is_integer(sentence.audio_start_ms)
            assert is_integer(sentence.audio_end_ms)
            assert sentence.audio_end_ms > sentence.audio_start_ms

            for token <- sentence.tokens do
              assert is_integer(token.start_ms)
              assert is_integer(token.end_ms)
              assert token.start_ms >= 0
              assert token.end_ms >= token.start_ms
              assert token.end_ms <= sentence.audio_end_ms - sentence.audio_start_ms
            end

            sentence.audio_end_ms
          end)

        assert List.last(offsets) == chapter.audio_duration_ms
      end

      # Running again is a no-op (no new speech calls, same keys).
      assert {:ok, %{story_id: ^story_id, skipped: true}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => story_id,
                 "key_prefix" => context.prefix
               })

      assert length(SpeechFake.calls()) == expected_calls
    end

    test "returns an error for a missing story" do
      assert {:cancel, message} =
               GenerateAudioWorker.perform(%Oban.Job{args: %{"story_id" => 999_999}})

      assert message =~ "story not found"
    end

    test "returns a retryable error when speech fails", context do
      story_id = create_story_via_worker(context)
      SpeechFake.set(speech: fn _text, _opts -> {:error, :rate_limited} end)

      job = %Oban.Job{args: %{"story_id" => story_id, "key_prefix" => context.prefix}}
      assert {:error, %{stage: :audio, reason: reason}} = GenerateAudioWorker.perform(job)
      assert inspect(reason) =~ "rate_limited"
    end

    test "retries English synthesis with the default voice when the configured voice fails",
         context do
      story_id = create_story_via_worker(context)
      configured_voice = "en-US-GuyNeural"

      with_speech_env("AZURE_SPEECH_ENGLISH_VOICE", configured_voice, fn ->
        SpeechFake.set(
          speech: fn text, opts ->
            if opts[:voice] == configured_voice do
              {:error, :english_voice_unavailable}
            else
              SpeechFake.default_result(text)
            end
          end
        )

        log =
          capture_log(fn ->
            assert {:ok, %{story_id: ^story_id, skipped: false, fallback_voice: true}} =
                     perform_job(GenerateAudioWorker, %{
                       "story_id" => story_id,
                       "key_prefix" => context.prefix
                     })
          end)

        assert log =~ "falling back"
        assert log =~ configured_voice
        assert log =~ Speech.default_english_voice()

        calls = SpeechFake.calls()
        assert Enum.any?(calls, &(&1.opts[:voice] == configured_voice))

        default_english_calls =
          Enum.filter(calls, &(&1.opts[:voice] == Speech.default_english_voice()))

        assert length(default_english_calls) >= 12

        story = Library.get_story_with_content(story_id)
        sentences = Enum.flat_map(story.chapters, & &1.sentences)
        assert sentences != []
        assert Enum.all?(sentences, &is_binary(&1.english_audio_url))
      end)
    end

    test "returns a retryable error when the default English voice also fails", context do
      story_id = create_story_via_worker(context)
      configured_voice = "en-US-GuyNeural"
      default_voice = Speech.default_english_voice()

      with_speech_env("AZURE_SPEECH_ENGLISH_VOICE", configured_voice, fn ->
        SpeechFake.set(
          speech: fn text, opts ->
            if opts[:voice] in [configured_voice, default_voice] do
              {:error, :english_down}
            else
              SpeechFake.default_result(text)
            end
          end
        )

        job = %Oban.Job{args: %{"story_id" => story_id, "key_prefix" => context.prefix}}

        assert {:error, %{stage: :audio, reason: reason}} = GenerateAudioWorker.perform(job)
        assert inspect(reason) =~ "english_down"

        calls = SpeechFake.calls()
        assert Enum.any?(calls, &(&1.opts[:voice] == configured_voice))
        assert Enum.any?(calls, &(&1.opts[:voice] == default_voice))
      end)
    end
  end

  test "persists and reuses per-speaker voices for dialogue stories", context do
    DeepSeekFake.set(story: [ContentFixtures.dialogue_story()])

    args = %{
      "hsk_level" => 1,
      "slug" => context.slug,
      "key_prefix" => context.prefix
    }

    assert {:ok, %{story_id: story_id}} = perform_job(GenerateStoryWorker, args)

    story = Library.get_story_with_content(story_id)
    assert story.cast["characters"] == ["妈妈", "老师"]

    assert story.cast["genders"] == %{
             "narrator" => "female",
             "妈妈" => "female",
             "老师" => "male"
           }

    assert story.cast["voices"] == %{}

    assert Enum.any?(
             story.chapters |> Enum.flat_map(& &1.sentences),
             &(&1.speaker == "妈妈")
           )

    assert {:ok, %{story_id: ^story_id, skipped: false}} =
             perform_job(GenerateAudioWorker, %{
               "story_id" => story_id,
               "key_prefix" => context.prefix
             })

    story = Library.get_story_with_content(story_id)
    voices = story.cast["voices"]

    assert Map.keys(voices) |> Enum.sort() == ["narrator", "妈妈", "老师"]
    assert length(Enum.uniq(Map.values(voices))) == 3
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

    assert length(sentence_calls) == 12
    assert length(english_calls) == 12
    assert length(calls) == 24 + length(story_word_audio(story))

    for call <- sentence_calls do
      speaker = Map.fetch!(speaker_by_text, call.text)
      assert call.opts[:voice] == voices[speaker]
    end

    # Re-generating audio later keeps each character's assigned voice and
    # reuses already-stored standalone word clips (no new word TTS calls).
    record = Pipeline.story_to_record(story)
    calls_before = length(calls)

    assert record["chapters"]
           |> hd()
           |> get_in(["sentences"])
           |> hd()
           |> Map.has_key?("english_audio_url")

    assert {:ok, updated} =
             Pipeline.attach_audio(record,
               key_prefix: context.prefix,
               speech: SpeechFake
             )

    assert updated["cast"]["voices"] == voices

    new_calls = SpeechFake.calls() |> Enum.drop(calls_before)
    assert length(new_calls) == 24

    {new_english_calls, new_chinese_calls} =
      Enum.split_with(new_calls, &(&1.opts[:voice] == Speech.english_voice()))

    assert length(new_chinese_calls) == 12
    assert length(new_english_calls) == 12

    for call <- new_chinese_calls do
      speaker = Map.fetch!(speaker_by_text, call.text)
      assert call.opts[:voice] == voices[speaker]
    end
  end

  defp story_word_audio(story) do
    story.chapters
    |> Enum.flat_map(& &1.sentences)
    |> Enum.flat_map(& &1.tokens)
    |> Enum.map(& &1.dictionary_entry)
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(&(is_binary(&1.audio_url) and &1.audio_url != ""))
    |> Enum.uniq_by(&{&1.simplified, &1.pinyin})
  end

  describe "VerifyStoryWorker" do
    test "passes, updates verification metadata and publishes automatically when audio is ready",
         context do
      story_id = create_story_via_worker(context)

      assert {:ok, %{skipped: false}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => story_id,
                 "key_prefix" => context.prefix
               })

      DeepSeekFake.set(verify: [@verification_pass])

      verify_job = enqueued_job!(VerifyStoryWorker, story_id)

      assert {:ok, %{story_id: ^story_id, passed: true, status: "published", score: 91}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      story = Library.get_story(story_id)
      assert story.status == "published"
      assert story.verification_status == "passed"
      assert story.verified_at != nil
      assert %DateTime{} = story.published_at
      assert story.verification_notes =~ "AI verifier passed"
      assert story.verification_notes =~ "score 91"

      verify_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :verify))
      assert length(verify_calls) == 1
      assert verify_calls |> hd() |> Map.get(:level) == 1
    end

    test "leaves a passing story draft until audio completes, then audio worker publishes",
         context do
      story_id = create_story_via_worker(context)
      DeepSeekFake.set(verify: [@verification_pass])
      verify_job = enqueued_job!(VerifyStoryWorker, story_id)

      assert {:ok, %{story_id: ^story_id, passed: true, status: "draft", score: 91}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      draft = Library.get_story_with_content(story_id)
      assert draft.status == "draft"
      assert draft.verification_status == "passed"
      assert draft.verified_at != nil
      assert draft.published_at == nil
      refute Pipeline.audio_complete?(draft)
      assert {:ok, %{status: "draft"}} = Pipeline.maybe_publish(story_id)

      assert {:ok, %{story_id: ^story_id, skipped: false}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => story_id,
                 "key_prefix" => context.prefix
               })

      published = Library.get_story_with_content(story_id)
      assert published.status == "published"
      assert %DateTime{} = published.published_at
      assert Pipeline.audio_complete?(published)
    end

    test "returns retryable error and does not claim regeneration when enqueue fails", context do
      story_id = create_story_via_worker(context)
      DeepSeekFake.set(verify: [@verification_fail])
      verify_job = enqueued_job!(VerifyStoryWorker, story_id)

      put_job_enqueuer(fn
        GenerateStoryWorker, _args -> {:error, :regen_boom}
        worker, args -> worker.new(args) |> Oban.insert()
      end)

      assert {:error, {:regeneration_enqueue_failed, :regen_boom}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      assert all_enqueued(worker: GenerateStoryWorker) == []

      story = Library.get_story(story_id)
      assert story.status == "draft"
      assert story.verification_status == "failed"
      assert story.published_at == nil
    end

    test "keeps the story as a failed draft with notes and enqueues regeneration when verification fails",
         context do
      story_id = create_story_via_worker(context)
      DeepSeekFake.set(verify: [@verification_fail])
      verify_job = enqueued_job!(VerifyStoryWorker, story_id)

      assert {:ok,
              %{
                story_id: ^story_id,
                passed: false,
                status: "draft",
                score: 40,
                regenerated: true,
                regeneration_attempt: 1
              }} = perform_job(VerifyStoryWorker, verify_job.args)

      story = Library.get_story(story_id)
      assert story.status == "draft"
      assert story.verification_status == "failed"
      assert story.published_at == nil
      assert story.verified_at != nil
      assert story.verification_notes =~ "AI verifier failed"
      assert story.verification_notes =~ "Translation is wrong"

      assert [regen_job] = all_enqueued(worker: GenerateStoryWorker)
      assert regen_job.args["regeneration_attempt"] == 1
      assert regen_job.args["hsk_level"] == 1
      assert regen_job.args["slug"] == "#{context.slug}-r1"
      assert regen_job.args["base_slug"] == context.slug
      assert regen_job.args["key_prefix"] == context.prefix
      assert regen_job.args["feedback"] =~ "AI verifier failed"
      assert regen_job.args["feedback"] =~ "Translation is wrong"
    end

    test "regeneration that passes verifies and publishes a new story while failed draft remains",
         context do
      story_id = create_story_via_worker(context)
      DeepSeekFake.set(verify: [@verification_fail])
      verify_job = enqueued_job!(VerifyStoryWorker, story_id)

      assert {:ok, %{passed: false, regenerated: true, regeneration_attempt: 1}} =
               perform_job(VerifyStoryWorker, verify_job.args)

      [regen_job] = all_enqueued(worker: GenerateStoryWorker)
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      assert {:ok, %{story_id: regenerated_id}} =
               perform_job(GenerateStoryWorker, regen_job.args)

      assert regenerated_id != story_id

      regen_verify_job = enqueued_job!(VerifyStoryWorker, regenerated_id)
      assert regen_verify_job.args["regeneration_attempt"] == 1
      assert regen_verify_job.args["base_slug"] == context.slug
      assert regen_verify_job.args["slug"] == "#{context.slug}-r1"

      assert {:ok, %{skipped: false}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => regenerated_id,
                 "key_prefix" => context.prefix
               })

      assert {:ok, %{passed: true, status: "published"}} =
               perform_job(VerifyStoryWorker, regen_verify_job.args)

      assert Library.get_story(regenerated_id).status == "published"
      assert Library.get_story(story_id).status == "draft"
      assert Library.get_story(story_id).verification_status == "failed"
    end

    test "regeneration is bounded and leaves the final failure as a draft with clear notes",
         context do
      story_id = create_story_via_worker(context)

      DeepSeekFake.set(
        story: fn _level, _opts -> ContentFixtures.valid_story() end,
        verify: fn _story, _level, _opts -> @verification_fail end
      )

      verify_job_0 = enqueued_job!(VerifyStoryWorker, story_id)

      assert {:ok, %{passed: false, regenerated: true, regeneration_attempt: 1}} =
               perform_job(VerifyStoryWorker, verify_job_0.args)

      regen_job_1 = enqueued_generate_job!(1)
      assert {:ok, %{story_id: story_id_2}} = perform_job(GenerateStoryWorker, regen_job_1.args)

      verify_job_1 = enqueued_job!(VerifyStoryWorker, story_id_2)

      assert {:ok, %{passed: false, regenerated: true, regeneration_attempt: 2}} =
               perform_job(VerifyStoryWorker, verify_job_1.args)

      regen_job_2 = enqueued_generate_job!(2)
      assert {:ok, %{story_id: story_id_3}} = perform_job(GenerateStoryWorker, regen_job_2.args)

      verify_job_2 = enqueued_job!(VerifyStoryWorker, story_id_3)

      assert {:ok,
              %{
                passed: false,
                status: "draft",
                regenerated: false,
                regeneration_attempt: 2
              }} = perform_job(VerifyStoryWorker, verify_job_2.args)

      # Exactly two regeneration jobs were enqueued, then the loop stopped.
      assert length(all_enqueued(worker: GenerateStoryWorker)) == 2

      final_story = Library.get_story(story_id_3)
      assert final_story.status == "draft"
      assert final_story.verification_status == "failed"
      assert final_story.published_at == nil
      assert final_story.verification_notes =~ "AI verifier failed"
      assert final_story.verification_notes =~ "Translation is wrong"
      assert final_story.verification_notes =~ "Regeneration limit reached"

      verify_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :verify))
      assert length(verify_calls) == 3
    end

    test "marks a deterministically invalid story failed without calling the verifier", context do
      story_id = create_story_via_worker(context)
      story = Library.get_story_with_content(story_id)

      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()

      {:ok, _} =
        Library.update_sentence(sentence, %{
          zh_text: "今天，我看到邻居。",
          pinyin: "Jīntiān, wǒ kàndào línjū.",
          en_text: "Today, I saw my neighbor."
        })

      DeepSeekFake.set(verify: [@verification_pass])

      assert {:ok, %{passed: false, status: "draft"}} =
               perform_job(VerifyStoryWorker, %{"story_id" => story_id})

      updated = Library.get_story(story_id)
      assert updated.status == "draft"
      assert updated.verification_status == "failed"
      assert updated.verification_notes =~ "Deterministic validation failed"
      assert updated.verification_notes =~ "邻居"

      assert Enum.filter(DeepSeekFake.calls(), &(&1.type == :verify)) == []
    end

    test "returns a retryable error when the verifier call fails", context do
      story_id = create_story_via_worker(context)
      DeepSeekFake.set(verify: [{:error, :timeout}])

      job = %Oban.Job{args: %{"story_id" => story_id}}
      assert {:error, {:verifier_error, :timeout}} = VerifyStoryWorker.perform(job)

      story = Library.get_story(story_id)
      assert story.status == "draft"
      assert story.verification_status == "pending"
    end

    test "cancels for a missing story" do
      assert {:cancel, message} =
               VerifyStoryWorker.perform(%Oban.Job{args: %{"story_id" => 123_456}})

      assert message =~ "story not found"
    end
  end

  defp enqueued_job!(worker, story_id) do
    [worker: worker]
    |> all_enqueued()
    |> Enum.find(&(&1.args["story_id"] == story_id))
    |> then(fn
      nil -> flunk("expected an enqueued #{inspect(worker)} job for story #{story_id}")
      job -> job
    end)
  end

  defp enqueued_generate_job!(regeneration_attempt) do
    [worker: GenerateStoryWorker]
    |> all_enqueued()
    |> Enum.find(&(&1.args["regeneration_attempt"] == regeneration_attempt))
    |> then(fn
      nil ->
        flunk("expected an enqueued GenerateStoryWorker job for attempt #{regeneration_attempt}")

      job ->
        job
    end)
  end

  describe "full worker chain" do
    test "generate -> audio -> verify publishes a complete story", context do
      story_id = create_story_via_worker(context)

      assert {:ok, %{skipped: false}} =
               perform_job(GenerateAudioWorker, %{
                 "story_id" => story_id,
                 "key_prefix" => context.prefix
               })

      DeepSeekFake.set(verify: [@verification_pass])

      assert {:ok, %{passed: true, status: "published"}} =
               perform_job(VerifyStoryWorker, %{"story_id" => story_id})

      story = Library.get_story_with_content(story_id)
      assert story.status == "published"
      assert story.verification_status == "passed"
      assert story.published_at != nil
      assert story.cover_image_url != nil
      assert Enum.all?(story.chapters, &(is_binary(&1.audio_url) and &1.audio_duration_ms > 0))

      assert Enum.all?(story.chapters, fn c ->
               Enum.all?(c.sentences, &is_binary(&1.audio_url))
             end)
    end
  end

  describe "worker configuration" do
    test "workers declare the expected queues, max_attempts and unique options" do
      for {worker, queue} <- [
            {GenerateStoryWorker, :content},
            {GenerateAudioWorker, :audio},
            {VerifyStoryWorker, :verification}
          ] do
        opts = worker.__opts__()
        assert opts[:queue] == queue
        assert opts[:max_attempts] == 3
        assert is_list(opts[:unique]) or is_map(opts[:unique])
      end
    end
  end
end
