defmodule LanguageApp.Numbers do
  @moduledoc """
  Number utilities for the listening-game number modes.

  Supports Mandarin Chinese (`zh`, default), Spanish (`es`), and French
  (`fr`).

  For Chinese it handles number→Chinese reading conversion (standard,
  colloquial `两`/shorthand, and digit-by-digit forms), learner answer
  parsing/matching (digits, Chinese characters, tone-less pinyin),
  deterministic number-round generation, and deterministic sequence/hit-window
  validation for the Spot Your Number game. Spanish and French use their
  respective number words, accept digits or accent/punctuation-insensitive
  words, and keep the same round/sequence data contract.
  """

  alias LanguageApp.Languages
  alias LanguageApp.Numbers.French, as: FrenchNumbers
  alias LanguageApp.Numbers.Spanish, as: SpanishNumbers

  @levels [:easy, :medium, :hard]
  @digits %{
    0 => "零",
    1 => "一",
    2 => "二",
    3 => "三",
    4 => "四",
    5 => "五",
    6 => "六",
    7 => "七",
    8 => "八",
    9 => "九"
  }
  @digit_values %{
    "零" => 0,
    "〇" => 0,
    "一" => 1,
    "二" => 2,
    "两" => 2,
    "三" => 3,
    "四" => 4,
    "五" => 5,
    "六" => 6,
    "七" => 7,
    "八" => 8,
    "九" => 9
  }
  @units %{"十" => 10, "百" => 100, "千" => 1000, "万" => 10_000}
  @pinyin %{
    "零" => "líng",
    "〇" => "líng",
    "一" => "yī",
    "二" => "èr",
    "两" => "liǎng",
    "三" => "sān",
    "四" => "sì",
    "五" => "wǔ",
    "六" => "liù",
    "七" => "qī",
    "八" => "bā",
    "九" => "jiǔ",
    "十" => "shí",
    "百" => "bǎi",
    "千" => "qiān",
    "万" => "wàn"
  }
  @hit_window_ms 3_000

  @type level :: :easy | :medium | :hard

  @doc "Available number difficulty levels."
  @spec levels() :: [level()]
  def levels, do: @levels

  @doc "Normalizes a level atom/string to `:easy`, `:medium`, or `:hard`."
  @spec normalize_level(term()) :: level()
  def normalize_level(level) when level in @levels, do: level

  def normalize_level(level) when is_binary(level) do
    trimmed = String.trim(level)

    cond do
      trimmed in ["easy", "1"] -> :easy
      trimmed in ["medium", "2"] -> :medium
      trimmed in ["hard", "3"] -> :hard
      true -> :easy
    end
  end

  def normalize_level(_level), do: :easy

  @doc "Human-facing range label for a level."
  @spec level_label(level()) :: String.t()
  def level_label(:easy), do: "1–99"
  def level_label(:medium), do: "100–999"
  def level_label(:hard), do: "1,000–99,999"

  @doc """
  Deterministic pre-generated number catalog for a level.

  Easy covers 1–99; Medium is a 120-number sample of 100–999; Hard is a
  150-number sample of 1,000–99,999. Only catalog values are selected by the
  games so every spoken number can be pre-generated with Azure TTS.
  """
  @spec catalog(level()) :: [pos_integer()]
  def catalog(:easy), do: Enum.to_list(1..99)
  def catalog(:medium), do: sample_range(100..999, 120, 101)

  def catalog(:hard),
    do: sample_range(1000..9999, 100, 202) ++ sample_range(10_000..99_999, 50, 303)

  @doc "All spoken texts the games can play for `number`."
  @spec spoken_texts(integer(), String.t()) :: [String.t()]
  def spoken_texts(number, language \\ "zh") when is_integer(number) and number >= 0 do
    case normalize_language(language) do
      "es" ->
        SpanishNumbers.variants(number)

      "fr" ->
        FrenchNumbers.variants(number)

      _ ->
        [
          to_chinese(number),
          colloquial(number),
          if(number >= 100, do: digit_by_digit(number), else: to_chinese(number))
        ]
        |> Enum.uniq()
    end
  end

  @doc "All distinct spoken texts that need pre-generated audio for all levels."
  @spec pregen_texts(String.t()) :: [String.t()]
  def pregen_texts(language \\ "zh") do
    language = normalize_language(language)

    @levels
    |> Enum.flat_map(fn level ->
      level |> catalog() |> Enum.flat_map(&spoken_texts(&1, language))
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "A pre-generated catalog value for a level used by audio generation."
  @spec catalog_value(level(), non_neg_integer()) :: integer()
  def catalog_value(level, index), do: level |> catalog() |> Enum.at(index, 0)

  @doc "Converts a non-negative integer up to 99,999 to standard Chinese characters."
  @spec to_chinese(non_neg_integer()) :: String.t()
  def to_chinese(0), do: "零"

  def to_chinese(number) when is_integer(number) and number > 0 and number < 10_000 do
    chinese_under_10000(number)
  end

  def to_chinese(number) when is_integer(number) and number >= 10_000 and number < 100_000 do
    high = div(number, 10_000)
    low = rem(number, 10_000)

    cond do
      low == 0 -> chinese_under_10000(high) <> "万"
      low < 1000 -> chinese_under_10000(high) <> "万零" <> chinese_under_10000(low)
      true -> chinese_under_10000(high) <> "万" <> chinese_under_10000(low)
    end
  end

  @doc "Returns the digit-by-digit Chinese reading (e.g. 105 -> 一零五)."
  @spec digit_by_digit(non_neg_integer()) :: String.t()
  def digit_by_digit(number) when is_integer(number) and number >= 0 do
    number
    |> Integer.to_string()
    |> String.graphemes()
    |> Enum.map_join(fn digit -> Map.fetch!(@digits, String.to_integer(digit)) end)
  end

  @doc "Colloquial reading using 两 and common trailing shorthand where valid."
  @spec colloquial(non_neg_integer()) :: String.t()
  def colloquial(number) when is_integer(number) and number >= 0 do
    standard = to_chinese(number)

    with_liang =
      standard
      |> String.replace_prefix("二百", "两百")
      |> String.replace_prefix("二千", "两千")
      |> String.replace_prefix("二万", "两万")
      |> String.replace("二万", "两万")

    shorten_trailing(with_liang, number)
  end

  @doc "All distinct readings accepted for `number` in the given language."
  @spec variants(non_neg_integer(), String.t()) :: [String.t()]
  def variants(number, language \\ "zh") when is_integer(number) and number >= 0 do
    case normalize_language(language) do
      "es" ->
        SpanishNumbers.variants(number)

      "fr" ->
        FrenchNumbers.variants(number)

      _ ->
        [
          to_chinese(number),
          colloquial(number),
          digit_by_digit(number)
        ]
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()
    end
  end

  @doc "Converts a non-negative integer to words for the given language."
  @spec to_words(non_neg_integer(), String.t()) :: String.t()
  def to_words(number, language \\ "zh") when is_integer(number) and number >= 0 do
    case normalize_language(language) do
      "es" -> SpanishNumbers.to_words(number)
      "fr" -> FrenchNumbers.to_words(number)
      _ -> to_chinese(number)
    end
  end

  @doc "Converts 0..99,999 to standard Spanish number words."
  @spec to_spanish(non_neg_integer()) :: String.t()
  def to_spanish(number) when is_integer(number) and number >= 0 do
    SpanishNumbers.to_words(number)
  end

  @doc "Converts 0..99,999 to standard French number words."
  @spec to_french(non_neg_integer()) :: String.t()
  def to_french(number) when is_integer(number) and number >= 0 do
    FrenchNumbers.to_words(number)
  end

  @doc "Converts a Chinese number reading into spaces-separated pinyin."
  @spec to_pinyin(String.t()) :: String.t()
  def to_pinyin(chinese_text) when is_binary(chinese_text) do
    chinese_text
    |> String.graphemes()
    |> Enum.map_join(" ", fn grapheme -> Map.get(@pinyin, grapheme, grapheme) end)
  end

  @doc "All pinyin readings for the variants of `number`."
  @spec pinyin_variants(non_neg_integer()) :: [String.t()]
  def pinyin_variants(number) when is_integer(number) do
    number
    |> variants()
    |> Enum.map(&to_pinyin/1)
  end

  @doc """
  Parses a learner answer into an integer when possible.

  Accepts ASCII/full-width digits and Chinese numerals (including `两` and
  digit-by-digit sequences like `一零五`). Returns nil for unparseable input.
  Pinyin matching is handled separately by `matches?/2`.
  """
  @spec parse_answer(String.t() | term(), String.t()) :: integer() | nil
  def parse_answer(answer, language \\ "zh")

  def parse_answer(answer, language) when is_binary(answer) do
    case normalize_language(language) do
      "es" ->
        SpanishNumbers.parse_answer(answer)

      "fr" ->
        FrenchNumbers.parse_answer(answer)

      _ ->
        parse_answer_zh(answer)
    end
  end

  def parse_answer(_answer, _language), do: nil

  defp parse_answer_zh(answer) do
    cleaned =
      answer
      |> String.trim()
      |> String.replace(~r/[,\s。.、，!?！？]/u, "")

    cond do
      cleaned == "" ->
        nil

      Regex.match?(~r/^\d+$/, cleaned) ->
        String.to_integer(cleaned)

      Regex.match?(~r/^[\p{Han}]+$/u, cleaned) ->
        parse_chinese(cleaned)

      true ->
        nil
    end
  end

  @doc """
  True when `answer` matches `number` as digits, Chinese characters, or
  tone-insensitive pinyin.
  """
  @spec matches?(integer(), String.t() | term(), String.t()) :: boolean()
  def matches?(number, answer, language \\ "zh") when is_integer(number) do
    case normalize_language(language) do
      "es" ->
        SpanishNumbers.matches?(number, answer)

      "fr" ->
        FrenchNumbers.matches?(number, answer)

      _ ->
        matches_zh?(number, answer)
    end
  end

  defp matches_zh?(number, answer) do
    if is_binary(answer) do
      cleaned_chinese = normalize_text(answer)

      parsed = parse_answer_zh(answer)

      parsed == number or
        cleaned_chinese in Enum.map(variants(number), &normalize_text/1) or
        normalize_pinyin(answer) in Enum.map(pinyin_variants(number), &normalize_pinyin/1)
    else
      false
    end
  end

  @doc """
  Generates a deterministic list of `limit` number rounds for a difficulty and
  seed. Each round has a spoken Chinese variant and all accepted variants.
  """
  @spec list_rounds(level(), integer(), pos_integer(), String.t()) :: [map()]
  def list_rounds(level, seed, limit \\ 10, language \\ "zh")
      when limit > 0 do
    level = normalize_level(level)
    seed = normalize_seed(seed)
    language = normalize_language(language)
    rng = seed_rng(seed)

    {rounds, _rng} =
      Enum.reduce_while(1..limit, {[], rng}, fn index, {acc, rng} ->
        case pick_unique_number(level, rng, MapSet.new(Enum.map(acc, & &1.value))) do
          {:ok, number, rng} ->
            round = build_round(number, seed, index - 1, language)
            {:cont, {[round | acc], rng}}

          :error ->
            {:halt, {acc, rng}}
        end
      end)

    Enum.reverse(rounds)
  end

  @doc "Builds the round metadata for an explicit number value."
  @spec build_round(integer(), integer(), non_neg_integer(), String.t()) :: map()
  def build_round(number, seed, index, language \\ "zh")
      when is_integer(number) and number >= 0 and is_integer(index) and index >= 0 do
    seed = normalize_seed(seed)
    language = normalize_language(language)

    case language do
      latin when latin in ["es", "fr"] ->
        words = latin_to_words(number, latin)

        %{
          id: "#{index}-#{number}",
          index: index,
          value: number,
          chinese: words,
          zh_text: words,
          pinyin: "",
          variants: [words],
          pinyin_variants: []
        }

      _ ->
        reading_variants = variants(number)
        spoken = pick_spoken_variant(number, reading_variants, seed, index + 1)

        %{
          id: "#{index}-#{number}",
          index: index,
          value: number,
          chinese: to_chinese(number),
          zh_text: spoken,
          pinyin: to_pinyin(spoken),
          variants: reading_variants,
          pinyin_variants: Enum.map(reading_variants, &to_pinyin/1)
        }
    end
  end

  @doc """
  Generates a deterministic Spot Your Number sequence.

  Options: `:total` (4..12), `:target_count` (1..2), `:min_gap_ms` (800),
  `:max_gap_ms` (2000).
  """
  @spec spot_round(level(), integer(), keyword()) :: map()
  def spot_round(level, seed, opts \\ []) do
    level = normalize_level(level)
    seed = normalize_seed(seed)
    language = opts |> Keyword.get(:language, "zh") |> normalize_language()
    rng = seed_rng(seed)

    total = opts |> Keyword.get(:total) |> normalize_total()
    target_count = opts |> Keyword.get(:target_count, 1) |> normalize_target_count(total)
    min_gap = Keyword.get(opts, :min_gap_ms, 800)
    max_gap = Keyword.get(opts, :max_gap_ms, 2000)

    {target, rng} = random_number(level, rng)

    {distractors, rng} =
      Enum.reduce_while(1..max(total - target_count, 0), {[], rng}, fn _i, {acc, rng} ->
        {number, rng} = random_distractor(level, target, rng, MapSet.new(acc))
        {:cont, {[number | acc], rng}}
      end)

    distractors = Enum.reverse(distractors)
    target_positions = MapSet.new(pick_positions(total, target_count, seed))

    {items, _remaining, _cursor, _rng} =
      Enum.reduce(0..(total - 1), {[], distractors, 0, rng}, fn index,
                                                                {acc, remaining, cursor, rng} ->
        {number, remaining} =
          if MapSet.member?(target_positions, index) do
            {target, remaining}
          else
            [head | tail] = remaining
            {head, tail}
          end

        reading_variants = variants(number, language)
        spoken = pick_spoken_variant(number, reading_variants, seed, index + 1, language)
        duration_ms = estimate_duration_ms(spoken, language)
        {gap, rng} = random_gap(min_gap, max_gap, rng)

        item = %{
          index: index,
          number: number,
          zh_text: spoken,
          pinyin: item_pinyin(spoken, language),
          variants: reading_variants,
          target?: number == target,
          duration_ms: duration_ms,
          gap_ms: gap,
          start_ms: cursor,
          end_ms: cursor + duration_ms,
          hit_deadline_ms: cursor + hit_window_ms(duration_ms)
        }

        {[item | acc], remaining, cursor + duration_ms + gap, rng}
      end)

    items = Enum.reverse(items)

    %{
      id: "#{level}-#{seed}",
      level: level,
      seed: seed,
      target: target,
      target_chinese: target_chinese(target, language),
      target_pinyin: target_pinyin(target, language),
      total: total,
      items: items,
      total_duration_ms: (List.last(items) && List.last(items).hit_deadline_ms) || 0
    }
  end

  @doc """
  Judges a Spot Your Number tap. `payload` has `clip_index` (0-based item
  index) and `offset_ms` (elapsed ms in that clip, defaults to 0).
  """
  @spec judge_spot(map(), map()) :: :correct | :wrong_number | :too_slow | :invalid_tap
  def judge_spot(%{items: items} = _sequence, payload) when is_map(payload) do
    with {:ok, index} <-
           parse_int(Map.get(payload, "clip_index") || Map.get(payload, :clip_index)),
         {:ok, offset} <-
           parse_int(Map.get(payload, "offset_ms") || Map.get(payload, :offset_ms) || 0),
         %{} = item <- Enum.at(items, index) do
      cond do
        offset < 0 ->
          :invalid_tap

        not item.target? ->
          :wrong_number

        offset <= hit_window_ms(item.duration_ms) ->
          :correct

        true ->
          :too_slow
      end
    else
      _ -> :invalid_tap
    end
  end

  def judge_spot(_sequence, _payload), do: :invalid_tap

  ## Internal

  defp chinese_under_10000(number) when number < 20 and number >= 10 do
    tens = div(number, 10)
    ones = rem(number, 10)

    prefix = if tens == 1, do: "十", else: Map.fetch!(@digits, tens) <> "十"
    if ones == 0, do: prefix, else: prefix <> Map.fetch!(@digits, ones)
  end

  defp chinese_under_10000(number) do
    digits = [
      {div(number, 1000), "千"},
      {div(rem(number, 1000), 100), "百"},
      {div(rem(number, 100), 10), "十"},
      {rem(number, 10), ""}
    ]

    {parts, _started?, _zero_pending?} =
      Enum.reduce(digits, {[], false, false}, fn {digit, unit}, {acc, started?, zero?} ->
        cond do
          digit == 0 ->
            if started? do
              {acc, started?, true}
            else
              {acc, false, false}
            end

          true ->
            prefix = if zero? and started?, do: ["零"], else: []
            word = Map.fetch!(@digits, digit) <> unit
            {acc ++ prefix ++ [word], true, false}
        end
      end)

    Enum.join(parts)
  end

  defp shorten_trailing(text, number) when number >= 1000 do
    cond do
      # 1200 -> 一千二, 1500 -> 一千五
      number < 10_000 and rem(number, 100) == 0 and rem(number, 1000) >= 100 ->
        digit = Map.fetch!(@digits, div(rem(number, 1000), 100))

        base =
          String.replace_suffix(text, Map.fetch!(@digits, div(rem(number, 1000), 100)) <> "百", "")

        if base != text and base != "", do: base <> digit, else: text

      # 12000 -> 一万二, 15000 -> 一万五
      number >= 10_000 and rem(number, 1000) == 0 and rem(number, 10_000) >= 1000 ->
        digit = div(rem(number, 10_000), 1000)
        suffix = Map.fetch!(@digits, digit) <> "千"
        base = String.replace_suffix(text, suffix, "")
        if base != text and base != "", do: base <> Map.fetch!(@digits, digit), else: text

      true ->
        text
    end
  end

  defp shorten_trailing(text, _number), do: text

  defp parse_chinese(text) do
    chars = String.graphemes(text)

    cond do
      not Enum.any?(chars, &Map.has_key?(@units, &1)) ->
        if Enum.all?(chars, &Map.has_key?(@digit_values, &1)) do
          chars
          |> Enum.map(&Map.fetch!(@digit_values, &1))
          |> Enum.join()
          |> String.to_integer()
        else
          nil
        end

      Enum.all?(chars, &(Map.has_key?(@digit_values, &1) or Map.has_key?(@units, &1))) ->
        parse_chinese_with_units(chars)

      true ->
        nil
    end
  end

  defp parse_chinese_with_units(chars) do
    if shorthand_reading?(chars) do
      {prefix, [last_digit]} = Enum.split(chars, -1)
      digit = Map.fetch!(@digit_values, last_digit)
      last_unit = prefix |> Enum.reverse() |> Enum.find(&Map.has_key?(@units, &1))

      parse_chinese_with_units_normal(prefix) + digit * next_lower_unit(last_unit)
    else
      parse_chinese_with_units_normal(chars)
    end
  end

  defp shorthand_reading?(chars) do
    length(chars) >= 3 and
      not Enum.any?(chars, &(&1 in ["零", "〇"])) and
      Map.has_key?(@digit_values, List.last(chars)) and
      Map.has_key?(@units, Enum.at(chars, -2))
  end

  defp next_lower_unit("万"), do: 1000
  defp next_lower_unit("千"), do: 100
  defp next_lower_unit("百"), do: 10
  defp next_lower_unit(_unit), do: 1

  defp parse_chinese_with_units_normal(chars) do
    {total, section, number} =
      Enum.reduce(chars, {0, 0, 0}, fn char, {total, section, number} ->
        cond do
          Map.has_key?(@digit_values, char) ->
            {total, section, Map.fetch!(@digit_values, char)}

          char == "万" ->
            section = section + number

            if section == 0 do
              {total, section, 0}
            else
              {total + section * 10_000, 0, 0}
            end

          Map.has_key?(@units, char) ->
            unit = Map.fetch!(@units, char)
            multiplier = if number == 0, do: 1, else: number
            {total, section + multiplier * unit, 0}

          true ->
            {total, section, number}
        end
      end)

    total + section + number
  end

  defp pick_unique_number(level, rng, used) do
    do_pick_unique_number(level, rng, used, 0)
  end

  defp do_pick_unique_number(_level, _rng, _used, tries) when tries > 200, do: :error

  defp do_pick_unique_number(level, rng, used, tries) do
    {number, rng} = random_number(level, rng)

    if MapSet.member?(used, number) do
      do_pick_unique_number(level, rng, used, tries + 1)
    else
      {:ok, number, rng}
    end
  end

  defp random_number(level, rng) do
    values = catalog(level)
    {value, rng} = random_in_range(0, length(values) - 1, rng)
    {Enum.at(values, value), rng}
  end

  defp random_distractor(level, target, rng, used) do
    do_random_distractor(level, target, rng, used, 0)
  end

  defp do_random_distractor(_level, target, rng, _used, tries) when tries > 200 do
    fallback = target + 1
    {fallback, rng}
  end

  defp do_random_distractor(level, target, rng, used, tries) do
    {number, rng} = random_number(level, rng)

    if number == target or MapSet.member?(used, number) do
      do_random_distractor(level, target, rng, used, tries + 1)
    else
      {number, rng}
    end
  end

  defp random_in_range(min, max, rng) do
    {value, rng} = :rand.uniform_s(max - min + 1, rng)
    {min + value - 1, rng}
  end

  defp sample_range(range, count, salt) do
    range
    |> Enum.to_list()
    |> Enum.sort_by(fn value -> {:erlang.phash2({salt, value}), value} end)
    |> Enum.take(count)
    |> Enum.sort()
  end

  defp random_gap(min_gap, max_gap, rng) do
    max_gap = max(max_gap, min_gap)
    random_in_range(min_gap, max_gap, rng)
  end

  defp pick_spoken_variant(number, reading_variants, seed, index, language \\ "zh") do
    case language do
      latin when latin in ["es", "fr"] ->
        latin_to_words(number, latin)

      _ ->
        kind =
          case rem(:erlang.phash2({seed, index}), 3) do
            0 -> to_chinese(number)
            1 -> colloquial(number)
            2 -> if(number >= 100, do: digit_by_digit(number), else: to_chinese(number))
          end

        if kind in reading_variants, do: kind, else: hd(reading_variants)
    end
  end

  defp item_pinyin(_spoken, language) when language in ["es", "fr"], do: ""
  defp item_pinyin(spoken, _language), do: to_pinyin(spoken)

  defp target_chinese(target, language) when language in ["es", "fr"],
    do: latin_to_words(target, language)

  defp target_chinese(target, _language), do: to_chinese(target)

  defp target_pinyin(_target, language) when language in ["es", "fr"], do: ""
  defp target_pinyin(target, _language), do: to_pinyin(to_chinese(target))

  defp latin_to_words(number, "es"), do: SpanishNumbers.to_words(number)
  defp latin_to_words(number, "fr"), do: FrenchNumbers.to_words(number)

  defp normalize_language(language) when is_atom(language) and not is_nil(language),
    do: normalize_language(Atom.to_string(language))

  defp normalize_language(language) when is_binary(language) do
    case Languages.normalize(language) do
      "es" -> "es"
      "fr" -> "fr"
      _ -> "zh"
    end
  end

  defp normalize_language(_language), do: "zh"

  defp hit_window_ms(duration_ms), do: max(duration_ms, @hit_window_ms)

  defp estimate_duration_ms(spoken, language) when language in ["es", "fr"] do
    max(700, 62 * String.length(spoken) + 350)
  end

  defp estimate_duration_ms(spoken, _language) do
    max(700, 180 * String.length(spoken) + 350)
  end

  defp normalize_total(total) when is_integer(total) and total in 4..12, do: total
  defp normalize_total(_), do: 8

  defp normalize_target_count(count, total) when is_integer(count) and count >= 1 do
    min(count, max(div(total, 2), 1))
  end

  defp normalize_target_count(_count, _total), do: 1

  defp pick_positions(total, count, seed) do
    positions = Enum.to_list(0..(total - 1))

    positions
    |> Enum.sort_by(fn index -> {:erlang.phash2({seed, :pos, index}), index} end)
    |> Enum.take(count)
  end

  defp normalize_seed(seed) when is_integer(seed) and seed >= 0, do: rem(seed, 1_000_000_000)

  defp normalize_seed(seed) when is_binary(seed),
    do: seed |> String.to_integer() |> normalize_seed()

  defp normalize_seed(_seed), do: 1

  defp seed_rng(seed), do: :rand.seed_s(:exsss, {seed, seed + 1, seed + 2})

  defp normalize_text(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\p{Han}\p{L}\d]/u, "")
    |> String.downcase()
  end

  defp normalize_pinyin(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\p{L}]/u, "")
    |> String.downcase()
  end

  defp parse_int(value) when is_integer(value) and value >= 0, do: {:ok, value}

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} when int >= 0 -> {:ok, int}
      _ -> :error
    end
  end

  defp parse_int(_), do: :error
end
