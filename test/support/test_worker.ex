defmodule LanguageApp.TestWorker do
  @moduledoc """
  Minimal Oban worker used by tests to verify the Oban/Lite configuration and
  `Oban.Testing` helpers. Sends `{:performed, value}` to the test process when
  performed inline via `perform_job/2`.
  """
  use Oban.Worker, queue: :default

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"value" => value}}) do
    send(self(), {:performed, value})
    :ok
  end
end
