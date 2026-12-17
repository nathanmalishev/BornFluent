defmodule LanguageApp.Ecto.JSON do
  @moduledoc """
  An Ecto type that stores arbitrary JSON terms in a text column.

  Used for fields such as `dictionary_entries.definitions`, where the value is
  naturally a list (or a map) but SQLite stores it as TEXT. Values are encoded
  with `Jason` on write and decoded on read, so callers always work with Elixir
  lists/maps/strings rather than raw JSON strings.

  ## Examples

      iex> LanguageApp.Ecto.JSON.cast(["to eat", "food"])
      {:ok, ["to eat", "food"]}

      iex> LanguageApp.Ecto.JSON.dump(["to eat"])
      {:ok, "[\"to eat\"]"}

      iex> LanguageApp.Ecto.JSON.load("[\"to eat\"]")
      {:ok, ["to eat"]}
  """
  use Ecto.Type

  @impl true
  def type, do: :string

  @impl true
  def cast(value) when is_list(value) or is_map(value), do: {:ok, value}

  def cast(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, [message: "is not valid JSON", validation: :cast]}
    end
  end

  def cast(_), do: :error

  @impl true
  def load(value) when is_binary(value), do: Jason.decode(value)
  def load(_), do: :error

  @impl true
  def dump(value) when is_list(value) or is_map(value) or is_binary(value) do
    Jason.encode(value)
  end

  def dump(_), do: :error

  @impl true
  def embed_as(_), do: :self

  @impl true
  def equal?(left, right), do: left == right
end
