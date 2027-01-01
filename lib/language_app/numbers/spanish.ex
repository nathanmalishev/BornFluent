defmodule LanguageApp.Numbers.Spanish do
  @moduledoc """
  Spanish (Castilian) cardinal number words for 0..99,999.

  Used by the language-agnostic `LanguageApp.Numbers` facade for the Spanish
  number listening and Spot Your Number games.
  """

  @units %{
    0 => "cero",
    1 => "uno",
    2 => "dos",
    3 => "tres",
    4 => "cuatro",
    5 => "cinco",
    6 => "seis",
    7 => "siete",
    8 => "ocho",
    9 => "nueve"
  }

  @teens %{
    10 => "diez",
    11 => "once",
    12 => "doce",
    13 => "trece",
    14 => "catorce",
    15 => "quince",
    16 => "dieciséis",
    17 => "diecisiete",
    18 => "dieciocho",
    19 => "diecinueve"
  }

  @twenties %{
    20 => "veinte",
    21 => "veintiuno",
    22 => "veintidós",
    23 => "veintitrés",
    24 => "veinticuatro",
    25 => "veinticinco",
    26 => "veintiséis",
    27 => "veintisiete",
    28 => "veintiocho",
    29 => "veintinueve"
  }

  @tens %{
    30 => "treinta",
    40 => "cuarenta",
    50 => "cincuenta",
    60 => "sesenta",
    70 => "setenta",
    80 => "ochenta",
    90 => "noventa"
  }

  @hundreds %{
    1 => "ciento",
    2 => "doscientos",
    3 => "trescientos",
    4 => "cuatrocientos",
    5 => "quinientos",
    6 => "seiscientos",
    7 => "setecientos",
    8 => "ochocientos",
    9 => "novecientos"
  }

  @under_30 %{
    "cero" => 0,
    "uno" => 1,
    "un" => 1,
    "dos" => 2,
    "tres" => 3,
    "cuatro" => 4,
    "cinco" => 5,
    "seis" => 6,
    "siete" => 7,
    "ocho" => 8,
    "nueve" => 9,
    "diez" => 10,
    "once" => 11,
    "doce" => 12,
    "trece" => 13,
    "catorce" => 14,
    "quince" => 15,
    "dieciseis" => 16,
    "diecisiete" => 17,
    "dieciocho" => 18,
    "diecinueve" => 19,
    "veinte" => 20,
    "veintiuno" => 21,
    "veintiun" => 21,
    "veintidos" => 22,
    "veintitres" => 23,
    "veinticuatro" => 24,
    "veinticinco" => 25,
    "veintiseis" => 26,
    "veintisiete" => 27,
    "veintiocho" => 28,
    "veintinueve" => 29
  }

  @tens_words %{
    "treinta" => 30,
    "cuarenta" => 40,
    "cincuenta" => 50,
    "sesenta" => 60,
    "setenta" => 70,
    "ochenta" => 80,
    "noventa" => 90
  }

  @hundred_words %{
    "cien" => 100,
    "ciento" => 100,
    "doscientos" => 200,
    "trescientos" => 300,
    "cuatrocientos" => 400,
    "quinientos" => 500,
    "seiscientos" => 600,
    "setecientos" => 700,
    "ochocientos" => 800,
    "novecientos" => 900
  }

  @doc "Converts 0..99,999 to standard Spanish cardinal words."
  @spec to_words(non_neg_integer()) :: String.t()
  def to_words(0), do: "cero"

  def to_words(number) when is_integer(number) and number > 0 and number < 100 do
    under_100(number)
  end

  def to_words(100), do: "cien"

  def to_words(number) when is_integer(number) and number > 100 and number < 1000 do
    hundreds = div(number, 100)
    rest = rem(number, 100)
    base = Map.fetch!(@hundreds, hundreds)
    if rest == 0, do: base, else: base <> " " <> under_100(rest)
  end

  def to_words(number) when is_integer(number) and number >= 1000 and number < 100_000 do
    thousands = div(number, 1000)
    rest = rem(number, 1000)

    prefix =
      if thousands == 1 do
        "mil"
      else
        thousands
        |> under_100()
        |> apocopate_before_mil()
        |> Kernel.<>(" mil")
      end

    if rest == 0, do: prefix, else: prefix <> " " <> to_words(rest)
  end

  @doc "Parses digits or Spanish number words into an integer, or nil."
  @spec parse_answer(term()) :: integer() | nil
  def parse_answer(answer) when is_binary(answer) do
    raw = String.trim(answer)

    cond do
      raw == "" ->
        nil

      Regex.match?(~r/^\d+$/, raw) ->
        String.to_integer(raw)

      Regex.match?(~r/^\d{1,3}([.,\s]\d{3})+$/, raw) ->
        raw |> String.replace(~r/[.,\s]/u, "") |> String.to_integer()

      true ->
        answer
        |> normalize_words()
        |> String.split(" ", trim: true)
        |> parse_tokens()
    end
  end

  def parse_answer(_answer), do: nil

  @doc "Accent- and punctuation-insensitive Spanish number word matching."
  @spec matches?(integer(), term()) :: boolean()
  def matches?(number, answer) when is_integer(number) and is_binary(answer) do
    parse_answer(answer) == number or normalize_words(answer) == normalize_words(to_words(number))
  end

  def matches?(_number, _answer), do: false

  @doc "Returns the accepted standard Spanish variants for a number."
  @spec variants(non_neg_integer()) :: [String.t()]
  def variants(number) when is_integer(number) and number >= 0, do: [to_words(number)]

  @doc "Normalizes Spanish text for accent/punctuation-insensitive comparison."
  @spec normalize_words(String.t()) :: String.t()
  def normalize_words(text) when is_binary(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}+/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  @doc false
  def parse_tokens(tokens) when is_list(tokens) do
    result =
      case Enum.find_index(tokens, &(&1 == "mil")) do
        nil ->
          parse_under_1000_result(tokens)

        index ->
          {thousands_tokens, rest} = Enum.split(tokens, index)
          [_mil | remainder] = rest

          with {:ok, multiplier} <- parse_thousands_multiplier(thousands_tokens),
               {:ok, remainder_value} <- parse_remainder(remainder) do
            {:ok, multiplier * 1000 + remainder_value}
          else
            _ -> :error
          end
      end

    unwrap(result)
  end

  def parse_tokens(_tokens), do: nil

  ## Internal

  defp under_100(number) when number < 10, do: Map.fetch!(@units, number)

  defp under_100(number) when number >= 10 and number < 20,
    do: Map.fetch!(@teens, number)

  defp under_100(number) when number >= 20 and number < 30,
    do: Map.fetch!(@twenties, number)

  defp under_100(number) when number >= 30 and number < 100 do
    tens = div(number, 10) * 10
    units = rem(number, 10)
    base = Map.fetch!(@tens, tens)
    if units == 0, do: base, else: base <> " y " <> Map.fetch!(@units, units)
  end

  defp apocopate_before_mil(phrase) do
    cond do
      String.ends_with?(phrase, "veintiuno") ->
        String.replace_suffix(phrase, "veintiuno", "veintiún")

      String.ends_with?(phrase, "uno") ->
        String.replace_suffix(phrase, "uno", "un")

      true ->
        phrase
    end
  end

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
      {:ok, value} -> {:ok, value}
      :error -> :error
    end
  end

  defp parse_under_1000([]), do: :error

  defp parse_under_1000([head | rest] = tokens) do
    case Map.get(@hundred_words, head) do
      nil ->
        parse_under_100(tokens)

      base ->
        case rest do
          [] ->
            {:ok, base}

          ["y" | rest_without_y] ->
            with {:ok, value} <- parse_under_100(rest_without_y), do: {:ok, base + value}

          _ ->
            with {:ok, value} <- parse_under_100(rest), do: {:ok, base + value}
        end
    end
  end

  defp parse_under_100([single]) do
    case Map.get(@under_30, single) || Map.get(@tens_words, single) do
      nil -> :error
      value -> {:ok, value}
    end
  end

  defp parse_under_100([tens, "y", unit]) do
    with tens_value when is_integer(tens_value) <- Map.get(@tens_words, tens),
         unit_value when is_integer(unit_value) <- Map.get(@under_30, unit),
         true <- unit_value in 1..9 do
      {:ok, tens_value + unit_value}
    else
      _ -> :error
    end
  end

  defp parse_under_100(_tokens), do: :error

  defp unwrap({:ok, value}), do: value
  defp unwrap(_), do: nil
end
