defmodule LanguageApp.Numbers.French do
  @moduledoc """
  French (France) cardinal number words for 0..99,999.

  Uses modern French orthography (traits d'union for compound numbers below
  100, invariable `mille`, plural `cents`/`vingts` only when multiplied and
  final). Used by the language-agnostic `LanguageApp.Numbers` facade for the
  French number listening and Spot Your Number games.
  """

  @small %{
    0 => "zéro",
    1 => "un",
    2 => "deux",
    3 => "trois",
    4 => "quatre",
    5 => "cinq",
    6 => "six",
    7 => "sept",
    8 => "huit",
    9 => "neuf",
    10 => "dix",
    11 => "onze",
    12 => "douze",
    13 => "treize",
    14 => "quatorze",
    15 => "quinze",
    16 => "seize"
  }

  @units %{
    1 => "un",
    2 => "deux",
    3 => "trois",
    4 => "quatre",
    5 => "cinq",
    6 => "six",
    7 => "sept",
    8 => "huit",
    9 => "neuf"
  }

  @tens %{
    20 => "vingt",
    30 => "trente",
    40 => "quarante",
    50 => "cinquante",
    60 => "soixante"
  }

  @small_words %{
    "zero" => 0,
    "un" => 1,
    "deux" => 2,
    "trois" => 3,
    "quatre" => 4,
    "cinq" => 5,
    "six" => 6,
    "sept" => 7,
    "huit" => 8,
    "neuf" => 9,
    "dix" => 10,
    "onze" => 11,
    "douze" => 12,
    "treize" => 13,
    "quatorze" => 14,
    "quinze" => 15,
    "seize" => 16
  }

  @units_words %{
    "un" => 1,
    "deux" => 2,
    "trois" => 3,
    "quatre" => 4,
    "cinq" => 5,
    "six" => 6,
    "sept" => 7,
    "huit" => 8,
    "neuf" => 9
  }

  @tens_words %{
    "vingt" => 20,
    "trente" => 30,
    "quarante" => 40,
    "cinquante" => 50,
    "soixante" => 60
  }

  @doc "Converts 0..99,999 to standard French cardinal words."
  @spec to_words(non_neg_integer()) :: String.t()
  def to_words(0), do: "zéro"

  def to_words(number) when is_integer(number) and number > 0 and number < 100 do
    under_100(number)
  end

  def to_words(100), do: "cent"

  def to_words(number) when is_integer(number) and number > 100 and number < 1000 do
    under_1000(number)
  end

  def to_words(number) when is_integer(number) and number >= 1000 and number < 100_000 do
    thousands = div(number, 1000)
    rest = rem(number, 1000)

    prefix =
      case thousands do
        1 ->
          "mille"

        _ ->
          thousands
          |> under_100()
          |> drop_plural_s_before_mille()
          |> Kernel.<>(" mille")
      end

    if rest == 0, do: prefix, else: prefix <> " " <> under_1000(rest)
  end

  @doc "Parses digits or French number words into an integer, or nil."
  @spec parse_answer(term()) :: integer() | nil
  def parse_answer(answer) when is_binary(answer) do
    raw =
      answer
      |> normalize_digits()
      |> String.trim()

    cond do
      raw == "" ->
        nil

      Regex.match?(~r/^\d+$/u, raw) ->
        String.to_integer(raw)

      Regex.match?(~r/^\d{1,3}([.,\s\x{00A0}\x{202F}]\d{3})+$/u, raw) ->
        raw |> String.replace(~r/[.,\s\x{00A0}\x{202F}]/u, "") |> String.to_integer()

      true ->
        answer
        |> normalize_words()
        |> String.split(" ", trim: true)
        |> parse_tokens()
    end
  end

  def parse_answer(_answer), do: nil

  @doc "Accent- and punctuation-insensitive French number word matching."
  @spec matches?(integer(), term()) :: boolean()
  def matches?(number, answer) when is_integer(number) and is_binary(answer) do
    parse_answer(answer) == number or
      normalize_words(answer) in Enum.map(variants(number), &normalize_words/1)
  end

  def matches?(_number, _answer), do: false

  @doc "Returns the accepted standard French variants for a number."
  @spec variants(non_neg_integer()) :: [String.t()]
  def variants(number) when is_integer(number) and number >= 0, do: [to_words(number)]

  @doc "Normalizes French text for accent/punctuation-insensitive comparison."
  @spec normalize_words(String.t()) :: String.t()
  def normalize_words(text) when is_binary(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}+/u, "")
    |> String.downcase()
    |> String.replace("œ", "oe")
    |> String.replace("æ", "ae")
    |> String.replace(~r/[^a-z0-9]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  @doc false
  def parse_tokens(tokens) when is_list(tokens) do
    tokens = Enum.map(tokens, &to_string/1)

    result =
      case Enum.find_index(tokens, &(&1 == "mille")) do
        nil ->
          parse_under_1000_result(tokens)

        index ->
          {thousands_tokens, rest} = Enum.split(tokens, index)
          [_mille | remainder] = rest

          with {:ok, multiplier} <- parse_thousands_multiplier(thousands_tokens),
               {:ok, remainder_value} <- parse_remainder(remainder),
               value = multiplier * 1000 + remainder_value,
               true <- value <= 99_999 do
            {:ok, value}
          else
            _ -> :error
          end
      end

    unwrap(result)
  end

  def parse_tokens(_tokens), do: nil

  ## Conversion internals

  defp under_100(number) when number < 17, do: Map.fetch!(@small, number)

  defp under_100(number) when number < 20,
    do: "dix-" <> Map.fetch!(@units, number - 10)

  defp under_100(number) when number < 70 do
    tens = div(number, 10) * 10
    units = rem(number, 10)
    base = Map.fetch!(@tens, tens)

    cond do
      units == 0 -> base
      units == 1 -> base <> " et un"
      true -> base <> "-" <> Map.fetch!(@units, units)
    end
  end

  defp under_100(71), do: "soixante et onze"

  defp under_100(number) when number < 80,
    do: "soixante-" <> under_100(number - 60)

  defp under_100(80), do: "quatre-vingts"

  defp under_100(number) when number < 100,
    do: "quatre-vingt-" <> under_100(number - 80)

  defp under_1000(number) do
    hundreds = div(number, 100)
    rest = rem(number, 100)

    cond do
      hundreds == 0 ->
        under_100(rest)

      hundreds == 1 ->
        if rest == 0, do: "cent", else: "cent " <> under_100(rest)

      true ->
        if rest == 0 do
          Map.fetch!(@units, hundreds) <> " cents"
        else
          Map.fetch!(@units, hundreds) <> " cent " <> under_100(rest)
        end
    end
  end

  defp drop_plural_s_before_mille(phrase) do
    String.replace_suffix(phrase, "vingts", "vingt")
  end

  ## Parsing internals

  defp parse_thousands_multiplier([]), do: {:ok, 1}

  defp parse_thousands_multiplier(tokens) do
    case parse_under_100(tokens) do
      {:ok, value} when value in 1..99 -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_remainder([]), do: {:ok, 0}
  defp parse_remainder(tokens), do: parse_under_1000_result(tokens)

  defp parse_under_1000_result(tokens) do
    case parse_under_1000(tokens) do
      {:ok, value} when value in 0..999 -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_under_1000(["cent"]), do: {:ok, 100}
  defp parse_under_1000(["cents"]), do: :error

  defp parse_under_1000(["cent" | rest]) do
    with {:ok, value} <- parse_under_100(rest),
         true <- value in 1..99 do
      {:ok, 100 + value}
    else
      _ -> :error
    end
  end

  defp parse_under_1000([unit, cent | rest]) when cent in ["cent", "cents"] do
    with {:ok, unit_value} <- Map.fetch(@units_words, unit),
         true <- unit_value in 2..9,
         {:ok, rest_value} <- parse_hundreds_rest(cent, rest) do
      {:ok, unit_value * 100 + rest_value}
    else
      _ -> :error
    end
  end

  defp parse_under_1000(tokens) do
    case parse_under_100(tokens) do
      {:ok, value} when value in 0..99 -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_hundreds_rest(_cent, []), do: {:ok, 0}

  defp parse_hundreds_rest("cent", rest) do
    with {:ok, value} <- parse_under_100(rest),
         true <- value in 1..99 do
      {:ok, value}
    else
      _ -> :error
    end
  end

  defp parse_hundreds_rest("cents", _rest), do: :error

  defp parse_under_100(["zero"]), do: {:ok, 0}
  defp parse_under_100(["quatre"]), do: {:ok, 4}

  defp parse_under_100(["quatre" | rest]), do: parse_quatre(rest)

  defp parse_under_100(["soixante"]), do: {:ok, 60}
  defp parse_under_100(["soixante", "et", "un"]), do: {:ok, 61}
  defp parse_under_100(["soixante", "et", "onze"]), do: {:ok, 71}

  defp parse_under_100(["soixante" | rest]) do
    case parse_under_20(rest) do
      {:ok, value} when value in 2..19 and value != 11 -> {:ok, 60 + value}
      _ -> :error
    end
  end

  defp parse_under_100([tens | rest]) when is_map_key(@tens_words, tens) do
    base = Map.fetch!(@tens_words, tens)

    case rest do
      [] ->
        {:ok, base}

      ["et", "un"] ->
        {:ok, base + 1}

      [unit] ->
        case Map.fetch(@units_words, unit) do
          {:ok, value} when value in 2..9 -> {:ok, base + value}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp parse_under_100(tokens), do: parse_under_20(tokens)

  defp parse_quatre(["vingts"]), do: {:ok, 80}
  defp parse_quatre(["vingt"]), do: {:ok, 80}
  defp parse_quatre(["vingts" | _rest]), do: :error

  defp parse_quatre(["vingt" | rest]) do
    with {:ok, value} <- parse_under_20(rest),
         true <- value in 1..19 do
      {:ok, 80 + value}
    else
      _ -> :error
    end
  end

  defp parse_quatre(_rest), do: :error

  defp parse_under_20([token]) do
    case Map.get(@small_words, token) do
      nil -> :error
      value -> {:ok, value}
    end
  end

  defp parse_under_20(["dix", unit]) do
    case Map.fetch(@units_words, unit) do
      {:ok, value} when value in 7..9 -> {:ok, 10 + value}
      _ -> :error
    end
  end

  defp parse_under_20(_tokens), do: :error

  defp unwrap({:ok, value}), do: value
  defp unwrap(_), do: nil

  defp normalize_digits(text) do
    text
    |> String.replace(~r/[０-９]/u, fn <<codepoint::utf8>> ->
      <<codepoint - 0xFF10 + ?0::utf8>>
    end)
    |> String.replace("，", ",")
    |> String.replace("．", ".")
    |> String.replace("　", " ")
  end
end
