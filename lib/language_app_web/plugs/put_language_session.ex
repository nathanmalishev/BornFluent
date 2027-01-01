defmodule LanguageAppWeb.Plugs.PutLanguageSession do
  @moduledoc """
  Stores the literal route language (e.g. `ru`, `es`, `fr`, or `zh`) in the
  session so the LiveView `LanguageHook` can assign it on static render and
  reconnect.
  """
  import Plug.Conn

  def init(language), do: language

  def call(conn, language) do
    put_session(conn, "language_code", language)
  end
end
