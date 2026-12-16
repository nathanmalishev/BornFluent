defmodule LanguageAppWeb.PageController do
  use LanguageAppWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
