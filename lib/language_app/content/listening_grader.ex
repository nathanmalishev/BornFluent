defmodule LanguageApp.Content.ListeningGrader do
  @moduledoc """
  Grades free-text listening answers through `LanguageApp.Content.DeepSeek`.

  Only the correct sentence's Chinese/English/pinyin text and the learner's
  normalized answer are sent to the model. The learner answer is treated as untrusted data
  by the prompt, and the model output is validated here: it must be a JSON
  object with an integer `score` between 0 and 100. The pass/fail decision is
  always computed server-side (`score >= 80`); any model-provided pass flag or
  extra fields are ignored.

  Invalid or missing scores fail closed so a malformed model response can never
  mark an answer as passing.

  A perfect score requires Chinese characters: answers written only in pinyin
  or English are capped at 90 server-side, regardless of the model score.

  Pinyin answers that closely match the sentence's pinyin (for example one
  misspelled syllable) are also protected from overly harsh model scores with a
  server-side leniency floor: 90 for an exact tone/spacing/punctuation-insensitive
  match and 85 for a near match.
  """

  alias LanguageApp.Content.DeepSeek

  @passing_score 80
  @non_character_max_score 90
  @near_pinyin_min_score 85
  @max_answer_graphemes 300

  @type result :: %{score: 0..100, passed: boolean()}

  @doc "Score at or above which an answer passes."
  @spec passing_score() :: pos_integer()
  def passing_score, do: @passing_score

  @doc "Maximum score for an answer without Chinese characters."
  @spec non_character_max_score() :: pos_integer()
  def non_character_max_score, do: @non_character_max_score

  @doc "Maximum accepted learner answer length in graphemes."
  @spec max_answer_graphemes() :: pos_integer()
  def max_answer_graphemes, do: @max_answer_graphemes

  @doc """
  Normalizes and validates a learner answer.

  Trims surrounding whitespace, collapses control characters to spaces, and
  rejects blank or overlong answers.
  """
  @spec normalize_answer(term()) :: {:ok, String.t()} | {:error, :invalid_answer}
  def normalize_answer(answer) when is_binary(answer) do
    normalized =
      answer
      |> String.replace(~r/[\p{Cc}]+/u, " ")
      |> String.trim()

    cond do
      normalized == "" -> {:error, :invalid_answer}
      String.length(normalized) > @max_answer_graphemes -> {:error, :invalid_answer}
      true -> {:ok, normalized}
    end
  end

  def normalize_answer(_answer), do: {:error, :invalid_answer}

  @doc """
  Grades `answer` against `sentence` (`%{zh_text: ..., en_text: ..., pinyin: ...}`).

  Returns `{:ok, %{score: score, passed: score >= 80}}` or an error tuple.
  """
  @spec grade(map(), term(), keyword() | map()) :: {:ok, result()} | {:error, term()}
  def grade(sentence, answer, opts \\ []) when is_map(sentence) do
    with {:ok, normalized} <- normalize_answer(answer),
         pinyin <- Map.get(sentence, :pinyin) || Map.get(sentence, "pinyin") || "",
         payload <- %{
           zh_text: Map.get(sentence, :zh_text) || Map.get(sentence, "zh_text") || "",
           pinyin: pinyin,
           en_text: Map.get(sentence, :en_text) || Map.get(sentence, "en_text") || ""
         },
         {:ok, response} <- DeepSeek.grade_answer(payload, normalized, opts),
         {:ok, score} <- validate_score(response) do
      score =
        score
        |> apply_pinyin_leniency(normalized, pinyin)
        |> apply_script_score_cap(normalized)

      {:ok, %{score: score, passed: score >= @passing_score}}
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, :invalid_grade}
    end
  end

  defp apply_pinyin_leniency(score, answer, pinyin) when is_binary(pinyin) and pinyin != "" do
    if Regex.match?(~r/\p{Han}/u, answer) do
      score
    else
      expected = normalize_pinyin_for_compare(pinyin)
      actual = normalize_pinyin_for_compare(answer)

      cond do
        expected == "" or actual == "" ->
          score

        expected == actual ->
          max(score, @non_character_max_score)

        near_pinyin?(expected, actual) ->
          max(score, @near_pinyin_min_score)

        true ->
          score
      end
    end
  end

  defp apply_pinyin_leniency(score, _answer, _pinyin), do: score

  defp near_pinyin?(expected, actual) do
    max_length = max(String.length(expected), String.length(actual))
    distance = damerau_levenshtein(expected, actual)

    distance > 0 and distance <= max(1, div(max_length, 10))
  end

  defp normalize_pinyin_for_compare(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\p{L}]/u, "")
    |> String.downcase()
  end

  defp damerau_levenshtein(a, b) do
    a = String.graphemes(a)
    b = String.graphemes(b)
    m = length(a)
    n = length(b)

    initial =
      Map.new(0..m, fn i -> {{i, 0}, i} end)
      |> then(fn d -> Enum.reduce(0..n, d, fn j, acc -> Map.put(acc, {0, j}, j) end) end)

    d =
      Enum.reduce(Enum.with_index(a, 1), initial, fn {ca, i}, acc ->
        Enum.reduce(Enum.with_index(b, 1), acc, fn {cb, j}, row_acc ->
          cost = if ca == cb, do: 0, else: 1

          value =
            min(
              min(Map.get(row_acc, {i - 1, j}) + 1, Map.get(row_acc, {i, j - 1}) + 1),
              Map.get(row_acc, {i - 1, j - 1}) + cost
            )

          value =
            if i > 1 and j > 1 and ca == Enum.at(b, j - 2) and Enum.at(a, i - 2) == cb do
              min(value, Map.get(row_acc, {i - 2, j - 2}) + cost)
            else
              value
            end

          Map.put(row_acc, {i, j}, value)
        end)
      end)

    Map.get(d, {m, n})
  end

  defp apply_script_score_cap(score, answer) do
    if Regex.match?(~r/\p{Han}/u, answer) do
      score
    else
      min(score, @non_character_max_score)
    end
  end

  defp validate_score(%{"score" => score}) when is_integer(score) and score in 0..100 do
    {:ok, score}
  end

  defp validate_score(_response), do: {:error, :invalid_grade}
end
