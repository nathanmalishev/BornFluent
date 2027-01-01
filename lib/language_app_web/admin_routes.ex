defmodule LanguageAppWeb.AdminRoutes do
  @moduledoc """
  Runtime URL helpers for the admin portal.

  Admin routes are declared with a dynamic `/:admin_prefix` segment and the
  `LanguageAppWeb.AdminPrefix` plug validates requests against the configured
  `ADMIN_PREFIX` (from `config :language_app, :admin_prefix`). Use `path/1` for
  all admin links so the public prefix stays runtime configurable.
  """

  @default_prefix "admin"
  @reserved_prefixes ~w(zh ru es fr)

  @doc """
  Validates and normalizes a configured `ADMIN_PREFIX`, raising when it
  collides with a reserved language route prefix (`zh`, `ru`, `es`, or `fr`).
  """
  @spec validate_prefix!(String.t()) :: String.t()
  def validate_prefix!(prefix) when is_binary(prefix) do
    normalized = prefix |> String.trim() |> String.trim("/")
    normalized = if normalized == "", do: @default_prefix, else: normalized

    if normalized in @reserved_prefixes do
      raise ArgumentError,
            "ADMIN_PREFIX must not be a reserved language route prefix " <>
              "(#{Enum.join(@reserved_prefixes, ", ")}); got: #{inspect(normalized)}. " <>
              "Set ADMIN_PREFIX to another single path segment such as \"admin\"."
    end

    normalized
  end

  @doc "Returns the normalized admin URL prefix (without leading or trailing slashes)."
  @spec prefix() :: String.t()
  def prefix do
    case Application.get_env(:language_app, :admin_prefix, @default_prefix) do
      value when is_binary(value) ->
        normalized = value |> String.trim() |> String.trim("/")
        if normalized == "", do: @default_prefix, else: normalized

      _ ->
        @default_prefix
    end
  end

  @doc "Returns the prefix split into path segments."
  @spec segments() :: [String.t()]
  def segments, do: String.split(prefix(), "/", trim: true)

  @doc """
  Builds an admin path from an optional suffix.

  ## Examples

      iex> LanguageAppWeb.AdminRoutes.path()
      "/admin"
      iex> LanguageAppWeb.AdminRoutes.path("/users/1")
      "/admin/users/1"
  """
  @spec path(String.t()) :: String.t()
  def path(suffix \\ "") do
    suffix =
      case suffix do
        "" -> ""
        "/" <> _ = value -> value
        value -> "/" <> value
      end

    "/" <> prefix() <> suffix
  end

  @doc """
  Builds an admin path with a query string.

  Parameters with `nil` or empty values are omitted.

  ## Examples

      iex> LanguageAppWeb.AdminRoutes.path("/users", page: 2)
      "/admin/users?page=2"
  """
  @spec path(String.t(), Enumerable.t()) :: String.t()
  def path(suffix, params) do
    query =
      params
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    case query do
      "" -> path(suffix)
      query -> path(suffix) <> "?" <> query
    end
  end
end
