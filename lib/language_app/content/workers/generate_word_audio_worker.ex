defmodule LanguageApp.Content.Workers.GenerateWordAudioWorker do
  @moduledoc """
  Oban worker (queue `:audio`) that generates a standalone pronunciation clip
  for a dictionary entry without word audio.

  Used for imported/marked vocabulary that did not come through the story
  pipeline. Idempotent: entries that already have an `audio_url` are skipped
  without calling the speech provider. Unique per `dictionary_entry_id` for
  24 hours; `max_attempts: 3`.
  """

  use Oban.Worker,
    queue: :audio,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:dictionary_entry_id]]

  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary
  alias LanguageApp.Content.WordAudio
  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Content.Workers.JobEnqueuer

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case parse_id(args["dictionary_entry_id"]) do
      nil ->
        {:cancel, "invalid dictionary_entry_id: #{inspect(args["dictionary_entry_id"])}"}

      entry_id ->
        case Vocabulary.get_dictionary_entry(entry_id) do
          nil ->
            {:cancel, "dictionary entry not found: #{entry_id}"}

          entry ->
            if present_string?(entry.audio_url) and playable?(entry.audio_url) do
              {:ok, %{dictionary_entry_id: entry_id, skipped: true, audio_url: entry.audio_url}}
            else
              case WordAudio.ensure_entry_audio(entry, force: present_string?(entry.audio_url)) do
                {:ok, updated} ->
                  _ = WordLookup.broadcast_updated([updated.id])

                  {:ok,
                   %{
                     dictionary_entry_id: entry_id,
                     skipped: false,
                     audio_url: updated.audio_url
                   }}

                {:error, reason} ->
                  {:error, reason}
              end
            end
        end
    end
  end

  @doc "Enqueues word-audio generation for a dictionary entry id."
  @spec enqueue(integer()) :: :ok | {:error, term()}
  def enqueue(dictionary_entry_id) when is_integer(dictionary_entry_id) do
    JobEnqueuer.insert(__MODULE__, %{"dictionary_entry_id" => dictionary_entry_id})
  end

  def enqueue(_dictionary_entry_id), do: {:error, :invalid_dictionary_entry_id}

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""

  defp playable?(key) do
    Storage.exists?(key)
  rescue
    _ -> false
  catch
    _, _ -> false
  end
end
