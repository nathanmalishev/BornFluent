defmodule LanguageApp.MobileAPI.WordListValidation do
  @moduledoc """
  Word-list validation helper for the mobile custom-story wizard.

  Builds on `CustomStories.word_list_breakdown/1` (which drops non-Han text)
  and additionally reports non-Han tokens split from the raw input as
  `unrecognized`, returns recognized words with their HSK levels, and produces
  the non-blocking `hsk_level_hint` shape.
  """

  alias LanguageApp.CustomStories
  alias LanguageApp.CustomStories.WordPool

  @han_only ~r/^\p{Han}+$/u
  @cyrillic_only ~r/^[\p{Cyrillic}Ёё]+(?:[ -][\p{Cyrillic}Ёё]+)*$/u

  @doc """
  Validates `params` (with `text` / `word_list_text` / `word_list` / `wordList`
  and optional selected level aliases) and returns the response map.
  """
  def validate(params, opts \\ []) when is_map(params) do
    language = LanguageApp.Languages.code_or_default(Keyword.get(opts, :language, "zh"))
    input = extract_input(params)
    selected = extract_selected(params, language)

    if blank_input?(input) do
      %{recognized: [], unrecognized: [], hsk_level_hint: nil}
    else
      breakdown = CustomStories.word_list_breakdown(input, language: language)
      recognized = breakdown.recognized

      non_target_unrecognized = non_target_tokens(input, language)

      unrecognized =
        (breakdown.unrecognized ++ non_target_unrecognized)
        |> Enum.reject(&(&1 in recognized))
        |> Enum.uniq()

      levels = WordPool.levels_by_word(recognized, language: language)

      words =
        Enum.map(recognized, fn word ->
          %{word: word, level: Map.get(levels, word)}
        end)

      suggested =
        words
        |> Enum.map(& &1.level)
        |> Enum.filter(&is_integer/1)
        |> Enum.max(fn -> nil end)

      %{
        recognized: recognized,
        unrecognized: unrecognized,
        hsk_level_hint: hint(words, suggested, selected)
      }
    end
  end

  defp hint(words, suggested, selected_level) do
    base = %{suggested: suggested, words: words}

    if is_integer(selected_level) do
      above_words =
        words
        |> Enum.filter(fn %{level: level} -> is_integer(level) and level > selected_level end)
        |> Enum.map(& &1.word)

      base
      |> Map.put(:selected_level, selected_level)
      |> Map.put(:suggested_level, suggested)
      |> Map.put(:above_words, above_words)
      |> Map.put(:above_count, length(above_words))
    else
      base
    end
  end

  defp extract_input(params) do
    Enum.find_value(
      ["text", "word_list_text", "word_list", "wordList"],
      fn key ->
        case Map.fetch(params, key) do
          {:ok, value} when is_binary(value) or is_list(value) -> value
          _ -> nil
        end
      end
    ) || ""
  end

  defp extract_selected(params, language) do
    max_level = LanguageApp.Languages.max_level(language)

    value =
      Enum.find_value(
        ["selected_level", "selectedLevel", "hsk_level", "hskLevel", "level"],
        fn key ->
          case Map.fetch(params, key) do
            {:ok, value} when not is_nil(value) -> value
            _ -> nil
          end
        end
      )

    case value do
      int when is_integer(int) and int >= 1 and int <= max_level ->
        int

      binary when is_binary(binary) ->
        case Integer.parse(String.trim(binary)) do
          {int, ""} when int >= 1 and int <= max_level -> int
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp blank_input?(input) when is_binary(input), do: String.trim(input) == ""

  defp blank_input?(input) when is_list(input) do
    input
    |> Enum.filter(&is_binary/1)
    |> Enum.all?(&(String.trim(&1) == ""))
  end

  defp blank_input?(_), do: true

  defp non_target_tokens(input, language) when is_binary(input) do
    regex = if language == "ru", do: @cyrillic_only, else: @han_only

    input
    |> String.split(~r/[\s,，、;；!?！？.。:：()（）\[\]【】"'\x{201c}\x{201d}]+/u, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reject(&Regex.match?(regex, &1))
    |> Enum.uniq()
  end

  defp non_target_tokens(input, language) when is_list(input) do
    input
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(&non_target_tokens(&1, language))
    |> Enum.uniq()
  end

  defp non_target_tokens(_, _language), do: []
end
