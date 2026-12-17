defmodule LanguageApp.TestSupport.FakeObanSonar do
  @moduledoc """
  Minimal stand-in for `Oban.Sonar` under Oban's `:manual` test mode.

  Oban skips starting Sonar while testing, but Oban Web's connectivity component
  calls `Oban.Notifier.status/1`, which expects the Sonar process to answer
  `:get_status`. Starting this process lets tests render the embedded dashboard.
  """

  use GenServer

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, nil, name: Oban.Registry.via(Oban, Oban.Sonar))
  end

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call(:get_status, _from, state), do: {:reply, :solitary, state}
end
