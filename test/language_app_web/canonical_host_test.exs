defmodule LanguageAppWeb.CanonicalHostTest do
  use LanguageAppWeb.ConnCase, async: false

  test "www.bornfluent.app redirects permanently to apex, preserving path and query", %{
    conn: conn
  } do
    conn =
      conn
      |> Map.put(:host, "www.bornfluent.app")
      |> get("/stories/42?chapter=2&lang=zh")

    assert conn.status == 301

    assert get_resp_header(conn, "location") == [
             "https://bornfluent.app/stories/42?chapter=2&lang=zh"
           ]
  end

  test "the canonical apex host is not redirected", %{conn: conn} do
    conn = conn |> Map.put(:host, "bornfluent.app") |> get("/")
    assert conn.status == 200
  end
end
