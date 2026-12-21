defmodule LanguageAppWeb.StaticAssetsTest do
  use LanguageAppWeb.ConnCase, async: true

  @root_assets ~w(/favicon.ico /favicon.svg /apple-touch-icon.png /site.webmanifest)

  test "serves root static assets at their unhashed paths", %{conn: conn} do
    for path <- @root_assets do
      response = get(conn, path)
      assert response.status == 200, "#{path} returned #{response.status}"
    end
  end

  test "root layout references unhashed root asset paths", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)

    for path <- @root_assets do
      assert html =~ ~s(href="#{path}")
    end

    refute html =~ ~r/href="\/site-[a-f0-9]+\.webmanifest/
  end
end
