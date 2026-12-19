defmodule LanguageAppWeb.TermsControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, Terms}

  test "the terms page includes the custom-story terms section and version", %{conn: conn} do
    html = conn |> get(~p"/terms") |> html_response(200)

    assert html =~ "Terms of Use"
    assert html =~ ~s(id="custom-stories")
    assert html =~ "Custom and community-generated stories"
    assert html =~ Terms.current_version()
    assert html =~ "Do not include personal, private, confidential, or sensitive information"
  end

  test "privacy and terms describe pronunciation practice recordings and the scoring processor",
       %{
         conn: conn
       } do
    privacy = conn |> get(~p"/privacy") |> html_response(200)
    assert privacy =~ "TonePerfect"
    assert privacy =~ "toneperfect.app/privacy"
    assert privacy =~ "toneperfect.app/terms"
    assert privacy =~ "24 hours"
    assert privacy =~ "do not store your practice recordings"
    assert privacy =~ "deletes your practice attempts"

    terms = build_conn() |> get(~p"/terms") |> html_response(200)
    assert terms =~ "Pronunciation practice"
    assert terms =~ "TonePerfect"
    assert terms =~ "do not store the audio"
    assert terms =~ "study aid"
  end

  test "guests can accept the terms and store the version in their session", %{conn: conn} do
    conn =
      post(conn, ~p"/terms/accept", %{
        "terms_accepted" => "true",
        "return_to" => "/community"
      })

    assert redirected_to(conn) == "/community"
    assert get_session(conn, Terms.session_key()) == Terms.current_version()
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Terms of Service accepted"
  end

  test "signed-in users have acceptance persisted on their account", %{conn: conn} do
    user = user_fixture()
    refute Accounts.terms_accepted?(user)

    conn =
      conn
      |> log_in_user(user)
      |> post(~p"/terms/accept", %{
        "terms_accepted" => "true",
        "return_to" => "/stories/123"
      })

    assert redirected_to(conn) == "/stories/123"
    assert get_session(conn, Terms.session_key()) == Terms.current_version()
    assert Accounts.terms_accepted?(Accounts.get_user(user.id))
  end

  test "rejects acceptance without the checked agreement", %{conn: conn} do
    user = user_fixture()

    conn =
      conn
      |> log_in_user(user)
      |> post(~p"/terms/accept", %{"return_to" => "/community"})

    assert redirected_to(conn) == "/community"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "must accept the Terms of Service"
    assert get_session(conn, Terms.session_key()) == nil
    refute Accounts.terms_accepted?(Accounts.get_user(user.id))
  end

  test "falls back to / for unsafe return_to values", %{conn: conn} do
    for unsafe <- ["https://evil.example", "//evil.example", "/\\evil"] do
      conn =
        conn
        |> recycle()
        |> post(~p"/terms/accept", %{
          "terms_accepted" => "true",
          "return_to" => unsafe
        })

      assert redirected_to(conn) == "/"
    end
  end
end
