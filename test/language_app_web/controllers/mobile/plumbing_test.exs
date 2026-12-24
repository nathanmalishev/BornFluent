defmodule LanguageAppWeb.Mobile.PlumbingTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageAppWeb.Plugs.FetchMobileUser
  alias LanguageAppWeb.Plugs.MobileCORS
  alias LanguageAppWeb.Plugs.RequireMobileUser

  @cors_headers [
    "access-control-allow-origin",
    "access-control-allow-methods",
    "access-control-allow-headers",
    "access-control-expose-headers",
    "access-control-max-age"
  ]

  describe "CORS" do
    test "adds headers to a successful response" do
      conn =
        build_conn()
        |> MobileCORS.call([])
        |> send_resp(200, "{}")

      assert_has_cors_headers(conn)
      refute Enum.any?(get_resp_header(conn, "access-control-allow-credentials"), &(&1 == "true"))
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

      assert get_resp_header(conn, "access-control-expose-headers") == [
               "Content-Range, ETag, Retry-After, Accept-Ranges"
             ]
    end

    test "OPTIONS preflight returns 204 with CORS headers" do
      conn =
        build_conn()
        |> put_req_header("origin", "capacitor://localhost")
        |> put_req_header("access-control-request-method", "POST")
        |> put_req_header("access-control-request-headers", "content-type,authorization")
        |> options("/api/v1/auth/login")

      assert conn.status == 204
      assert conn.resp_body == ""
      assert_has_cors_headers(conn)
    end

    test "OPTIONS on nested and root paths returns 204" do
      for path <- ["/api/v1/anything/deep/path", "/api/v1"] do
        conn = options(build_conn(), path)
        assert conn.status == 204, "expected 204 for #{path}"
        assert_has_cors_headers(conn)
      end
    end

    test "unknown API route returns a 404 envelope with CORS headers" do
      conn = get(build_conn(), "/api/v1/does-not-exist")
      assert conn.status == 404
      assert_has_cors_headers(conn)

      body = json_response(conn, 404)
      assert body["error"]["code"] == "not_found"
      assert is_binary(body["error"]["message"])
    end

    test "unknown method on API path returns an error envelope with CORS" do
      conn = put(build_conn(), "/api/v1/does-not-exist", %{})
      assert conn.status == 404
      assert_has_cors_headers(conn)
      assert json_response(conn, 404)["error"]["code"] == "not_found"
    end
  end

  describe "FetchMobileUser" do
    test "assigns current_user, current_scope, and raw token for a valid bearer token" do
      user = user_fixture()
      {token, token_struct} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> FetchMobileUser.call([])

      refute conn.halted
      assert conn.assigns.current_user.id == user.id
      assert conn.assigns.current_scope.user.id == user.id
      assert conn.assigns.mobile_token == token
      assert token_struct.context == "mobile_api"
    end

    test "does not halt and assigns nil for missing, malformed, or unknown tokens" do
      for header <- [nil, "Basic abc", "Bearer not-a-token", "Bearer "] do
        conn = build_conn()

        conn =
          if header do
            put_req_header(conn, "authorization", header)
          else
            conn
          end

        conn = FetchMobileUser.call(conn, [])

        refute conn.halted
        assert conn.assigns.current_user == nil
        assert conn.assigns.current_scope == nil
        assert conn.assigns.mobile_token == nil
      end
    end
  end

  describe "RequireMobileUser" do
    test "passes through when current_user is assigned" do
      user = user_fixture()
      conn = build_conn() |> Plug.Conn.assign(:current_user, user) |> RequireMobileUser.call([])
      refute conn.halted
      assert conn.status == nil
    end

    test "returns 401 envelope and halts without a user" do
      conn =
        build_conn()
        |> Plug.Conn.assign(:current_user, nil)
        |> RequireMobileUser.call([])

      assert conn.halted
      assert conn.status == 401
      body = Jason.decode!(conn.resp_body)
      assert body["error"]["code"] == "unauthorized"
      assert is_binary(body["error"]["message"])
    end
  end

  describe "parser error normalization" do
    test "malformed JSON returns a 400 invalid_json envelope with CORS" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/v1/auth/login", ~s({"username": ))

      assert conn.status == 400
      assert_has_cors_headers(conn)

      body = json_response(conn, 400)
      assert body["error"]["code"] == "invalid_json"
      assert is_binary(body["error"]["message"])
    end

    test "oversized JSON returns a 413 payload_too_large envelope with CORS" do
      body = ~s({"x":") <> String.duplicate("a", 1_100_000) <> ~s("})

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/v1/auth/login", body)

      assert conn.status == 413
      assert_has_cors_headers(conn)
      assert json_response(conn, 413)["error"]["code"] == "payload_too_large"
    end

    test "invalid query encoding returns a mobile JSON envelope with CORS" do
      conn = get(build_conn(), "/api/v1/catalog?x=%FF")

      assert conn.status in [400, 414]
      assert_has_cors_headers(conn)

      body = json_response(conn, conn.status)
      assert body["error"]["code"] in ["invalid_request", "payload_too_large"]
      assert is_binary(body["error"]["message"])
    end

    test "oversized query string returns a 414 mobile JSON envelope with CORS" do
      query = String.duplicate("a", 1_000_010)
      conn = get(build_conn(), "/api/v1/catalog?x=#{query}")

      assert conn.status == 414
      assert_has_cors_headers(conn)
      assert json_response(conn, 414)["error"]["code"] == "payload_too_large"
    end

    test "valid JSON reaches the router and returns the 404 envelope" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/v1/unknown", ~s({"username":"demo"}))

      assert conn.status == 404
      assert json_response(conn, 404)["error"]["code"] == "not_found"
      assert_has_cors_headers(conn)
    end
  end

  describe "existing web routes" do
    test "health and ping still work" do
      conn = get(build_conn(), "/health")
      assert text_response(conn, 200) == "ok"

      conn = get(build_conn(), "/ping")
      body = json_response(conn, 200)
      assert body["status"] == "ok"
      assert is_binary(body["version"])
    end
  end

  defp assert_has_cors_headers(conn) do
    for header <- @cors_headers do
      assert [value | _] = get_resp_header(conn, header), "missing CORS header #{header}"
      assert is_binary(value) and value != ""
    end
  end
end
