defmodule LanguageAppWeb.Mobile.ListeningController do
  @moduledoc """
  Bearer-authenticated listening game endpoints: grading a mobile sentence ID
  answer and returning the user's missed counts + focus sentence IDs.

  Grading is official-content only (published, non-custom story), validates
  the normalized answer, shares the `{:listening_grade, user_id}` 30/5-minute
  rate-limit bucket with the web LiveView, persists passes/misses via
  `Library.ListeningMisses.record_result/4` + `ListeningHistory.record_seen/2`,
  and maps all provider failures to a generic 503 `grader_unavailable` envelope.
  """
  use LanguageAppWeb, :controller

  import Ecto.Query

  alias LanguageApp.Content.ListeningGrader
  alias LanguageApp.Languages
  alias LanguageApp.Library.{Chapter, ListeningHistory, ListeningMisses, Sentence, Story}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.RateLimiter
  alias LanguageApp.Repo
  alias LanguageAppWeb.Mobile.Params
  alias LanguageAppWeb.MobileJSON

  @rate_limit 30
  @rate_window_ms 300_000
  @generic_grade_error "We couldn't check your answer right now. Please try again."

  def grade(conn, params) when is_map(params) do
    user = conn.assigns.current_user

    with {:ok, mobile_sentence_id} <- parse_sentence_id(params["sentence_id"]),
         {:ok, sentence} <- fetch_official_sentence(mobile_sentence_id),
         :ok <- ensure_sentence_text(sentence),
         {:ok, normalized_answer} <- validate_answer(params["answer"]),
         :ok <- check_rate_limit(user.id) do
      do_grade(conn, user, sentence, normalized_answer)
    else
      {:error, {:validation, fields}} ->
        MobileJSON.validation_error(conn, fields)

      {:error, :not_found} ->
        MobileJSON.not_found(conn, "Sentence not found.")

      {:error, {:rate_limited, retry_after_ms}} ->
        MobileJSON.rate_limited(conn, retry_after_ms)
    end
  end

  def grade(conn, _params) do
    MobileJSON.validation_error(conn, %{"sentence_id" => ["must be a valid sentence id"]})
  end

  def misses(conn, _params) do
    user = conn.assigns.current_user
    language = ContentIds.current_language()

    missed_counts =
      user.id
      |> ListeningMisses.missed_counts(language: language)
      |> then(fn counts ->
        Map.new(Languages.levels(language), fn level ->
          {Integer.to_string(level), Map.get(counts, level, 0)}
        end)
      end)

    focus_sentence_ids =
      Languages.levels(language)
      |> Enum.flat_map(fn level ->
        ListeningMisses.list_focus_sentence_ids(user.id, level, 10,
          seed_only: true,
          language: language
        )
      end)
      |> Enum.map(&ContentIds.seed_sentence_mobile_id_by_db_id/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    conn
    |> put_status(:ok)
    |> json(%{
      missed_counts: missed_counts,
      focus_sentence_ids: focus_sentence_ids
    })
  end

  defp do_grade(conn, user, sentence, normalized_answer) do
    payload = %{
      zh_text: sentence.zh_text,
      pinyin: sentence.pinyin,
      en_text: sentence.en_text
    }

    case ListeningGrader.grade(payload, normalized_answer,
           receive_timeout: 30_000,
           max_retries: 1,
           language: ContentIds.current_language()
         ) do
      {:ok, %{score: score, passed: passed}} ->
        case ListeningMisses.record_result(user.id, sentence.id, score,
               passing_score: ListeningGrader.passing_score()
             ) do
          {:ok, _result} ->
            _ = ListeningHistory.record_seen(user.id, sentence.id)

            conn
            |> put_status(:ok)
            |> json(%{score: score, passed: passed})

          {:error, _reason} ->
            MobileJSON.error(
              conn,
              503,
              "listening_unavailable",
              "We couldn't save your listening progress right now. Please try again."
            )
        end

      {:error, :invalid_answer} ->
        MobileJSON.validation_error(conn, %{"answer" => ["is invalid"]})

      {:error, _reason} ->
        MobileJSON.error(conn, 503, "grader_unavailable", @generic_grade_error)
    end
  end

  defp parse_sentence_id(value) do
    case Params.parse_positive_int(value) do
      {:ok, parsed} -> {:ok, parsed}
      :error -> {:error, {:validation, %{"sentence_id" => ["must be a valid sentence id"]}}}
    end
  end

  defp fetch_official_sentence(mobile_sentence_id) do
    with {:ok, %Sentence{} = sentence} <-
           ContentIds.mobile_sentence_to_db_sentence(mobile_sentence_id),
         %{status: "published", source: source, language_code: story_language} <-
           Repo.one(
             from s in Story,
               join: c in Chapter,
               on: c.story_id == s.id,
               where: c.id == ^sentence.chapter_id,
               select: %{status: s.status, source: s.source, language_code: s.language_code}
           ),
         true <- source != "custom",
         true <- story_language == ContentIds.current_language() do
      {:ok, sentence}
    else
      _ -> {:error, :not_found}
    end
  end

  defp ensure_sentence_text(%Sentence{zh_text: zh_text}) do
    if is_binary(zh_text) and String.trim(zh_text) != "" do
      :ok
    else
      {:error, {:validation, %{"sentence_id" => ["sentence does not have text"]}}}
    end
  end

  defp validate_answer(answer) do
    case ListeningGrader.normalize_answer(answer) do
      {:ok, normalized} ->
        {:ok, normalized}

      {:error, :invalid_answer} ->
        {:error, {:validation, %{"answer" => [answer_error_message(answer)]}}}
    end
  end

  defp answer_error_message(answer) when is_binary(answer) do
    cond do
      String.trim(answer) == "" ->
        "can't be blank"

      String.length(answer) > ListeningGrader.max_answer_graphemes() ->
        "must be 300 characters or fewer"

      true ->
        "is invalid"
    end
  end

  defp answer_error_message(_answer), do: "is invalid"

  defp check_rate_limit(user_id) do
    case RateLimiter.hit({:listening_grade, user_id}, @rate_limit, @rate_window_ms) do
      :ok -> :ok
      {:limited, retry_after_ms} -> {:error, {:rate_limited, retry_after_ms}}
    end
  end
end
