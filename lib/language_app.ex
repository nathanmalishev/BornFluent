defmodule LanguageApp do
  @moduledoc """
  LanguageApp keeps the contexts that define your domain
  and business logic.

  Contexts are also responsible for managing your data, regardless
  if it comes from the database, an external API or others.
  """

  @doc """
  Returns the application version defined in `mix.exs` and baked into the
  OTP release, e.g. `"0.1.0"`.
  """
  @spec version() :: String.t()
  def version do
    case Application.spec(:language_app, :vsn) do
      nil -> "unknown"
      vsn -> List.to_string(vsn)
    end
  end
end
