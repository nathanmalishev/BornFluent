defmodule LanguageApp.Content.WordLookupJobNotifierTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{WordLookup, WordLookupJobNotifier}
  alias LanguageApp.Content.Workers.LookupWordDefinitionsWorker

  setup do
    :ok = WordLookupJobNotifier.attach()
    WordLookup.subscribe()
    WordLookup.subscribe_lookup_status()
    :ok
  end

  describe "handle_event/4" do
    test "broadcasts lookup finished on stop events including unresolved results" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"entry_ids" => [10, 11]}),
          state: :success,
          result: {:ok, %{updated_ids: [], unresolved_ids: [10, 11]}}
        }
      )

      assert_receive {:word_lookup_finished, [10, 11]}
      refute_receive {:word_definitions_updated, _}, 50
    end

    test "broadcasts lookup finished on successful stop and exception/discard events" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: job(%{"entry_ids" => [12]}),
          state: :success,
          result: {:ok, %{updated_ids: [12], unresolved_ids: []}}
        }
      )

      assert_receive {:word_lookup_finished, [12]}

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: job(%{"entry_ids" => ["13"]}),
          state: :failure,
          result: {:error, :timeout}
        }
      )

      assert_receive {:word_lookup_finished, [13]}

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: job(%{"entry_ids" => [14, 15]}),
          state: :discard,
          result: {:error, :timeout}
        }
      )

      assert_receive {:word_lookup_finished, [14, 15]}
    end

    test "ignores unrelated workers and malformed args" do
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: %Oban.Job{
            worker: "LanguageApp.Content.Workers.SomeOtherWorker",
            args: %{"entry_ids" => [16]}
          },
          state: :success,
          result: {:ok, %{}}
        }
      )

      for args <- [
            %{"entry_ids" => "not-a-list"},
            %{"entry_ids" => ["not-an-id", 0, -1]},
            %{"entry_ids" => []},
            %{}
          ] do
        :telemetry.execute(
          [:oban, :job, :stop],
          %{},
          %{
            job: job(args),
            state: :success,
            result: {:ok, %{}}
          }
        )
      end

      refute_receive {:word_lookup_finished, _}, 50
    end
  end

  defp job(args) do
    %Oban.Job{
      worker: inspect(LookupWordDefinitionsWorker),
      args: args
    }
  end
end
