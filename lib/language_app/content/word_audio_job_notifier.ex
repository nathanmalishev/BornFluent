defmodule LanguageApp.Content.WordAudioJobNotifier do
  @moduledoc """
  Broadcasts dictionary entry updates after `GenerateWordAudioWorker` jobs
  reach an outcome recorded by Oban.

  Oban emits `[:oban, :job, :stop]` and `[:oban, :job, :exception]` telemetry
  events after persisting the job's new state. Broadcasting from this handler
  (instead of inside `perform/1`) means open vocabulary screens reload after
  the job is already `completed`, `retryable`, or `discarded`.
  """

  alias LanguageApp.Content.{WordAudio, WordLookup}
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker

  @handler_id "language-app-word-audio-job-events"
  @events [[:oban, :job, :stop], [:oban, :job, :exception]]
  @worker inspect(GenerateWordAudioWorker)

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
        case parse_entry_id(args) do
          nil ->
            :ok

          entry_id ->
            if skipped?(meta) do
              _ = WordAudio.broadcast_pending_changed([entry_id])
            else
              _ = WordLookup.broadcast_updated([entry_id])
            end

            :ok
        end

      _ ->
        :ok
    end

    :ok
  end

  defp skipped?(%{result: {:ok, %{skipped: true}}}), do: true
  defp skipped?(_meta), do: false

  defp parse_entry_id(%{"dictionary_entry_id" => entry_id}) when is_integer(entry_id),
    do: entry_id

  defp parse_entry_id(%{"dictionary_entry_id" => entry_id}) when is_binary(entry_id) do
    case Integer.parse(String.trim(entry_id)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_entry_id(_args), do: nil
end
