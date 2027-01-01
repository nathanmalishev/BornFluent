defmodule LanguageAppWeb.PracticeController do
  @moduledoc """
  Authenticated pronunciation assessment endpoint (`POST /practice/assess`).

  Accepts multipart params `audio` (`%Plug.Upload{}`), `kind` (`"word"`), and
  `target_id`. The reference text is always fetched server-side from the target
  row; client-supplied text/pinyin is never accepted.

  Validation: audio presence, supported content types, max 8 MB, known target.
  Cost controls: per-user `LanguageApp.RateLimiter` hit (`{:practice_assess,
  user_id}`) and the global concurrency gate inside `Practice.assess_word/6`.

  Responses are JSON; errors use `%{"error" => %{"code" => ..., "message" =>
  ...}}` with friendly learner copy. Provider/internal error details and API
  keys are never returned.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Practice
  alias LanguageApp.RateLimiter

  @max_audio_bytes 8 * 1024 * 1024

  @allowed_content_types MapSet.new([
                           "audio/webm",
                           "video/webm",
                           "audio/ogg",
                           "application/ogg",
                           "audio/mp4",
                           "video/mp4",
                           "audio/m4a",
                           "audio/x-m4a",
                           "audio/wav",
                           "audio/x-wav",
                           "audio/wave",
                           "audio/vnd.wave",
                           "audio/mpeg",
                           "audio/mp3"
                         ])

  @extension_by_type %{
    "audio/webm" => "webm",
    "video/webm" => "webm",
    "audio/ogg" => "ogg",
    "application/ogg" => "ogg",
    "audio/mp4" => "m4a",
    "video/mp4" => "m4a",
    "audio/m4a" => "m4a",
    "audio/x-m4a" => "m4a",
    "audio/wav" => "wav",
    "audio/x-wav" => "wav",
    "audio/wave" => "wav",
    "audio/vnd.wave" => "wav",
    "audio/mpeg" => "mp3",
    "audio/mp3" => "mp3"
  }

  @doc "POST /practice/assess"
  def assess(conn, params) when is_map(params) do
    user = conn.assigns[:current_user]
    language = LanguageApp.Languages.code_or_default(get_session(conn, "language_code"))

    cond do
      is_nil(user) ->
        json_error(conn, :unauthorized, "unauthenticated", "Please sign in to continue.")

      not Practice.assessment_enabled?() or
          not LanguageApp.Languages.feature?(language, :assessment) ->
        json_error(
          conn,
          :service_unavailable,
          "practice_unavailable",
          "Practice is not configured right now."
        )

      true ->
        handle_assess(conn, user, params)
    end
  end

  def assess(conn, _params) do
    json_error(conn, :bad_request, "invalid_request", "Invalid request.")
  end

  defp handle_assess(conn, user, params) do
    with {:ok, kind} <- validate_kind(params["kind"]),
         {:ok, target_id} <- validate_target_id(params["target_id"]),
         {:ok, kind, target} <- fetch_target(kind, target_id),
         {:ok, audio} <- validate_audio(params["audio"]),
         :ok <- check_rate_limit(user.id) do
      audio_bytes = audio.bytes

      result =
        case kind do
          "word" ->
            Practice.assess_word(
              user,
              target,
              audio_bytes,
              audio.filename,
              audio.content_type,
              []
            )

          "sentence" ->
            Practice.assess_sentence(
              user,
              target,
              audio_bytes,
              audio.filename,
              audio.content_type,
              []
            )
        end

      case result do
        {:ok, payload} ->
          payload =
            if dev_or_test?() do
              Map.put(payload, :test_mode, payload[:test?] == true)
            else
              payload
            end

          conn
          |> put_status(:ok)
          |> json(payload)

        {:error, reason} ->
          error_response(conn, reason)
      end
    else
      {:error, :rate_limited, retry_after_ms} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(div(retry_after_ms + 999, 1000)))
        |> json_error(
          :too_many_requests,
          "rate_limited",
          "Too many attempts — take a breath and try again in a few seconds.",
          %{retry_after_ms: retry_after_ms}
        )

      {:error, status, code, message} ->
        json_error(conn, status, code, message)
    end
  end

  defp validate_kind(kind) when kind in ["word", "sentence"], do: {:ok, kind}

  defp validate_kind(_other) do
    {:error, :unprocessable_entity, "unsupported_kind", "That practice mode is not supported."}
  end

  defp validate_target_id(nil),
    do: {:error, :unprocessable_entity, "missing_target", "Choose a practice item first."}

  defp validate_target_id(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp validate_target_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> {:ok, parsed}
      _ -> {:error, :not_found, "target_not_found", "Practice item not found."}
    end
  end

  defp validate_target_id(_),
    do: {:error, :not_found, "target_not_found", "Practice item not found."}

  defp fetch_target("word", target_id) do
    case Practice.get_practice_word(target_id) do
      nil -> {:error, :not_found, "target_not_found", "Practice item not found."}
      entry -> {:ok, "word", entry}
    end
  end

  defp fetch_target("sentence", target_id) do
    case Practice.get_practice_sentence(target_id) do
      nil -> {:error, :not_found, "target_not_found", "Practice item not found."}
      sentence -> {:ok, "sentence", sentence}
    end
  end

  defp validate_audio(%Plug.Upload{path: path} = upload) when is_binary(path) do
    content_type = normalize_content_type(upload.content_type)

    cond do
      not MapSet.member?(@allowed_content_types, content_type) ->
        {:error, :unprocessable_entity, "unsupported_audio_type",
         "That audio format isn't supported — try recording again."}

      true ->
        read_result = File.read(path)
        _ = Plug.Upload.delete(upload)

        case read_result do
          {:ok, bytes} ->
            cond do
              byte_size(bytes) == 0 ->
                {:error, :unprocessable_entity, "invalid_audio",
                 "That recording was empty — please record again."}

              byte_size(bytes) > @max_audio_bytes ->
                {:error, :unprocessable_entity, "audio_too_large",
                 "That recording is too large — keep it under 8 MB."}

              true ->
                filename = normalized_filename(upload.filename, content_type)
                {:ok, %{bytes: bytes, filename: filename, content_type: content_type}}
            end

          {:error, _reason} ->
            {:error, :unprocessable_entity, "invalid_audio",
             "That recording could not be read — please record again."}
        end
    end
  end

  defp validate_audio(_other) do
    {:error, :unprocessable_entity, "missing_audio", "Please record audio before submitting."}
  end

  defp normalize_content_type(value) when is_binary(value) do
    value
    |> String.split(";", parts: 2)
    |> hd()
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_content_type(_), do: ""

  defp normalized_filename(filename, content_type) when is_binary(filename) do
    trimmed = String.trim(filename)
    if trimmed == "", do: fallback_filename(content_type), else: trimmed
  end

  defp normalized_filename(_filename, content_type), do: fallback_filename(content_type)

  defp fallback_filename(content_type) do
    extension = Map.get(@extension_by_type, content_type, "webm")
    "recording.#{extension}"
  end

  defp check_rate_limit(user_id) do
    case RateLimiter.hit(
           {:practice_assess, user_id},
           Practice.rate_limit(),
           Practice.rate_window_ms()
         ) do
      :ok -> :ok
      {:limited, retry_after_ms} -> {:error, :rate_limited, retry_after_ms}
    end
  end

  ## Error mapping (never includes internal details or keys)

  defp error_response(conn, :busy) do
    json_error(
      conn,
      :service_unavailable,
      "practice_busy",
      "Practice is busy right now — please try again in a moment."
    )
  end

  defp error_response(conn, :invalid_target) do
    json_error(conn, :not_found, "target_not_found", "Practice item not found.")
  end

  defp error_response(conn, :invalid_user) do
    json_error(conn, :unauthorized, "unauthenticated", "Please sign in to continue.")
  end

  defp error_response(conn, {:toneperfect, :not_configured}) do
    json_error(
      conn,
      :service_unavailable,
      "practice_unavailable",
      "Practice is not configured right now."
    )
  end

  defp error_response(conn, {:toneperfect, reason, _details}) do
    map_provider_error(conn, reason)
  end

  defp error_response(conn, {:toneperfect, reason}) do
    map_provider_error(conn, reason)
  end

  defp error_response(conn, _reason) do
    json_error(
      conn,
      :unprocessable_entity,
      "assessment_failed",
      "Assessment could not be completed — please try again."
    )
  end

  defp map_provider_error(conn, reason)
       when reason in [:invalid_audio, :missing_audio, :invalid_content_type] do
    json_error(
      conn,
      :unprocessable_entity,
      "invalid_audio",
      "That recording could not be processed — please record again."
    )
  end

  defp map_provider_error(conn, reason)
       when reason in [
              :invalid_reference,
              :invalid_language,
              :invalid_request,
              :different_content
            ] do
    json_error(
      conn,
      :unprocessable_entity,
      "invalid_reference",
      "This practice item could not be processed."
    )
  end

  defp map_provider_error(conn, reason) when reason in [:rate_limit] do
    json_error(
      conn,
      :too_many_requests,
      "rate_limited",
      "Too many attempts — take a breath and try again in a few seconds."
    )
  end

  defp map_provider_error(conn, _reason) do
    json_error(
      conn,
      :service_unavailable,
      "practice_unavailable",
      "Practice is temporarily unavailable — please try again."
    )
  end

  defp json_error(conn, status, code, message, extra \\ %{}) do
    error = Map.merge(%{code: code, message: message}, extra)

    conn
    |> put_status(status)
    |> json(%{error: error})
  end

  defp dev_or_test? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
      Mix.env() in [:dev, :test]
  end
end
