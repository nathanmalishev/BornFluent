defmodule LanguageAppWeb.TagsLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.Tag

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab/tags")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders the empty state, new tag form, and back link", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      assert has_element?(view, "#tags-page")
      assert has_element?(view, "#tags-back-link[href='/vocab']")
      assert has_element?(view, "#tag-new-form")
      assert has_element?(view, "#tags-empty")
      assert has_element?(view, "#tags-count", "0")
      refute has_element?(view, "#tags-list")
    end

    test "creates a tag and lists it", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      view
      |> form("#tag-new-form", %{"tag" => %{"name" => "  Lesson 1  "}})
      |> render_submit()

      tag = Repo.get_by!(Tag, user_id: user.id, name: "Lesson 1")
      assert has_element?(view, "#tag-row-#{tag.id}")
      assert has_element?(view, "#tag-name-#{tag.id}", "Lesson 1")
      assert has_element?(view, "#tags-count", "1")
      refute has_element?(view, "#tags-empty")
      assert has_element?(view, "#flash-info", "Created tag \"Lesson 1\".")
    end

    test "shows the number of words and due words for each tag", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, empty} = Vocabulary.create_tag(user.id, "Empty")

      for word <- ["苹果", "香蕉"] do
        entry = dictionary_entry_fixture(%{simplified: word})
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
        {:ok, _} = Vocabulary.add_word_tag(user.id, entry.id, food.id)
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      assert view |> element("#tag-row-#{food.id}") |> render() =~ "2 words"
      assert view |> element("#tag-row-#{food.id}") |> render() =~ "2 due"
      assert view |> element("#tag-row-#{empty.id}") |> render() =~ "No words"
      assert view |> element("#tag-row-#{empty.id}") |> render() =~ "Nothing due"
    end

    test "rejects blank and duplicate tag names", %{conn: conn, user: user} do
      {:ok, _food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      view
      |> form("#tag-new-form", %{"tag" => %{"name" => "Food"}})
      |> render_submit()

      assert has_element?(view, "#tag-new-form", "has already been taken")
      assert has_element?(view, "#flash-error", "Could not create that tag.")
      assert has_element?(view, "#tags-count", "1")

      view
      |> form("#tag-new-form", %{"tag" => %{"name" => "   "}})
      |> render_submit()

      assert has_element?(view, "#tag-new-form", "can't be blank")
      assert has_element?(view, "#tags-count", "1")
      assert length(Vocabulary.list_tags(user.id)) == 1
    end

    test "edits a tag name through a URL-driven edit form that restores on reload", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      assert has_element?(view, "#tag-name-#{food.id}", "Food")
      view |> element("#tag-edit-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/tags?edit=#{food.id}")
      assert has_element?(view, "#tag-edit-form-#{food.id}")
      assert has_element?(view, "#tag-edit-name-#{food.id}[value='Food']")

      # Reloading the URL restores the rename form for the same tag.
      {:ok, reloaded, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/tags?edit=#{food.id}")

      assert has_element?(reloaded, "#tag-edit-form-#{food.id}")
      assert has_element?(reloaded, "#tag-edit-name-#{food.id}[value='Food']")

      reloaded
      |> form("#tag-edit-form-#{food.id}", %{"tag" => %{"name" => "  Meals  "}})
      |> render_submit()

      assert_patch(reloaded, ~p"/vocab/tags")
      assert Vocabulary.get_tag(user.id, food.id).name == "Meals"
      assert has_element?(reloaded, "#tag-name-#{food.id}", "Meals")
      refute has_element?(reloaded, "#tag-edit-form-#{food.id}")
      assert has_element?(reloaded, "#flash-info", "Renamed tag to \"Meals\".")
    end

    test "cancels an edit and returns to the list", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/tags?edit=#{food.id}")

      view |> element("#tag-cancel-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/tags")
      refute has_element?(view, "#tag-edit-form-#{food.id}")
      assert has_element?(view, "#tag-name-#{food.id}", "Food")
    end

    test "shows validation errors and keeps the edit form on an invalid rename", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _travel} = Vocabulary.create_tag(user.id, "Travel")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/tags?edit=#{food.id}")

      view
      |> form("#tag-edit-form-#{food.id}", %{"tag" => %{"name" => "Travel"}})
      |> render_submit()

      assert has_element?(view, "#tag-edit-form-#{food.id}", "has already been taken")
      assert has_element?(view, "#flash-error", "Could not rename that tag.")
      assert has_element?(view, "#tag-edit-form-#{food.id}")

      view
      |> form("#tag-edit-form-#{food.id}", %{"tag" => %{"name" => "   "}})
      |> render_submit()

      assert has_element?(view, "#tag-edit-form-#{food.id}", "can't be blank")
      assert Vocabulary.get_tag(user.id, food.id).name == "Food"
    end

    test "removes a tag and leaves words with their other tags", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, class} = Vocabulary.create_tag(user.id, "Class 5")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry.id, [food.id, class.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")

      view |> element("#tag-delete-#{food.id}") |> render_click()

      assert Repo.get(Tag, food.id) == nil
      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert Enum.map(progress.tags, & &1.id) == [class.id]
      refute has_element?(view, "#tag-row-#{food.id}")
      assert has_element?(view, "#tag-row-#{class.id}")
      assert has_element?(view, "#flash-info", "Removed \"Food\".")
    end

    test "removing the tag being edited returns to the canonical URL", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/tags?edit=#{food.id}")

      view |> element("#tag-delete-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/tags")
      refute has_element?(view, "#tag-edit-form-#{food.id}")
      assert has_element?(view, "#tags-empty")
    end

    test "canonicalizes invalid, foreign, and missing edit params", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_tag(other.id, "Foreign")

      for bad <- [to_string(foreign.id), "999999", "food", "0"] do
        assert {:error, {:live_redirect, %{to: "/vocab/tags"}}} =
                 conn |> log_in_user(user) |> live(~p"/vocab/tags?edit=#{bad}")
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tags")
      assert has_element?(view, "#tags-page")
      refute render(view) =~ "tag-edit-form-"
    end

    test "legacy categories route canonicalizes to tags", %{conn: conn, user: user} do
      assert {:error, {:live_redirect, %{to: "/vocab/tags"}}} =
               conn |> log_in_user(user) |> live(~p"/vocab/categories")
    end

    test "keeps patch targets inside the /zh live session", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/zh/vocab/tags")

      assert has_element?(view, "#tags-back-link[href='/zh/vocab']")
      view |> element("#tag-edit-#{food.id}") |> render_click()
      edit_path = assert_patch(view)
      assert edit_path == "/zh/vocab/tags?edit=#{food.id}"

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(edit_path)
      assert has_element?(reloaded, "#tag-edit-form-#{food.id}")

      reloaded |> element("#tag-cancel-#{food.id}") |> render_click()
      assert_patch(reloaded, "/zh/vocab/tags")

      assert {:error, {:live_redirect, %{to: "/zh/vocab/tags"}}} =
               conn |> log_in_user(user) |> live("/zh/vocab/categories")
    end
  end
end
