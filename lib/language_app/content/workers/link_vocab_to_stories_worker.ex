defmodule LanguageApp.Content.Workers.LinkVocabToStoriesWorker do
  @moduledoc """
  Oban worker scheduled by `Oban.Plugins.Cron` to link saved vocabulary to
  sentences in existing published stories.

  Delegates to `LanguageApp.Vocabulary.StoryLinker.link_missing/1`, which
  processes unlinked `user_word_progress` rows in bounded batches and never
  overwrites an existing `reference_sentence_id`.

  Optional args (string keys, JSON-safe):

    * `"batch_size"` - rows per batch (default 500, capped 1000)
    * `"max_batches"` - batches per run (default 20, capped 100)
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 600]

  alias LanguageApp.Content.Workers.JobEnqueuer
  alias LanguageApp.Vocabulary.StoryLinker

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) when is_map(args) do
    opts =
      []
      |> maybe_put_opt(:batch_size, parse_positive_int(args["batch_size"]))
      |> maybe_put_opt(:max_batches, parse_positive_int(args["max_batches"]))

    {:ok, StoryLinker.link_missing(opts)}
  end

  @doc "Enqueues a linking run with optional `:batch_size` / `:max_batches`."
  @spec enqueue(keyword()) :: :ok | {:error, term()}
  def enqueue(opts \\ []) when is_list(opts) do
    args =
      %{}
      |> maybe_put_arg("batch_size", opts[:batch_size])
      |> maybe_put_arg("max_batches", opts[:max_batches])

    JobEnqueuer.insert(__MODULE__, args)
  end

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp maybe_put_arg(args, _key, nil), do: args

  defp maybe_put_arg(args, key, value) when is_integer(value) and value > 0,
    do: Map.put(args, key, value)

  defp maybe_put_arg(args, _key, _value), do: args

  defp parse_positive_int(value) when is_integer(value) and value > 0, do: value

  defp parse_positive_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_positive_int(_value), do: nil
end
