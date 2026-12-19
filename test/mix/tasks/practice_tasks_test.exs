defmodule Mix.Tasks.PracticeTasksTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Practice.Workers.PrepareWordAudio

  test "practice.prepare_words enqueues PrepareWordAudio jobs with level/limit filtering" do
    entry1 =
      dictionary_entry_fixture(%{
        simplified: "一",
        pinyin: "yī",
        hsk_level: 1,
        frequency_rank: 1
      })

    entry2 =
      dictionary_entry_fixture(%{
        simplified: "二",
        pinyin: "èr",
        hsk_level: 2,
        frequency_rank: 1
      })

    entry3 =
      dictionary_entry_fixture(%{
        simplified: "三",
        pinyin: "sān",
        hsk_level: 3,
        frequency_rank: 1
      })

    output =
      capture_io(fn ->
        Mix.Tasks.Practice.PrepareWords.run(["--levels", "2-3", "--limit", "1"], [])
      end)

    assert output =~ "prepare_words:"
    assert output =~ "ok=1"
    assert_enqueued(worker: PrepareWordAudio, args: %{"dictionary_entry_id" => entry2.id})
    refute_enqueued(worker: PrepareWordAudio, args: %{"dictionary_entry_id" => entry3.id})
    refute_enqueued(worker: PrepareWordAudio, args: %{"dictionary_entry_id" => entry1.id})
  end
end
