defmodule LanguageApp.Content.Workers.LookupWordDefinitionsWorker do
  @moduledoc """
  Oban worker (queue `:content`) that fills missing English definitions (plus
  blank pinyin/HSK level) for imported dictionary entries using one batched
  DeepSeek lookup per job.

  Jobs are unique per sorted batch of entry ids for 24 hours so repeated page
  loads/imports do not enqueue duplicate LLM calls. Entries are re-checked in
  `WordLookup.fill_entries/2`, so entries already filled by another job are
  skipped without calling DeepSeek. Each entry has a hard cap of 5 DeepSeek
  lookup attempts across all jobs and retries, tracked on
  `dictionary_entries.definition_lookup_attempts`.
  """

  use Oban.Worker,
    queue: :content,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:batch_key]]

  alias LanguageApp.Content.{WordLookup, Workers.JobEnqueuer}

  @max_batch_words 500

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    entry_ids = WordLookup.normalize_ids(args["entry_ids"] || [])

    if entry_ids == [] do
      {:cancel, "missing entry_ids"}
    else
      WordLookup.fill_entries(entry_ids, job_opts(args))
    end
  end

  @doc "Enqueues batched definition-lookup jobs for the given dictionary entry ids."
  @spec enqueue([integer()]) :: :ok
  def enqueue(entry_ids) when is_list(entry_ids) do
    entry_ids
    |> WordLookup.normalize_ids()
    |> Enum.chunk_every(@max_batch_words)
    |> Enum.each(fn batch ->
      batch_key =
        :crypto.hash(:sha256, Enum.join(batch, ","))
        |> Base.encode16(case: :lower)

      _ =
        JobEnqueuer.insert(__MODULE__, %{
          "entry_ids" => batch,
          "batch_key" => batch_key
        })
    end)

    :ok
  end

  defp job_opts(args) when is_map(args) do
    case args["deepseek_opts"] do
      opts when is_map(opts) -> Map.to_list(opts)
      opts when is_list(opts) -> opts
      _ -> []
    end
  end
end
