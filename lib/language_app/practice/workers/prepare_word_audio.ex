defmodule LanguageApp.Practice.Workers.PrepareWordAudio do
  @moduledoc """
  Oban worker (queue `:audio`, max attempts 2) that pre-generates cached model
  audio for a practice word via `LanguageApp.Practice.ensure_word_audio/1`.

  Idempotent: `WordAudio.ensure_audio/2` returns the cached signed URL without
  calling Azure when a reference contour with `audio_storage_key` exists.
  Unique per `dictionary_entry_id` for 24 hours. Missing Azure configuration
  cancels the job (no retry) so word practice still works without model audio.
  """

  use Oban.Worker,
    queue: :audio,
    max_attempts: 2,
    unique: [period: 86_400, keys: [:dictionary_entry_id]]

  alias LanguageApp.Practice

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"dictionary_entry_id" => id}}) do
    case parse_id(id) do
      nil ->
        {:cancel, "invalid dictionary_entry_id"}

      entry_id ->
        case Practice.get_practice_word(entry_id) do
          nil ->
            {:cancel, "word not found: #{entry_id}"}

          entry ->
            case Practice.ensure_word_audio(entry) do
              {:ok, audio} ->
                {:ok,
                 %{
                   dictionary_entry_id: entry.id,
                   storage_key: fetch(audio, :storage_key),
                   duration_ms: fetch(audio, :duration_ms),
                   voice: fetch(audio, :voice)
                 }}

              {:error, :not_configured} ->
                {:cancel, "word audio is not configured"}

              {:error, :invalid_entry} ->
                {:cancel, "invalid word entry"}

              {:error, reason} ->
                {:error, reason}
            end
        end
    end
  end

  def perform(%Oban.Job{args: args}), do: {:cancel, "invalid args: #{inspect(args)}"}

  defp parse_id(id) when is_integer(id) and id > 0, do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  defp fetch(map, key) when is_map(map) and is_atom(key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp fetch(_, _), do: nil
end
