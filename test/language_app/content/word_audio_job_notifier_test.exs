defmodule LanguageApp.Content.WordAudioJobNotifierTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{WordAudio, WordAudioJobNotifier, WordLookup}
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker

  setup do
    :ok = WordAudioJobNotifier.attach()
    WordLookup.subscribe()
    WordAudio.subscribe()
    :ok
  end

  describe "handle_event/4" do
    test "broadcasts on non-skipped successful stop events" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => 42}),
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      assert_receive {:word_definitions_updated, [42]}

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => "43"}),
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      assert_receive {:word_definitions_updated, [43]}
    end

    test "broadcasts pending-status changes for skipped jobs without definition updates" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => 44}),
          state: :success,
          result: {:ok, %{skipped: true}}
        }
      )

      assert_receive {:word_audio_pending_changed, [44]}
      refute_receive {:word_definitions_updated, _}, 50
    end

    test "broadcasts on retryable and terminal exception events" do
      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => 45}),
          state: :failure,
          result: {:error, :tts_failed}
        }
      )

      assert_receive {:word_definitions_updated, [45]}

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => 46}),
          state: :discard,
          result: {:error, :tts_failed}
        }
      )

      assert_receive {:word_definitions_updated, [46]}
    end

    test "ignores unrelated workers and malformed args" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: %Oban.Job{
            worker: "LanguageApp.Content.Workers.SomeOtherWorker",
            args: %{"dictionary_entry_id" => 47}
          },
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"dictionary_entry_id" => "not-an-id"}),
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{}),
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      refute_receive {:word_definitions_updated, _}, 50
    end
  end

  defp job(args) do
    %Oban.Job{
      worker: inspect(GenerateWordAudioWorker),
      args: args
    }
  end
end
