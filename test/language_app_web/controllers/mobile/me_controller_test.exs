defmodule LanguageAppWeb.Mobile.MeControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Settings.UserSettings

  describe "GET /api/v1/me" do
    test "returns user + default settings without writing a settings row" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []

      body = json_response(conn, 200)

      assert body["user"]["id"] == user.id
      assert body["user"]["username"] == user.username
      assert body["user"]["credits"] == 150
      assert Map.has_key?(body["user"], "termsAcceptedAt")
      assert Map.has_key?(body["user"], "createdAt")

      settings = body["settings"]

      assert settings == %{
               "pinyinMode" => "smart",
               "showEnglish" => false,
               "toneColors" => true,
               "theme" => "light",
               "fontSize" => "medium",
               "playbackSpeed" => 1.0,
               "autoScroll" => true,
               "continuousReading" => true,
               "flashcardMode" => "read",
               "shadowReading" => false,
               "shadowPauseSeconds" => 3.0,
               "repeatSentence" => false,
               "repeatPauseSeconds" => 3.0
             }

      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "reflects persisted settings overrides" do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{theme: "warm", show_english: true})
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      body = json_response(conn, 200)
      assert body["settings"]["theme"] == "warm"
      assert body["settings"]["showEnglish"] == true
    end

    test "requires a valid bearer token" do
      conn = get(build_conn(), "/api/v1/me")
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"

      invalid =
        build_conn()
        |> put_req_header("authorization", "Bearer malformed")
        |> get("/api/v1/me")

      assert invalid.status == 401
      assert json_response(invalid, 401)["error"]["code"] == "unauthorized"
    end

    test "rejects expired mobile tokens" do
      user = user_fixture()
      {token, token_struct} = Accounts.generate_mobile_token(user)
      old = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)

      Repo.update_all(
        from(t in UserToken, where: t.id == ^token_struct.id),
        set: [inserted_at: DateTime.truncate(old, :second)]
      )

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end

    test "rejects revoked mobile tokens" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)
      :ok = Accounts.delete_mobile_token(token)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 401
    end

    test "bearer auth does not need a browser session cookie" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []
      assert conn.private[:plug_session] == nil
    end
  end
end
