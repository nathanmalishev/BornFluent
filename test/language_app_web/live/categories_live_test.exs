defmodule LanguageAppWeb.CategoriesLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.Category

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab/categories")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders the empty state, new category form, and back link", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      assert has_element?(view, "#categories-page")
      assert has_element?(view, "#categories-back-link[href='/vocab']")
      assert has_element?(view, "#category-new-form")
      assert has_element?(view, "#categories-empty")
      assert has_element?(view, "#categories-count", "0")
      refute has_element?(view, "#categories-list")
    end

    test "creates a category and lists it", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      view
      |> form("#category-new-form", %{"category" => %{"name" => "  Lesson 1  "}})
      |> render_submit()

      category = Repo.get_by!(Category, user_id: user.id, name: "Lesson 1")
      assert has_element?(view, "#category-row-#{category.id}")
      assert has_element?(view, "#category-name-#{category.id}", "Lesson 1")
      assert has_element?(view, "#categories-count", "1")
      refute has_element?(view, "#categories-empty")
      assert has_element?(view, "#flash-info", "Created \"Lesson 1\".")
    end

    test "shows the number of words in each category", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")
      {:ok, empty} = Vocabulary.create_category(user.id, "Empty")

      for word <- ["苹果", "香蕉"] do
        entry = dictionary_entry_fixture(%{simplified: word})
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

        Vocabulary.get_user_progress(user.id, entry.id)
        |> Ecto.Changeset.change(category_id: food.id)
        |> Repo.update!()
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      assert view |> element("#category-row-#{food.id}") |> render() =~ "2 words"
      assert view |> element("#category-row-#{empty.id}") |> render() =~ "No words"
    end

    test "rejects blank and duplicate category names", %{conn: conn, user: user} do
      {:ok, _food} = Vocabulary.create_category(user.id, "Food")
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      view
      |> form("#category-new-form", %{"category" => %{"name" => "Food"}})
      |> render_submit()

      assert has_element?(view, "#category-new-form", "has already been taken")
      assert has_element?(view, "#flash-error", "Could not create that category.")
      assert has_element?(view, "#categories-count", "1")

      view
      |> form("#category-new-form", %{"category" => %{"name" => "   "}})
      |> render_submit()

      assert has_element?(view, "#category-new-form", "can't be blank")
      assert has_element?(view, "#categories-count", "1")
      assert length(Vocabulary.list_categories(user.id)) == 1
    end

    test "edits a category name through a URL-driven edit form that restores on reload", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      assert has_element?(view, "#category-name-#{food.id}", "Food")
      view |> element("#category-edit-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/categories?edit=#{food.id}")
      assert has_element?(view, "#category-edit-form-#{food.id}")
      assert has_element?(view, "#category-edit-name-#{food.id}[value='Food']")

      # Reloading the URL restores the rename form for the same category.
      {:ok, reloaded, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/categories?edit=#{food.id}")

      assert has_element?(reloaded, "#category-edit-form-#{food.id}")
      assert has_element?(reloaded, "#category-edit-name-#{food.id}[value='Food']")

      reloaded
      |> form("#category-edit-form-#{food.id}", %{"category" => %{"name" => "  Meals  "}})
      |> render_submit()

      assert_patch(reloaded, ~p"/vocab/categories")
      assert Vocabulary.get_category(user.id, food.id).name == "Meals"
      assert has_element?(reloaded, "#category-name-#{food.id}", "Meals")
      refute has_element?(reloaded, "#category-edit-form-#{food.id}")
      assert has_element?(reloaded, "#flash-info", "Renamed category to \"Meals\".")
    end

    test "cancels an edit and returns to the list", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/categories?edit=#{food.id}")

      view |> element("#category-cancel-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/categories")
      refute has_element?(view, "#category-edit-form-#{food.id}")
      assert has_element?(view, "#category-name-#{food.id}", "Food")
    end

    test "shows validation errors and keeps the edit form on an invalid rename", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")
      {:ok, _travel} = Vocabulary.create_category(user.id, "Travel")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/categories?edit=#{food.id}")

      view
      |> form("#category-edit-form-#{food.id}", %{"category" => %{"name" => "Travel"}})
      |> render_submit()

      assert has_element?(view, "#category-edit-form-#{food.id}", "has already been taken")
      assert has_element?(view, "#flash-error", "Could not rename that category.")
      assert has_element?(view, "#category-edit-form-#{food.id}")

      view
      |> form("#category-edit-form-#{food.id}", %{"category" => %{"name" => "   "}})
      |> render_submit()

      assert has_element?(view, "#category-edit-form-#{food.id}", "can't be blank")
      assert Vocabulary.get_category(user.id, food.id).name == "Food"
    end

    test "removes a category and leaves its words uncategorized", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      Vocabulary.get_user_progress(user.id, entry.id)
      |> Ecto.Changeset.change(category_id: food.id)
      |> Repo.update!()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")

      view |> element("#category-delete-#{food.id}") |> render_click()

      assert Repo.get(Category, food.id) == nil
      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress.category_id == nil
      refute has_element?(view, "#category-row-#{food.id}")
      assert has_element?(view, "#categories-empty")
      assert has_element?(view, "#flash-info", "Removed \"Food\".")
    end

    test "removing the category being edited returns to the canonical URL", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/categories?edit=#{food.id}")

      view |> element("#category-delete-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab/categories")
      refute has_element?(view, "#category-edit-form-#{food.id}")
      assert has_element?(view, "#categories-empty")
    end

    test "canonicalizes invalid, foreign, and missing edit params", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_category(other.id, "Foreign")

      for bad <- [to_string(foreign.id), "999999", "food", "0"] do
        assert {:error, {:live_redirect, %{to: "/vocab/categories"}}} =
                 conn |> log_in_user(user) |> live(~p"/vocab/categories?edit=#{bad}")
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/categories")
      assert has_element?(view, "#categories-page")
      refute render(view) =~ "category-edit-form-"
    end
  end
end
