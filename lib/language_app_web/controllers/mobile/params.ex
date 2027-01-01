defmodule LanguageAppWeb.Mobile.Params do
  @moduledoc """
  Shared parameter parsing helpers for the mobile JSON API.

  Path IDs are bounded to SQLite's signed 64-bit integer maximum so a huge
  client-supplied ID is rejected before it can reach an Ecto query.
  """

  @max_sqlite_int 9_223_372_036_854_775_807

  @doc "Maximum signed 64-bit SQLite integer used for path ID bounds."
  def max_sqlite_int, do: @max_sqlite_int

  @doc """
  Parses an integer or a trimmed string containing only a complete integer.

  Returns `{:ok, integer}` or `:error`. Floats, lists, maps, and strings with
  trailing characters such as `"1oops"` are rejected.
  """
  def parse_integer(value) when is_integer(value), do: {:ok, value}

  def parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> {:ok, parsed}
      _ -> :error
    end
  end

  def parse_integer(_value), do: :error

  @doc "Parses a positive integer bounded by SQLite's signed 64-bit maximum."
  def parse_positive_int(value) do
    case parse_integer(value) do
      {:ok, parsed} when parsed > 0 and parsed <= @max_sqlite_int -> {:ok, parsed}
      _ -> :error
    end
  end

  @doc "Parses a study level (numeric or CEFR/HSK label) for a language."
  def parse_hsk_level(value, language \\ "zh") do
    case LanguageApp.Languages.parse_level(language, value) do
      nil -> :error
      level -> {:ok, level}
    end
  end
end
