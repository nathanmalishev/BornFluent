defmodule LanguageApp.ObanTest do
  use LanguageApp.DataCase

  alias LanguageApp.TestWorker

  test "Oban is configured with the SQLite Lite engine and manual testing" do
    config = Oban.config()

    assert config.engine == Oban.Engines.Lite
    assert config.repo == LanguageApp.Repo
    assert config.testing == :manual

    configured = Application.get_env(:language_app, Oban)
    queues = Keyword.get(configured, :queues, [])
    queue_names = Keyword.keys(queues)

    assert :default in queue_names
    assert :content in queue_names
    assert :audio in queue_names
    assert :verification in queue_names
    assert Keyword.get(configured, :engine) == Oban.Engines.Lite
  end

  test "the oban_jobs table exists from the migration" do
    assert %{rows: [[count]]} =
             Ecto.Adapters.SQL.query!(LanguageApp.Repo, "SELECT count(*) FROM oban_jobs", [])

    assert is_integer(count)
  end

  test "jobs can be enqueued and performed with Oban.Testing" do
    assert {:ok, job} = %{"value" => 42} |> TestWorker.new() |> Oban.insert()

    assert_enqueued(worker: TestWorker, args: %{"value" => 42})
    assert job.queue == "default"

    assert :ok = perform_job(TestWorker, job.args)
    assert_received {:performed, 42}
  end
end
