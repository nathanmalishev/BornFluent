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
  match and 85 for a near match. Chinese-character answers that differ only by
  exact same-tone homophones (for example 他/她, both tā) are accepted as fully
  correct because listening audio cannot distinguish them. Chinese-character
  answers with a near-homophone or other single-character slip are floored at
  85.

  Mixed Chinese-character and pinyin answers, like all-character answers with
  multiple near-homophone substitutions, are compared phonetically against the
  correct sentence: when the sound sequence is a near match (for example one
  pinyin syllable plus one near-homophone word), the score is floored at 85.
  """

  alias LanguageApp.Content.{DeepSeek, Tokenizer}
  alias LanguageApp.Practice.Pinyin

  @passing_score 80
  @non_character_max_score 90
  @near_pinyin_min_score 85
  @minor_character_typo_min_score 85
  @max_answer_graphemes 300
  @pinyin_index_key {__MODULE__, :pinyin_index}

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
    language = LanguageApp.Languages.code_or_default(opt(opts, :language) || "zh")

    with {:ok, normalized} <- normalize_answer(answer),
         pinyin <- Map.get(sentence, :pinyin) || Map.get(sentence, "pinyin") || "",
         payload <- %{
           zh_text: Map.get(sentence, :zh_text) || Map.get(sentence, "zh_text") || "",
           pinyin: pinyin,
           en_text: Map.get(sentence, :en_text) || Map.get(sentence, "en_text") || ""
         },
         {:ok, response} <-
           DeepSeek.grade_answer(payload, normalized, put_opt(opts, :language, language)),
         {:ok, score} <- validate_score(response) do
      zh_text = Map.get(sentence, :zh_text) || Map.get(sentence, "zh_text") || ""

      score =
        case language do
          "ru" ->
            apply_russian_script_score_cap(score, normalized)

          "es" ->
            apply_spanish_translation_score_cap(
              score,
              normalized,
              zh_text,
              Map.get(sentence, :en_text) || Map.get(sentence, "en_text") || ""
            )

          "fr" ->
            apply_spanish_translation_score_cap(
              score,
              normalized,
              zh_text,
              Map.get(sentence, :en_text) || Map.get(sentence, "en_text") || ""
            )

          _ ->
            score
            |> apply_exact_homophone_leniency(normalized, zh_text, pinyin)
            |> apply_pinyin_leniency(normalized, pinyin)
            |> apply_chinese_minor_typo_leniency(normalized, zh_text, pinyin)
            |> apply_phonetic_leniency(normalized, zh_text, pinyin)
            |> apply_script_score_cap(normalized)
        end

      {:ok, %{score: score, passed: score >= @passing_score}}
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, :invalid_grade}
    end
  end

  defp apply_spanish_translation_score_cap(score, answer, target_text, en_text) do
    normalized_answer = normalize_spanish_for_compare(answer)
    normalized_target = normalize_spanish_for_compare(target_text)
    normalized_english = normalize_spanish_for_compare(en_text)

    cond do
      normalized_english != "" and normalized_answer == normalized_english and
          normalized_answer != normalized_target ->
        min(score, @non_character_max_score)

      true ->
        score
    end
  end

  defp normalize_spanish_for_compare(text) when is_binary(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}+/u, "")
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  defp normalize_spanish_for_compare(_), do: ""

  defp apply_russian_script_score_cap(score, answer) do
    if Regex.match?(~r/\p{Cyrillic}/u, answer) do
      score
    else
      min(score, @non_character_max_score)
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

        near_pinyin?(expected, actual, pinyin, answer) ->
          max(score, @near_pinyin_min_score)

        true ->
          score
      end
    end
  end

  defp apply_pinyin_leniency(score, _answer, _pinyin), do: score

  defp apply_exact_homophone_leniency(score, answer, zh_text, pinyin)
       when is_binary(zh_text) and zh_text != "" do
    if Regex.match?(~r/\p{Han}/u, answer) do
      expected = han_characters(zh_text)
      actual = han_characters(answer)

      if homophone_only_differences?(expected, actual, zh_text, pinyin) do
        100
      else
        score
      end
    else
      score
    end
  end

  defp apply_exact_homophone_leniency(score, _answer, _zh_text, _pinyin), do: score

  defp homophone_only_differences?(expected_chars, actual_chars, zh_text, pinyin) do
    length(expected_chars) == length(actual_chars) and
      expected_chars != actual_chars and
      expected_chars
      |> Enum.zip(actual_chars)
      |> Enum.with_index()
      |> Enum.reject(fn {{left, right}, _index} -> left == right end)
      |> Enum.all?(fn {{_expected_char, actual_char}, index} ->
        expected_syllable = expected_syllable_pinyin(zh_text, pinyin, index, expected_chars)
        actual_syllable = character_pinyin(actual_char)

        is_binary(expected_syllable) and is_binary(actual_syllable) and
          normalize_toned_pinyin(expected_syllable) == normalize_toned_pinyin(actual_syllable)
      end)
  end

  defp normalize_toned_pinyin(syllable) when is_binary(syllable) do
    syllable
    |> Pinyin.strip_punctuation()
    |> String.replace(~r/\s+/u, "")
  end

  defp apply_chinese_minor_typo_leniency(score, answer, zh_text, pinyin)
       when is_binary(zh_text) and zh_text != "" do
    if Regex.match?(~r/\p{Han}/u, answer) do
      expected = han_characters(zh_text)
      actual = han_characters(answer)

      if length(expected) > 1 and length(actual) == length(expected) and
           single_character_diff?(expected, actual) and
           minor_phonetic_substitution?(expected, actual, zh_text, pinyin) do
        max(score, @minor_character_typo_min_score)
      else
        score
      end
    else
      score
    end
  end

  defp apply_chinese_minor_typo_leniency(score, _answer, _zh_text, _pinyin), do: score

  defp han_characters(text) do
    ~r/\p{Han}/u
    |> Regex.scan(text)
    |> List.flatten()
  end

  defp single_character_diff?(expected, actual) do
    differences =
      expected
      |> Enum.zip(actual)
      |> Enum.with_index()
      |> Enum.filter(fn {{left, right}, _index} -> left != right end)

    length(differences) == 1
  end

  defp minor_phonetic_substitution?(expected_chars, actual_chars, zh_text, pinyin) do
    changed_index =
      expected_chars
      |> Enum.zip(actual_chars)
      |> Enum.find_index(fn {left, right} -> left != right end)

    expected_syllable = expected_syllable_pinyin(zh_text, pinyin, changed_index, expected_chars)
    actual_syllable = character_pinyin(Enum.at(actual_chars, changed_index))

    with true <- changed_index != nil,
         expected when is_binary(expected) and expected != "" <- expected_syllable,
         actual when is_binary(actual) and actual != "" <- actual_syllable do
      expected = normalize_pinyin_for_compare(expected)
      actual = normalize_pinyin_for_compare(actual)
      allowed = max(1, min(2, div(max(String.length(expected), String.length(actual)), 2)))
      damerau_levenshtein(expected, actual) <= allowed
    else
      _ -> false
    end
  end

  defp expected_syllable_pinyin(zh_text, pinyin, index, expected_chars) do
    if is_binary(pinyin) and normalize_pinyin_for_compare(pinyin) != "" do
      case Pinyin.syllables_from_text_and_pinyin(zh_text, pinyin) do
        {:ok, entries} when length(entries) == length(expected_chars) ->
          entries |> Enum.at(index) |> Map.get(:citation_pinyin)

        _ ->
          character_pinyin(Enum.at(expected_chars, index))
      end
    else
      character_pinyin(Enum.at(expected_chars, index))
    end
  end

  defp character_pinyin(char) do
    case Tokenizer.tokenize(char, pinyin_index()) do
      [%{pinyin: pinyin}] when is_binary(pinyin) and pinyin != "" -> pinyin
      _ -> nil
    end
  end

  defp apply_phonetic_leniency(score, answer, zh_text, pinyin) do
    if score < @passing_score and Regex.match?(~r/\p{Han}/u, answer) do
      expected = expected_phonetic_text(zh_text, pinyin)
      actual = phonetic_text(answer)

      expected_source = if normalize_pinyin_for_compare(pinyin) != "", do: pinyin, else: expected

      cond do
        expected == "" or actual == "" ->
          score

        expected == actual ->
          max(score, @non_character_max_score)

        near_pinyin?(expected, actual, expected_source, actual) ->
          max(score, @near_pinyin_min_score)

        true ->
          score
      end
    else
      score
    end
  end

  defp expected_phonetic_text(zh_text, pinyin) do
    from_pinyin = normalize_pinyin_for_compare(to_string(pinyin))

    if from_pinyin != "" do
      from_pinyin
    else
      phonetic_text(zh_text)
    end
  end

  defp phonetic_text(text) do
    index = pinyin_index()

    text
    |> Tokenizer.tokenize(index)
    |> merge_phonetic_text(text)
    |> normalize_pinyin_for_compare()
  end

  defp merge_phonetic_text(tokens, text) do
    graphemes = String.graphemes(text)
    by_start = Map.new(tokens, &{&1.char_start, &1})
    do_merge_phonetic(graphemes, by_start, 0, [])
  end

  defp do_merge_phonetic([], _by_start, _index, acc) do
    acc |> Enum.reverse() |> Enum.join()
  end

  defp do_merge_phonetic(graphemes, by_start, index, acc) do
    case Map.get(by_start, index) do
      %{char_end: char_end, pinyin: pinyin, surface: surface} ->
        piece = if is_binary(pinyin) and pinyin != "", do: pinyin, else: surface
        consumed = max(char_end - index, 1)
        rest = Enum.drop(graphemes, consumed)
        do_merge_phonetic(rest, by_start, index + consumed, [piece | acc])

      nil ->
        [grapheme | rest] = graphemes
        do_merge_phonetic(rest, by_start, index + 1, [grapheme | acc])
    end
  end

  defp pinyin_index do
    case :persistent_term.get(@pinyin_index_key, nil) do
      index when is_map(index) ->
        index

      nil ->
        index = load_pinyin_index()
        :persistent_term.put(@pinyin_index_key, index)
        index
    end
  end

  defp load_pinyin_index do
    etf_path = Path.join([:code.priv_dir(:language_app), "data", "hsk_pinyin_index.etf"])

    case File.read(etf_path) do
      {:ok, binary} when binary != "" ->
        :erlang.binary_to_term(binary)

      _ ->
        json_path = Path.join([:code.priv_dir(:language_app), "data", "hsk_words.json"])

        with {:ok, body} <- File.read(json_path),
             {:ok, entries} when is_list(entries) <- Jason.decode(body) do
          Tokenizer.build_index(entries)
        else
          _ -> Tokenizer.build_index([])
        end
    end
  end

  defp near_pinyin?(expected, actual, expected_source, actual_source) do
    max_length = max(String.length(expected), String.length(actual))
    distance = damerau_levenshtein(expected, actual)

    distance > 0 and distance <= max(1, div(max_length, 10)) and
      covers_all_syllables?(expected_source, actual_source)
  end

  defp covers_all_syllables?(expected_pinyin, actual_text) do
    with {:ok, expected_syllables} <- Pinyin.split_syllables(to_string(expected_pinyin)) do
      expected = Enum.map(expected_syllables, &normalize_pinyin_for_compare/1)
      actual = normalize_pinyin_for_compare(to_string(actual_text))
      all_syllables_covered_in_text?(expected, actual)
    else
      _ -> false
    end
  end

  defp all_syllables_covered_in_text?(expected, actual) do
    expected = List.to_tuple(expected)
    actual = String.graphemes(actual)
    actual_length = length(actual)

    {covered?, _cache} =
      cover_syllables?(0, 0, expected, actual, actual_length, %{})

    covered?
  end

  defp cover_syllables?(index, _offset, expected, _actual, _actual_length, cache)
       when index >= tuple_size(expected),
       do: {true, cache}

  defp cover_syllables?(index, offset, expected, actual, actual_length, cache) do
    if offset >= actual_length do
      {false, cache}
    else
      key = {index, offset}

      case Map.fetch(cache, key) do
        {:ok, result} ->
          {result, cache}

        :error ->
          {result, cache} =
            try_cover_syllable(index, offset, expected, actual, actual_length, cache)

          {result, Map.put(cache, key, result)}
      end
    end
  end

  defp try_cover_syllable(index, offset, expected, actual, actual_length, cache) do
    expected_syllable = elem(expected, index)
    expected_length = String.length(expected_syllable)
    allowed = max(1, min(2, div(expected_length, 2)))
    min_length = max(1, expected_length - allowed + 1)
    max_length = min(actual_length - offset, expected_length + allowed)

    if min_length > max_length do
      {false, cache}
    else
      Enum.reduce_while(min_length..max_length, {false, cache}, fn chunk_length,
                                                                   {_found, acc_cache} ->
        chunk = actual |> Enum.slice(offset, chunk_length) |> Enum.join()

        if damerau_levenshtein(expected_syllable, chunk) <= allowed do
          case cover_syllables?(
                 index + 1,
                 offset + chunk_length,
                 expected,
                 actual,
                 actual_length,
                 acc_cache
               ) do
            {true, next_cache} -> {:halt, {true, next_cache}}
            {false, next_cache} -> {:cont, {false, next_cache}}
          end
        else
          {:cont, {false, acc_cache}}
        end
      end)
    end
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

  defp opt(opts, key) when is_list(opts), do: Keyword.get(opts, key)
  defp opt(opts, key) when is_map(opts), do: Map.get(opts, key, Map.get(opts, to_string(key)))
  defp opt(_opts, _key), do: nil

  defp put_opt(opts, key, value) when is_list(opts), do: Keyword.put(opts, key, value)
  defp put_opt(opts, key, value) when is_map(opts), do: Map.put(opts, key, value)
  defp put_opt(_opts, key, value), do: %{key => value}
end
