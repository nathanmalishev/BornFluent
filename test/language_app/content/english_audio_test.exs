defmodule LanguageApp.Content.EnglishAudioTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.{EnglishAudio, Speech}
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.Library
  alias LanguageApp.Storage.Local

  setup do
    start_supervised!(SpeechFake)
    SpeechFake.reset()

    old_speech = Application.get_env(:language_app, Speech)
    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    on_exit(fn ->
      if old_speech,
        do: Application.put_env(:language_app, Speech, old_speech),
        else: Application.delete_env(:language_app, Speech)
    end)

    prefix = "test-english-audio-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    %{prefix: prefix}
  end

  defp create_story(context) do
    story =
      story_fixture(%{
        title_en: "Backfill #{System.unique_integer([:positive])}",
        status: "published",
        hsk_level: 1,
        cover_image_url: "seed/covers/backfill-#{System.unique_integer([:positive])}.svg"
      })

    chapter =
      chapter_fixture(story, %{
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1.mp3",
        audio_duration_ms: 3000
      })

    %{story: story, chapter: chapter}
  end

  test "backfills missing English clips idempotently and skips existing/blank ones", context do
    %{story: story, chapter: chapter} = create_story(context)

    missing =
      sentence_fixture(chapter, %{
        zh_text: "你好。",
        en_text: " Hello. ",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3",
        audio_start_ms: 0,
        audio_end_ms: 1000
      })

    existing =
      sentence_fixture(chapter, %{
        zh_text: "再见。",
        en_text: "Goodbye.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-2.mp3",
        english_audio_url: "seed/audio/backfill-story/chapter-1/sentence-2-en.mp3"
      })

    blank = sentence_fixture(chapter, %{zh_text: "   ", en_text: "   "})

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)

    assert %{stories: 1, backfilled: 1, skipped: 2, candidates: 1, failed: []} = report

    expected_key = "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1-en.mp3"
    assert Library.get_sentence(missing.id).english_audio_url == expected_key
    assert File.read!(Path.join(Local.root(), expected_key)) =~ "FAKE_MP3:Hello."
    assert Library.get_sentence(existing.id).english_audio_url == existing.english_audio_url
    assert Library.get_sentence(blank.id).english_audio_url == nil

    assert [call] = SpeechFake.calls()
    assert call.text == "Hello."
    assert call.opts[:voice] == Speech.english_voice()

    report_again = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)
    assert %{backfilled: 0, skipped: 3, candidates: 0, failed: []} = report_again
    assert length(SpeechFake.calls()) == 1
  end

  test "dry run reports candidates without synthesizing or updating", context do
    %{story: story, chapter: chapter} = create_story(context)

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "你好。",
        en_text: "Hello.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3"
      })

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix, dry_run: true)

    assert %{backfilled: 0, candidates: 1, skipped: 0, failed: [], dry_run: true} = report
    assert Library.get_sentence(sentence.id).english_audio_url == nil
    assert SpeechFake.calls() == []

    output =
      capture_io(fn ->
        Mix.Tasks.Content.BackfillEnglishAudio.run([
          "--story-id",
          to_string(story.id),
          "--dry-run"
        ])
      end)

    assert output =~ "dry run"
    assert output =~ "candidates=1"
  end

  test "collects per-sentence failures and continues", context do
    %{story: story, chapter: chapter} = create_story(context)

    good =
      sentence_fixture(chapter, %{
        zh_text: "好的。",
        en_text: "Okay.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3"
      })

    bad =
      sentence_fixture(chapter, %{
        zh_text: "不好。",
        en_text: "Bad.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-2.mp3"
      })

    SpeechFake.set(
      speech: fn text, _opts ->
        if text == "Bad.", do: {:error, :boom}, else: SpeechFake.default_result(text)
      end
    )

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)

    assert report.backfilled == 1
    assert Library.get_sentence(good.id).english_audio_url =~ "-en.mp3"
    assert Library.get_sentence(bad.id).english_audio_url == nil
    assert [%{story_id: story_id, sentence_id: sentence_id, reason: :boom}] = report.failed
    assert story_id == story.id
    assert sentence_id == bad.id

    SpeechFake.reset()

    report_retry = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)
    assert report_retry.backfilled == 1
    assert report_retry.failed == []
    assert Library.get_sentence(bad.id).english_audio_url =~ "sentence-2-en.mp3"
  end

  test "avoids key collisions with another sentence's existing clip", context do
    %{story: story, chapter: chapter} = create_story(context)

    reserved_key = "#{context.prefix}/audio/backfill-story/chapter-1/sentence-2-en.mp3"

    existing =
      sentence_fixture(chapter, %{
        zh_text: "第一句。",
        en_text: "Existing.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3",
        english_audio_url: reserved_key
      })

    colliding =
      sentence_fixture(chapter, %{
        zh_text: "第二句。",
        en_text: "Second.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-2.mp3"
      })

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)

    assert %{backfilled: 1, skipped: 1, failed: []} = report
    assert Library.get_sentence(existing.id).english_audio_url == reserved_key

    new_key = Library.get_sentence(colliding.id).english_audio_url
    assert new_key != reserved_key
    assert new_key =~ "sentence-2-en-s#{colliding.id}.mp3"
    assert File.read!(Path.join(Local.root(), new_key)) =~ "FAKE_MP3:Second."
  end

  test "conditional publish keeps a clip published first by another run", context do
    %{story: story, chapter: chapter} = create_story(context)

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "你好。",
        en_text: "Hello.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3"
      })

    our_key = "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1-en.mp3"

    SpeechFake.set(
      speech: fn _text, _opts ->
        {:ok, _} = Library.update_sentence(sentence, %{english_audio_url: our_key})
        SpeechFake.default_result("Hello.")
      end
    )

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)

    assert report.backfilled == 0
    assert report.skipped == 1
    assert report.failed == []
    assert Library.get_sentence(sentence.id).english_audio_url == our_key
    assert File.read!(Path.join(Local.root(), our_key)) =~ "FAKE_MP3:Hello."
  end

  test "failed publish cleans up only an unreferenced uploaded clip", context do
    %{story: story, chapter: chapter} = create_story(context)

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "你好。",
        en_text: "Hello.",
        audio_url: "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1.mp3"
      })

    rival_key = "#{context.prefix}/audio/backfill-story/chapter-1/rival-en.mp3"

    SpeechFake.set(
      speech: fn _text, _opts ->
        {:ok, _} = Library.update_sentence(sentence, %{english_audio_url: rival_key})
        SpeechFake.default_result("Hello.")
      end
    )

    report = EnglishAudio.backfill_all(story_id: story.id, prefix: context.prefix)

    assert report.backfilled == 0
    assert report.skipped == 1
    assert report.failed == []
    assert Library.get_sentence(sentence.id).english_audio_url == rival_key

    uploaded_key = "#{context.prefix}/audio/backfill-story/chapter-1/sentence-1-en.mp3"
    refute File.exists?(Path.join(Local.root(), uploaded_key))
  end
end
