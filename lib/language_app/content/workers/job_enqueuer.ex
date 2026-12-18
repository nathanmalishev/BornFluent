defmodule LanguageApp.Content.Workers.JobEnqueuer do
  @moduledoc """
  Small wrapper around `Oban.insert/1` for workflow prerequisite jobs.

  Normalizes results to `:ok | {:error, reason}`. Oban unique conflicts return
  `{:ok, %Oban.Job{conflict?: true}}` when an equivalent job already exists, so
  any `{:ok, _}` is treated as durable success; only `{:error, reason}` is a
  real failure.

  Tests may override the enqueuer with
  `Application.put_env(:language_app, :worker_job_enqueuer, fn worker, args -> ... end)`.
  """

  @spec insert(module(), map()) :: :ok | {:error, term()}
  def insert(worker, args) when is_atom(worker) and is_map(args) do
    result =
      case Application.get_env(:language_app, :worker_job_enqueuer) do
        fun when is_function(fun, 2) -> fun.(worker, args)
        _ -> worker.new(args) |> Oban.insert()
      end

    case result do
      :ok -> :ok
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
