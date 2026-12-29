defmodule LanguageAppWeb.CategoriesLive do
  @moduledoc """
  Vocabulary category management (`/vocab/categories`), requires authentication.

  Lets the signed-in user create, rename, and remove their vocabulary
  categories. Removing a category keeps its words and moves them to
  uncategorized.

  The row currently being renamed is URL/query-param driven via `?edit=<id>`
  and restored through `handle_params/3`, so reloading or reconnecting restores
  the same rename form. Invalid, foreign, or missing ids canonicalize back to
  `/vocab/categories`.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.Category

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Categories")
      |> assign(:noindex, true)
      |> assign(:edit_id, nil)
      |> assign(:edit_form, nil)
      |> assign(:new_form, new_category_form(%{}))
      |> load_category_data()

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    socket = load_category_data(socket)
    edit_param = Map.get(params, "edit")
    edit_id = parse_id(edit_param)

    cond do
      edit_param in [nil, ""] ->
        {:noreply, socket |> assign(:edit_id, nil) |> assign(:edit_form, nil)}

      edit_id == nil ->
        {:noreply, canonicalize(socket)}

      true ->
        case Enum.find(socket.assigns.categories, &(&1.id == edit_id)) do
          nil ->
            {:noreply, canonicalize(socket)}

          %Category{} = category ->
            form = category_form(category, %{"name" => category.name})

            {:noreply,
             socket
             |> assign(:edit_id, edit_id)
             |> assign(:edit_form, form)}
        end
    end
  end

  def handle_event("validate_new_category", %{"category" => params}, socket)
      when is_map(params) do
    changeset = Vocabulary.change_category(%Category{}, params)
    {:noreply, assign(socket, :new_form, to_form(changeset, as: :category))}
  end

  def handle_event("validate_new_category", _params, socket), do: {:noreply, socket}

  def handle_event("create_category", %{"category" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user
    name = params |> Map.get("name", "") |> to_string()

    case Vocabulary.create_category(user.id, name) do
      {:ok, category} ->
        socket =
          socket
          |> assign(:new_form, new_category_form(%{}))
          |> load_category_data()
          |> put_flash(:info, gettext("Created \"%{name}\".", name: category.name))

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:new_form, to_form(changeset, as: :category))
         |> put_flash(:error, gettext("Could not create that category."))}
    end
  end

  def handle_event("create_category", _params, socket), do: {:noreply, socket}

  def handle_event("validate_edit_category", %{"category" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user

    with edit_id when is_integer(edit_id) <- socket.assigns.edit_id,
         %Category{} = category <- Vocabulary.get_category(user.id, edit_id) do
      changeset = Vocabulary.change_category(category, params)
      {:noreply, assign(socket, :edit_form, to_form(changeset, as: :category))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("validate_edit_category", _params, socket), do: {:noreply, socket}

  def handle_event("rename_category", %{"category" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user

    case socket.assigns.edit_id do
      edit_id when is_integer(edit_id) ->
        case Vocabulary.update_category(user.id, edit_id, params) do
          {:ok, category} ->
            socket =
              socket
              |> assign(:edit_id, nil)
              |> assign(:edit_form, nil)
              |> load_category_data()
              |> put_flash(
                :info,
                gettext("Renamed category to \"%{name}\".", name: category.name)
              )
              |> push_patch(to: categories_path(socket.assigns.language_code))

            {:noreply, socket}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply,
             socket
             |> assign(:edit_form, to_form(changeset, as: :category))
             |> put_flash(:error, gettext("Could not rename that category."))}

          {:error, :not_found} ->
            {:noreply,
             socket
             |> assign(:edit_id, nil)
             |> assign(:edit_form, nil)
             |> put_flash(:error, gettext("That category is no longer available."))
             |> push_patch(to: categories_path(socket.assigns.language_code))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("rename_category", _params, socket), do: {:noreply, socket}

  def handle_event("delete_category", %{"id" => id_param}, socket) do
    user = socket.assigns.current_user

    with {id, ""} <- Integer.parse(to_string(id_param)),
         {:ok, category} <- Vocabulary.delete_category(user.id, id) do
      editing_deleted? = socket.assigns.edit_id == id
      socket = load_category_data(socket)

      socket =
        if editing_deleted? do
          socket
          |> assign(:edit_id, nil)
          |> assign(:edit_form, nil)
          |> push_patch(to: categories_path(socket.assigns.language_code))
        else
          socket
        end

      {:noreply,
       put_flash(
         socket,
         :info,
         gettext("Removed \"%{name}\". Its words are now uncategorized.",
           name: category.name
         )
       )}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("That category is no longer available."))}
    end
  end

  def handle_event("delete_category", _params, socket), do: {:noreply, socket}

  defp categories_path(language_code), do: language_path(language_code, "/vocab/categories")

  defp canonicalize(socket) do
    socket
    |> assign(:edit_id, nil)
    |> assign(:edit_form, nil)
    |> push_patch(to: categories_path(socket.assigns.language_code), replace: true)
  end

  defp load_category_data(socket) do
    user = socket.assigns.current_user
    categories = Vocabulary.list_categories(user.id)

    word_counts =
      user.id
      |> Vocabulary.list_saved_words(status: :all)
      |> Enum.frequencies_by(& &1.category_id)

    assign(socket, categories: categories, word_counts: word_counts)
  end

  defp new_category_form(params) do
    changeset = Vocabulary.change_category(%Category{}, params)
    to_form(changeset, as: :category)
  end

  defp category_form(category, params) do
    changeset = Vocabulary.change_category(category, params)
    to_form(changeset, as: :category)
  end

  defp parse_id(value) when is_integer(value), do: value

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp parse_id(_value), do: nil

  defp word_count_label(0), do: gettext("No words")
  defp word_count_label(1), do: gettext("1 word")
  defp word_count_label(count), do: gettext("%{count} words", count: count)

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:vocab}
    >
      <div id="categories-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Vocabulary")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Categories")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext("Create, rename, or remove categories to keep your words organized.")}
            </p>
          </div>
          <.link
            id="categories-back-link"
            navigate={language_path(@language, ~p"/vocab")}
            class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-base-300 bg-base-200/60 px-3.5 py-2 text-sm font-semibold text-base-content/80 transition-all duration-150 hover:border-primary/40 hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-left" class="size-4" />
            {gettext("Vocabulary")}
          </.link>
        </header>

        <section
          id="category-new-panel"
          class="rounded-3xl border border-primary/25 bg-base-200/60 p-5 shadow-sm"
        >
          <div class="flex items-start gap-3">
            <div class="flex size-10 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-folder-plus" class="size-5" />
            </div>
            <div class="min-w-0">
              <h2 class="text-base font-semibold tracking-tight">{gettext("New category")}</h2>
              <p class="mt-0.5 text-sm text-base-content/65">
                {gettext("Group related words together, then filter or review by category.")}
              </p>
            </div>
          </div>

          <.form
            for={@new_form}
            id="category-new-form"
            phx-change="validate_new_category"
            phx-submit="create_category"
            class="mt-4 flex flex-col gap-3 sm:flex-row sm:items-start"
          >
            <div class="min-w-0 flex-1">
              <.input
                field={@new_form[:name]}
                type="text"
                id="category-new-name"
                label={gettext("Category name")}
                placeholder={gettext("e.g. Lesson 1")}
                maxlength="40"
                autocomplete="off"
                class="w-full input bg-base-100/60"
              />
            </div>
            <button
              id="category-create-submit"
              type="submit"
              class="inline-flex min-h-12 shrink-0 items-center justify-center gap-1.5 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary sm:mt-6"
            >
              <.icon name="hero-plus" class="size-5" />
              {gettext("Create")}
            </button>
          </.form>
        </section>

        <section id="categories-list-section" class="space-y-3">
          <div class="flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
              {gettext("Your categories")}
            </h2>
            <span
              id="categories-count"
              class="rounded-full bg-base-300/60 px-2 py-0.5 text-xs font-semibold tabular-nums text-base-content/60"
            >
              {length(@categories)}
            </span>
          </div>

          <div
            :if={@categories == []}
            id="categories-empty"
            class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
          >
            <div class="mx-auto flex size-12 items-center justify-center rounded-2xl bg-base-300/50 text-base-content/50">
              <.icon name="hero-folder" class="size-6" />
            </div>
            <p class="mt-3 text-sm font-medium text-base-content/80">
              {gettext("No categories yet")}
            </p>
            <p class="mt-1 text-sm text-base-content/60">
              {gettext("Create one above, or add a new category while importing words.")}
            </p>
          </div>

          <div :if={@categories != []} id="categories-list" class="space-y-3">
            <%= for category <- @categories do %>
              <article
                id={"category-row-#{category.id}"}
                class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm transition-colors duration-150 hover:border-primary/35 hover:bg-base-200/80"
              >
                <%= if @edit_id == category.id do %>
                  <.form
                    for={@edit_form}
                    id={"category-edit-form-#{category.id}"}
                    phx-change="validate_edit_category"
                    phx-submit="rename_category"
                    class="space-y-3"
                  >
                    <.input
                      field={@edit_form[:name]}
                      type="text"
                      id={"category-edit-name-#{category.id}"}
                      label={gettext("Category name")}
                      maxlength="40"
                      autocomplete="off"
                      class="w-full input bg-base-100/60"
                    />
                    <div class="flex flex-wrap items-center gap-2">
                      <button
                        id={"category-save-#{category.id}"}
                        type="submit"
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        <.icon name="hero-check" class="size-4" />
                        {gettext("Save")}
                      </button>
                      <.link
                        id={"category-cancel-#{category.id}"}
                        patch={categories_path(@language_code)}
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        {gettext("Cancel")}
                      </.link>
                      <button
                        id={"category-delete-#{category.id}"}
                        type="button"
                        phx-click="delete_category"
                        phx-value-id={category.id}
                        data-confirm={
                          gettext(
                            "Remove \"%{name}\"? Its words will become uncategorized.",
                            name: category.name
                          )
                        }
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-rose-500/30 bg-rose-500/10 px-3 py-1.5 text-xs font-semibold text-rose-700 transition-colors hover:bg-rose-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-rose-500 dark:text-rose-300"
                      >
                        <.icon name="hero-trash" class="size-3.5" />
                        {gettext("Remove")}
                      </button>
                    </div>
                  </.form>
                <% else %>
                  <div class="flex flex-wrap items-start justify-between gap-3">
                    <div class="min-w-0 flex-1">
                      <p
                        id={"category-name-#{category.id}"}
                        class="truncate text-base font-semibold tracking-tight"
                      >
                        {category.name}
                      </p>
                      <p
                        id={"category-word-count-#{category.id}"}
                        class="mt-0.5 text-xs text-base-content/55"
                      >
                        {word_count_label(Map.get(@word_counts, category.id, 0))}
                      </p>
                    </div>
                    <div class="flex shrink-0 items-center gap-1.5">
                      <.link
                        id={"category-edit-#{category.id}"}
                        patch={language_path(@language, ~p"/vocab/categories?edit=#{category.id}")}
                        aria-label={gettext("Rename %{name}", name: category.name)}
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-primary/30 bg-primary/10 px-3 py-1.5 text-xs font-semibold text-primary transition-colors hover:bg-primary/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        <.icon name="hero-pencil-square" class="size-3.5" />
                        {gettext("Rename")}
                      </.link>
                      <button
                        id={"category-delete-#{category.id}"}
                        type="button"
                        phx-click="delete_category"
                        phx-value-id={category.id}
                        data-confirm={
                          gettext(
                            "Remove \"%{name}\"? Its words will become uncategorized.",
                            name: category.name
                          )
                        }
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-rose-500/30 bg-rose-500/10 px-3 py-1.5 text-xs font-semibold text-rose-700 transition-colors hover:bg-rose-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-rose-500 dark:text-rose-300"
                      >
                        <.icon name="hero-trash" class="size-3.5" />
                        {gettext("Remove")}
                      </button>
                    </div>
                  </div>
                <% end %>
              </article>
            <% end %>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
