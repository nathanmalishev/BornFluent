defmodule LanguageApp.Languages do
  @moduledoc """
  Registry and behaviour for supported study languages.

  A language module owns the language-specific parts of the app: level scheme
  (HSK vs CEFR), generation/verification prompt pack, validator, tokenizer,
  speech voices, feature capabilities, content data paths, and storage key
  prefixes. The default language remains Mandarin Chinese (`"zh"`).
  """

  alias LanguageApp.Languages.{Chinese, French, Russian, Spanish}

  @type code :: String.t()
  @type lang_module :: module()

  @callback code() :: code()
  @callback name() :: String.t()
  @callback locale() :: String.t()
  @callback level_range() :: Range.t()
  @callback level_label(integer()) :: String.t()
  @callback level_from_string(String.t()) :: integer() | nil
  @callback features() :: map()
  @callback speech() :: map()
  @callback prompt_pack() :: module()
  @callback validator() :: module()
  @callback tokenizer() :: module()
  @callback data() :: map()

  @default_code "zh"

  @modules %{"zh" => Chinese, "ru" => Russian, "es" => Spanish, "fr" => French}

  @doc "All supported language modules."
  @spec all() :: [lang_module()]
  def all, do: Map.values(@modules)

  @doc "Returns the default language module (Chinese)."
  @spec default() :: lang_module()
  def default, do: Chinese

  @doc "Returns the default language code."
  @spec default_code() :: code()
  def default_code, do: @default_code

  @doc "Returns the language module for `code`, or nil."
  @spec get(code() | lang_module() | nil) :: lang_module() | nil
  def get(code) when is_binary(code), do: Map.get(@modules, normalize(code))

  def get(module) when is_atom(module) do
    if module in Map.values(@modules), do: module, else: nil
  end

  def get(_), do: nil

  @doc "Returns the language module for `code`, raising on unknown languages."
  @spec get!(code() | lang_module()) :: lang_module()
  def get!(code) do
    get(code) || raise ArgumentError, "unsupported language: #{inspect(code)}"
  end

  @doc "True when `code` is a supported language code."
  @spec supported?(term()) :: boolean()
  def supported?(code) when is_binary(code), do: Map.has_key?(@modules, normalize(code))
  def supported?(_), do: false

  @doc "Normalizes a language code to a supported lowercase code, or nil."
  @spec normalize(term()) :: code() | nil
  def normalize(code) when is_binary(code) do
    normalized = code |> String.trim() |> String.downcase()

    case normalized do
      "zh" -> "zh"
      "zh-cn" -> "zh"
      "chinese" -> "zh"
      "mandarin" -> "zh"
      "ru" -> "ru"
      "ru-ru" -> "ru"
      "russian" -> "ru"
      "es" -> "es"
      "es-es" -> "es"
      "spanish" -> "es"
      "espanol" -> "es"
      "español" -> "es"
      "castellano" -> "es"
      "fr" -> "fr"
      "fr-fr" -> "fr"
      "french" -> "fr"
      "francais" -> "fr"
      "français" -> "fr"
      _ -> nil
    end
  end

  def normalize(_), do: nil

  @doc "Language code for a module or code."
  @spec code(lang_module() | code()) :: code()
  def code(module) when is_atom(module), do: module.code()
  def code(code), do: get!(code).code()

  @doc "Returns true when the language uses tone-based reading (Chinese)."
  @spec tones?(lang_module() | code()) :: boolean()
  def tones?(language), do: feature?(language, :tones)

  @doc "Returns a feature flag map for the language."
  @spec features(lang_module() | code()) :: map()
  def features(language) do
    language |> get!() |> then(& &1.features())
  end

  @doc "Returns a single feature flag."
  @spec feature?(lang_module() | code(), atom()) :: term()
  def feature?(language, key), do: Map.get(features(language), key, false)

  @doc "Returns the ordered list of level integers for a language."
  @spec levels(lang_module() | code()) :: [integer()]
  def levels(language) do
    language |> get!() |> then(& &1.level_range()) |> Enum.to_list()
  end

  @doc "Returns the human label for a level (e.g. `HSK 1` or `A1`)."
  @spec level_label(lang_module() | code(), integer()) :: String.t()
  def level_label(language, level), do: get!(language).level_label(level)

  @doc "Parses a level from a numeric string or CEFR/HSK label."
  @spec parse_level(lang_module() | code(), term()) :: integer() | nil
  def parse_level(language, level) do
    case get(language) do
      nil ->
        nil

      lang ->
        cond do
          is_integer(level) and lang.level_range() |> Enum.member?(level) -> level
          is_binary(level) -> lang.level_from_string(String.trim(level))
          true -> nil
        end
    end
  end

  @doc "Maximum supported level for a language."
  @spec max_level(lang_module() | code()) :: integer()
  def max_level(language), do: get!(language).level_range().last

  @doc "Minimum supported level for a language."
  @spec min_level(lang_module() | code()) :: integer()
  def min_level(language), do: get!(language).level_range().first

  @doc "Speech configuration map for the language."
  @spec speech(lang_module() | code()) :: map()
  def speech(language), do: get!(language).speech()

  @doc "Returns the module owning content generation/verification prompts."
  @spec prompt_pack(lang_module() | code()) :: module()
  def prompt_pack(language), do: get!(language).prompt_pack()

  @doc "Returns the validator module."
  @spec validator(lang_module() | code()) :: module()
  def validator(language), do: get!(language).validator()

  @doc "Returns the tokenizer module."
  @spec tokenizer(lang_module() | code()) :: module()
  def tokenizer(language), do: get!(language).tokenizer()

  @doc "Returns data path and storage prefix metadata for the language."
  @spec data(lang_module() | code()) :: map()
  def data(language), do: get!(language).data()

  @doc "Language code for the given code or module, defaulting to Chinese."
  @spec code_or_default(term()) :: code()
  def code_or_default(code) do
    case get(code) do
      nil -> @default_code
      language -> language.code()
    end
  end
end
