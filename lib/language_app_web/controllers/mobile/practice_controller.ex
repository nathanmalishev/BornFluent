defmodule LanguageAppWeb.Mobile.PracticeController do
  @moduledoc """
  Mobile speaking/pitch practice endpoints.

  * `GET /api/v1/practice/config` - public `{enabled: boolean}`.
  * `POST /api/v1/practice/assess` - bearer multipart assessment with mobile
    dictionary/sentence target translation, strict validation order, rate
    limiting, concurrency guard (inside `Practice`), and safe provider error
    mapping.
  * `GET /api/v1/practice/attempts/:id` - bearer owner-scoped attempt restore.

  Responses wrap the full `Practice.result_for_attempt/1` payload (including
  `chart` and sentence `characters`) translated to mobile content IDs.
  """
  use LanguageAppWeb, :controller

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Story}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Practice
  alias LanguageApp.RateLimiter
  alias LanguageApp.Repo
  alias LanguageAppWeb.MobileJSON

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

  @doc "GET /api/v1/practice/config"
  def config(conn, _params) do
    conn
    |> put_status(:ok)
    |> json(%{enabled: Practice.assessment_enabled?()})
  end

  @doc "POST /api/v1/practice/assess"
  def assess(conn, params) when is_map(params) do
    user = conn.assigns.current_user

    with {:ok, kind} <- validate_kind(params["kind"]),
         {:ok, target_id} <- validate_target_id(params["target_id"]),
         {:ok, target} <- fetch_target(kind, target_id),
         {:ok, audio} <- validate_audio(params["audio"]),
         :ok <- ensure_enabled(),
         :ok <- check_rate_limit(user.id) do
      run_assessment(conn, user, kind, target, audio)
    else
      {:error, {:validation, fields}} ->
        MobileJSON.validation_error(conn, fields)

      {:error, :assessment_unavailable} ->
        MobileJSON.error(
          conn,
          503,
          "assessment_unavailable",
          "Speaking assessment is not configured."
        )

      {:error, {:rate_limited, retry_after_ms}} ->
        MobileJSON.rate_limited(conn, retry_after_ms)
    end
  end

  def assess(conn, _params) do
    MobileJSON.validation_error(conn, %{"kind" => ["must be word or sentence"]})
  end

  @doc "GET /api/v1/practice/attempts/:id"
  def attempt(conn, %{"id" => id}) do
    user = conn.assigns.current_user

    with {:ok, attempt_id} <- parse_positive_int(id),
         %{} = attempt <- Practice.get_attempt(user.id, attempt_id) do
      result = MobileJSON.practice_result(attempt)

      conn
      |> put_status(:ok)
      |> json(%{attempt_id: attempt.id, result: result})
    else
      _ -> attempt_not_found(conn)
    end
  end

  def attempt(conn, _params), do: attempt_not_found(conn)

  ## Validation

  defp validate_kind(kind) when kind in ["word", "sentence"], do: {:ok, kind}

  defp validate_kind(kind) when is_binary(kind) do
    case String.trim(kind) do
      trimmed when trimmed in ["word", "sentence"] -> {:ok, trimmed}
      _ -> {:error, {:validation, %{"kind" => ["must be word or sentence"]}}}
    end
  end

  defp validate_kind(_kind) do
    {:error, {:validation, %{"kind" => ["must be word or sentence"]}}}
  end

  defp validate_target_id(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp validate_target_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 ->
        {:ok, parsed}

      _ ->
        {:error, {:validation, %{"target_id" => ["must be a valid target id"]}}}
    end
  end

  defp validate_target_id(_value) do
    {:error, {:validation, %{"target_id" => ["must be a valid target id"]}}}
  end

  defp fetch_target("word", mobile_id) do
    case ContentIds.mobile_dict_to_db_entry(mobile_id) do
      {:ok, entry} -> {:ok, entry}
      :error -> target_does_not_exist()
    end
  end

  defp fetch_target("sentence", mobile_id) do
    with {:ok, sentence} <- ContentIds.mobile_sentence_to_db_sentence(mobile_id),
         true <- not is_nil(sentence.zh_text) and String.trim(sentence.zh_text) != "",
         %{status: "published", source: source} <-
           Repo.one(
             from s in Story,
               join: c in Chapter,
               on: c.story_id == s.id,
               where: c.id == ^sentence.chapter_id,
               select: %{status: s.status, source: s.source}
           ),
         true <- source != "custom" do
      {:ok, sentence}
    else
      _ -> target_does_not_exist()
    end
  end

  defp target_does_not_exist do
    {:error, {:validation, %{"target_id" => ["does not exist"]}}}
  end

  defp validate_audio(%Plug.Upload{path: path} = upload) when is_binary(path) do
    content_type = normalize_content_type(upload.content_type)
    read_result = File.read(path)
    _ = Plug.Upload.delete(upload)

    cond do
      not MapSet.member?(@allowed_content_types, content_type) ->
        audio_error("is not a supported audio format")

      true ->
        case read_result do
          {:ok, bytes} ->
            cond do
              byte_size(bytes) == 0 ->
                audio_error("must not be empty")

              byte_size(bytes) > @max_audio_bytes ->
                audio_error("must be 8 MB or smaller")

              true ->
                filename = normalized_filename(upload.filename, content_type)
                {:ok, %{bytes: bytes, filename: filename, content_type: content_type}}
            end

          {:error, _reason} ->
            audio_error("could not be read")
        end
    end
  end

  defp validate_audio(_other), do: audio_error("is required")

  defp audio_error(message), do: {:error, {:validation, %{"audio" => [message]}}}

  defp normalize_content_type(value) when is_binary(value) do
    value
    |> String.split(";", parts: 2)
    |> hd()
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_content_type(_value), do: ""

  defp normalized_filename(filename, content_type) when is_binary(filename) do
    trimmed = String.trim(filename)
    if trimmed == "", do: fallback_filename(content_type), else: trimmed
  end

  defp normalized_filename(_filename, content_type), do: fallback_filename(content_type)

  defp fallback_filename(content_type) do
    extension = Map.get(@extension_by_type, content_type, "webm")
    "recording.#{extension}"
  end

  defp ensure_enabled do
    if Practice.assessment_enabled?(), do: :ok, else: {:error, :assessment_unavailable}
  end

  defp check_rate_limit(user_id) do
    case RateLimiter.hit(
           {:practice_assess, user_id},
           Practice.rate_limit(),
           Practice.rate_window_ms()
         ) do
      :ok -> :ok
      {:limited, retry_after_ms} -> {:error, {:rate_limited, retry_after_ms}}
    end
  end

  ## Assessment

  defp run_assessment(conn, user, "word", target, audio) do
    result =
      Practice.assess_word(user, target, audio.bytes, audio.filename, audio.content_type, [])

    handle_assess_result(conn, user, "word", target, result)
  end

  defp run_assessment(conn, user, "sentence", target, audio) do
    result =
      Practice.assess_sentence(user, target, audio.bytes, audio.filename, audio.content_type, [])

    handle_assess_result(conn, user, "sentence", target, result)
  end

  defp handle_assess_result(conn, user, kind, target, {:ok, payload}) do
    attempt_id = Map.get(payload, :attempt_id)

    result =
      case Practice.get_attempt(user.id, attempt_id) do
        nil ->
          fallback =
            if kind == "word",
              do: Map.put(payload, :dictionary_entry_id, target.id),
              else: payload

          MobileJSON.practice_result(fallback, [])

        attempt ->
          MobileJSON.practice_result(attempt)
      end

    conn
    |> put_status(:ok)
    |> json(%{attempt_id: attempt_id, result: result})
  end

  defp handle_assess_result(conn, _user, _kind, _target, {:error, reason}) do
    map_assess_error(conn, reason)
  end

  defp map_assess_error(conn, :busy) do
    MobileJSON.error(
      conn,
      503,
      "practice_busy",
      "Practice is busy right now — please try again in a moment."
    )
  end

  defp map_assess_error(conn, :invalid_target) do
    MobileJSON.validation_error(conn, %{"target_id" => ["does not exist"]})
  end

  defp map_assess_error(conn, :invalid_user) do
    MobileJSON.unauthorized(conn, "unauthorized", "Please sign in to continue.")
  end

  defp map_assess_error(conn, {:toneperfect, :not_configured}) do
    MobileJSON.error(
      conn,
      503,
      "assessment_unavailable",
      "Speaking assessment is not configured."
    )
  end

  defp map_assess_error(conn, {:toneperfect, reason, _details}) do
    map_provider_error(conn, reason)
  end

  defp map_assess_error(conn, {:toneperfect, reason}) do
    map_provider_error(conn, reason)
  end

  defp map_assess_error(conn, _reason) do
    MobileJSON.error(
      conn,
      503,
      "practice_unavailable",
      "Practice is temporarily unavailable — please try again."
    )
  end

  defp map_provider_error(conn, reason)
       when reason in [:invalid_audio, :missing_audio, :invalid_content_type] do
    MobileJSON.error(
      conn,
      422,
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
    MobileJSON.error(
      conn,
      422,
      "invalid_reference",
      "This practice item could not be processed."
    )
  end

  defp map_provider_error(conn, reason) when reason in [:rate_limit] do
    MobileJSON.rate_limited(conn, 1000)
  end

  defp map_provider_error(conn, _reason) do
    MobileJSON.error(
      conn,
      503,
      "practice_unavailable",
      "Practice is temporarily unavailable — please try again."
    )
  end

  defp parse_positive_int(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp parse_positive_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_positive_int(_value), do: :error

  defp attempt_not_found(conn) do
    MobileJSON.error(conn, 404, "attempt_not_found", "Practice attempt not found.")
  end
end
