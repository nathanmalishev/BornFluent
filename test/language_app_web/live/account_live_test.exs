defmodule LanguageAppWeb.AccountLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Library, Vocabulary}

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/account")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture(%{username: "mei_learner"})}
    end

    test "shows profile, usage stats, and the logout form", %{conn: conn, user: user} do
      known = dictionary_entry_fixture()
      {:ok, _} = Vocabulary.mark_word(user.id, known.id, "known")

      practice = dictionary_entry_fixture()
      {:ok, _} = Vocabulary.mark_word(user.id, practice.id, "needs_practice")

      completed_story = story_fixture(%{status: "published", hsk_level: 2})
      in_progress_story = story_fixture(%{status: "published", hsk_level: 1})

      {:ok, _} =
        Library.update_user_story_progress(user.id, completed_story.id, %{
          percent_complete: 100.0,
          completed_at: DateTime.utc_now()
        })

      {:ok, _} =
        Library.update_user_story_progress(user.id, in_progress_story.id, %{
          percent_complete: 45.0
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/account")

      assert has_element?(view, "#account-page")
      assert view |> element("#account-username") |> render() =~ "mei_learner"
      assert view |> element("#account-avatar") |> render() =~ "M"
      assert has_element?(view, "#account-member-since")

      assert view |> element("#account-words-saved") |> render() =~ "2"
      assert view |> element("#account-words-known") |> render() =~ "1"
      assert view |> element("#account-stories-completed") |> render() =~ "1"
      assert view |> element("#account-stories-in-progress") |> render() =~ "1"

      assert has_element?(view, "#account-settings-link[href='/settings']")
      assert has_element?(view, "#account-vocab-link[href='/vocab']")

      assert has_element?(view, "#logout-form[action='/users/log-out']")
      assert has_element?(view, "#logout-form input[name='_csrf_token']")
      assert has_element?(view, "#logout-form input[name='_method'][value='delete']")
      assert has_element?(view, "#logout-button")
      assert has_element?(view, "#nav-account[href='/account']")
    end

    test "shows zero stats for a brand new account", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/account")

      assert has_element?(view, "#account-words-saved", "0")
      assert has_element?(view, "#account-words-known", "0")
      assert has_element?(view, "#account-stories-completed", "0")
      assert has_element?(view, "#account-stories-in-progress", "0")
    end
  end
end
