defmodule LanguageApp.Content.WordLookupJobNotifier do
  @moduledoc """
  Broadcasts a lookup-finished event after `LookupWordDefinitionsWorker` jobs
  reach an outcome recorded by Oban (completed, retryable, discarded, or
  cancelled).

  Definition updates are still broadcast from `WordLookup.fill_entries/2`;
  this notifier only signals that a lookup attempt has finished so open
  vocabulary screens can re-check actual pending Oban state (retryable jobs
  stay pending, while unresolved or discarded jobs stop showing the spinner).
  """

  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Content.Workers.LookupWordDefinitionsWorker

  @handler_id "language-app-word-lookup-job-events"
  @events [[:oban, :job, :stop], [:oban, :job, :exception]]
  @worker inspect(LookupWordDefinitionsWorker)

  @doc "Attaches the Oban job telemetry handler once per VM."
  @spec attach() :: :ok
  def attach do
    case :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  @doc false
  @spec handle_event([atom()], map(), map(), term()) :: :ok
  def handle_event(_event, _measurements, meta, _config) do
    case meta do
      %{job: %Oban.Job{worker: @worker, args: args}} ->
        case parse_entry_ids(args) do
          [] ->
            :ok

          entry_ids ->
            _ = WordLookup.broadcast_lookup_finished(entry_ids)
            :ok
        end

      _ ->
        :ok
    end

    :ok
  end

  defp parse_entry_ids(%{"entry_ids" => entry_ids}) when is_list(entry_ids) do
    entry_ids
    |> Enum.map(&parse_id/1)
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp parse_entry_ids(_args), do: []

  defp parse_id(value) when is_integer(value) and value > 0, do: value

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_id(_value), do: nil
end
