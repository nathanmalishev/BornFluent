defmodule LanguageAppWeb.Static do
  @moduledoc false
  @behaviour Plug

  @impl true
  def init(opts), do: Plug.Static.init(opts)

  @impl true
  def call(%Plug.Conn{request_path: "/uploads"} = conn, _opts), do: conn

  def call(%Plug.Conn{request_path: "/uploads/" <> _} = conn, _opts), do: conn

  def call(conn, opts), do: Plug.Static.call(conn, opts)
end
