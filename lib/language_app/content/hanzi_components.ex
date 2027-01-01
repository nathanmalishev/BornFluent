defmodule LanguageApp.Content.HanziComponents do
  @moduledoc """
  Lazy static lookup of Chinese character decomposition, radicals, and
  etymology hints.

  Data lives in `priv/data/hanzi_components.json`, generated from
  makemeahanzi's `dictionary.txt` by `scripts/generate_hanzi_components.py`.
  The decoded map is cached in `:persistent_term` for the lifetime of the BEAM
  so hover lookups and reader mounts never re-read or re-parse the file.

  Each character maps to:

    * `:decomposition` - IDS decomposition string (e.g. `"⿰女子"` for 好)
    * `:radical` - Kangxi radical (e.g. `"女"`)
    * `:hint` - etymology hint (e.g. `"A woman 女 with a son 子"`)
    * `:etymology_type` - etymology category (`"ideographic"`, etc.)
  """

  require Logger

  @key {__MODULE__, :components}
  @han_regex ~r/\p{Han}/u

  @type entry :: %{
          decomposition: String.t() | nil,
          radical: String.t() | nil,
          hint: String.t() | nil,
          etymology_type: String.t() | nil
        }

  @doc "Returns the component metadata for `character`, or nil."
  @spec get(String.t()) :: entry() | nil
  def get(character) when is_binary(character) do
    character = String.trim(character)

    case String.graphemes(character) do
      [single] -> Map.get(all(), single)
      _ -> nil
    end
  end

  def get(_), do: nil

  @doc """
  Extracts unique Han character components from an IDS decomposition string,
  preserving their order. Returns [] for nil/unknown decompositions.
  """
  @spec component_chars(String.t() | nil) :: [String.t()]
  def component_chars(decomposition) when is_binary(decomposition) do
    @han_regex
    |> Regex.scan(decomposition)
    |> List.flatten()
    |> Enum.uniq()
  end

  def component_chars(_), do: []

  @doc "Returns the full character metadata map (cached in persistent_term)."
  @spec all() :: %{String.t() => map()}
  def all do
    case :persistent_term.get(@key, nil) do
      nil ->
        data = load()
        :persistent_term.put(@key, data)
        data

      data ->
        data
    end
  end

  defp load do
    path = Path.join([to_string(:code.priv_dir(:language_app)), "data", "hanzi_components.json"])

    path
    |> File.read!()
    |> Jason.decode!()
    |> Map.new(fn {character, attrs} ->
      {character,
       %{
         decomposition: Map.get(attrs, "d"),
         radical: Map.get(attrs, "r"),
         hint: Map.get(attrs, "h"),
         etymology_type: Map.get(attrs, "t")
       }}
    end)
  rescue
    error ->
      Logger.warning(
        "Could not load Chinese character component data (hover breakdown disabled): #{inspect(error)}"
      )

      %{}
  end
end
