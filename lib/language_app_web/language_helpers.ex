defmodule LanguageAppWeb.LanguageHelpers do
  @moduledoc """
  Helpers for building language-prefixed URLs.

  Chinese remains unprefixed for backwards compatibility with existing links
  and tests; Russian, Spanish, and French routes use `/ru`, `/es`, and `/fr`
  prefixes. All `/zh/...`, `/ru/...`, `/es/...`, and `/fr/...` routes are
  accepted by the router.
  """

  alias LanguageApp.Languages

  @route_prefixes ~w(/zh /ru /es /fr)

  @doc "Prefix segment for a language (`\"\"` for Chinese, `\"/ru\"`/`\"/es\"`/`\"/fr\"` otherwise)."
  @spec language_prefix(module() | String.t() | nil) :: String.t()
  def language_prefix(nil), do: ""

  def language_prefix(language) do
    case Languages.code(language) do
      "zh" -> ""
      code -> "/#{code}"
    end
  end

  @doc """
  Prefixes `path` using the current LiveView process language.

  Set by `LanguageHook`; defaults to Chinese when no language is in scope.
  Used by URL builders in events/path helpers where threading socket/assigns
  through every helper would be noisy. The process dictionary mirrors the
  route language only; URL params remain the source of truth.
  """
  def scoped_path(path) when is_binary(path) do
    language_path(Process.get(:language_app_current_language, "zh"), path)
  end

  @doc "Records the current process language code (called by LanguageHook)."
  def put_scoped_language(code) when is_binary(code) do
    Process.put(:language_app_current_language, code)
    code
  end

  @doc "Current language module from assigns (defaults to Chinese)."
  def current_language(assigns) when is_map(assigns) do
    Map.get(assigns, :language) || Languages.default()
  end

  @doc "Current language code from assigns (defaults to `zh`)."
  def current_language_code(assigns) when is_map(assigns) do
    Languages.code(current_language(assigns))
  end

  @doc """
  Prefixes `path` for the given language (or assigns map).

  Accepts query strings and fragments; `"/"` becomes `""` prefix + `"/"` (or
  `"/ru"` for Russian, `"/es"` for Spanish, `"/fr"` for French).
  """
  @spec language_path(module() | String.t() | map() | nil, String.t()) :: String.t()
  def language_path(nil, path) when is_binary(path), do: path
  def language_path(%{} = assigns, path), do: language_path(current_language(assigns), path)

  def language_path(language, path) when is_binary(path) do
    code = Languages.code(language)
    prefix = if code == "zh", do: "", else: "/#{code}"

    cond do
      prefix == "" -> path
      path == "/" -> prefix
      String.starts_with?(path, "/") -> prefix <> path
      true -> prefix <> "/" <> path
    end
  end

  @doc """
  Prefixes `path` for a served route prefix (`"/zh"`, `"/ru"`, `"/es"`,
  `"/fr"`, or `""`).

  Unlike `language_path/2`, this preserves a literal `/zh` prefix so server-side
  `push_patch` targets stay in the same LiveView session as the current URL.
  """
  @spec route_language_path(String.t() | nil, module() | String.t() | map() | nil, String.t()) ::
          String.t()
  def route_language_path(prefix, _language, path) when prefix in @route_prefixes do
    cond do
      path == "/" -> prefix
      String.starts_with?(path, "/") -> prefix <> path
      true -> prefix <> "/" <> path
    end
  end

  def route_language_path(_prefix, language, path), do: language_path(language, path)

  @doc "Path for the language home page."
  def language_home_path(language_or_assigns), do: language_path(language_or_assigns, "/")

  @doc "Absolute URL for a language-prefixed path."
  def absolute_language_url(language_or_assigns, path) do
    LanguageAppWeb.Endpoint.url() <> language_path(language_or_assigns, path)
  end

  @doc "Path that switches the current screen to `target_language` when possible."
  @spec language_switch_path(module() | String.t(), String.t() | nil) :: String.t()
  def language_switch_path(target_language, current_path \\ "/") do
    code = if is_nil(target_language), do: "zh", else: Languages.code(target_language)
    path = strip_language_prefix(current_path || "/")
    if code == "zh", do: path, else: language_path(code, path)
  end

  @doc "The next supported language module (cycles zh -> ru -> es -> fr -> zh)."
  def other_language(language) do
    codes = ["zh", "ru", "es", "fr"]
    current = Languages.code(language)
    index = Enum.find_index(codes, &(&1 == current)) || 0
    next_code = Enum.at(codes, rem(index + 1, length(codes))) || "zh"
    Languages.get!(next_code)
  end

  @doc "Removes a leading language prefix from a path."
  def strip_language_prefix(path) when is_binary(path) do
    codes = Enum.map(Languages.all(), & &1.code())

    Enum.find_value(codes, path, fn code ->
      prefix = "/#{code}"

      cond do
        path == prefix -> "/"
        String.starts_with?(path, prefix <> "/") -> String.replace_prefix(path, prefix, "")
        true -> nil
      end
    end)
  end

  @doc """
  Returns the literal language route prefix used by `path` (e.g. `"/zh"`,
  `"/ru"`, `"/es"`, `"/fr"`, or `""` for legacy unprefixed routes).
  """
  @spec route_prefix(String.t() | nil) :: String.t()
  def route_prefix(path) when is_binary(path) do
    codes = Enum.map(Languages.all(), & &1.code())

    Enum.find_value(codes, "", fn code ->
      prefix = "/#{code}"
      if path == prefix or String.starts_with?(path, prefix <> "/"), do: prefix
    end)
  end

  def route_prefix(_), do: ""

  @doc "Human label for a language switch button."
  def language_switch_label(language) do
    case Languages.code(language) do
      "zh" -> "中文"
      "ru" -> "Русский"
      "es" -> "Español"
      "fr" -> "Français"
      other -> other
    end
  end
end
