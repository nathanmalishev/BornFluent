defmodule LanguageAppWeb.TagsLive do
  @moduledoc """
  Vocabulary tag management (`/vocab/tags`), requires authentication.

  Lets the signed-in user create, rename, and remove vocabulary tags. Removing a
  tag keeps its words and removes only that tag from them (words may keep other
  tags). The legacy `/vocab/categories` route canonicalizes here.

  The row currently being renamed is URL/query-param driven via `?edit=<id>` and
  restored through `handle_params/3`, so reloading or reconnecting restores the
  same rename form. Invalid, foreign, or missing ids canonicalize back to
  `/vocab/tags`.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents, only: [tag_chip_class: 1]

  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.Tag

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Tags")
      |> assign(:noindex, true)
      |> assign(:edit_id, nil)
      |> assign(:edit_form, nil)
      |> assign(:new_form, new_tag_form(%{}))
      |> assign(:route_prefix, "")
      |> assign(:tags, [])
      |> assign(:word_counts, %{})
      |> assign(:due_counts, %{})
      |> assign(:tagged_words_count, 0)
      |> assign(:total_words_count, 0)
      |> load_tag_data()

    {:ok, socket}
  end

  def handle_params(params, uri, socket) do
    prefix = route_prefix(URI.parse(uri).path || "/")

    cond do
      socket.assigns.live_action == :legacy ->
        {:noreply,
         socket
         |> assign(:route_prefix, prefix)
         |> assign(:edit_id, nil)
         |> assign(:edit_form, nil)
         |> push_patch(
           to: tags_path(socket.assigns.language_code, prefix),
           replace: true
         )}

      true ->
        socket = load_tag_data(assign(socket, :route_prefix, prefix))
        edit_param = Map.get(params, "edit")
        edit_id = parse_id(edit_param)

        cond do
          edit_param in [nil, ""] ->
            {:noreply, socket |> assign(:edit_id, nil) |> assign(:edit_form, nil)}

          edit_id == nil ->
            {:noreply, canonicalize(socket)}

          true ->
            case Enum.find(socket.assigns.tags, &(&1.id == edit_id)) do
              nil ->
                {:noreply, canonicalize(socket)}

              %Tag{} = tag ->
                form = tag_form(tag, %{"name" => tag.name})

                {:noreply,
                 socket
                 |> assign(:edit_id, edit_id)
                 |> assign(:edit_form, form)}
            end
        end
    end
  end

  def handle_event("validate_new_tag", %{"tag" => params}, socket)
      when is_map(params) do
    changeset = Vocabulary.change_tag(%Tag{}, params)
    {:noreply, assign(socket, :new_form, to_form(changeset, as: :tag))}
  end

  def handle_event("validate_new_tag", _params, socket), do: {:noreply, socket}

  def handle_event("create_tag", %{"tag" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user
    name = params |> Map.get("name", "") |> to_string()

    case Vocabulary.create_tag(user.id, name) do
      {:ok, tag} ->
        socket =
          socket
          |> assign(:new_form, new_tag_form(%{}))
          |> load_tag_data()
          |> put_flash(:info, gettext("Created tag \"%{name}\".", name: tag.name))

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:new_form, to_form(changeset, as: :tag))
         |> put_flash(:error, gettext("Could not create that tag."))}
    end
  end

  def handle_event("create_tag", _params, socket), do: {:noreply, socket}

  def handle_event("validate_edit_tag", %{"tag" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user

    with edit_id when is_integer(edit_id) <- socket.assigns.edit_id,
         %Tag{} = tag <- Vocabulary.get_tag(user.id, edit_id) do
      changeset = Vocabulary.change_tag(tag, params)
      {:noreply, assign(socket, :edit_form, to_form(changeset, as: :tag))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("validate_edit_tag", _params, socket), do: {:noreply, socket}

  def handle_event("rename_tag", %{"tag" => params}, socket)
      when is_map(params) do
    user = socket.assigns.current_user

    case socket.assigns.edit_id do
      edit_id when is_integer(edit_id) ->
        case Vocabulary.update_tag(user.id, edit_id, params) do
          {:ok, tag} ->
            socket =
              socket
              |> assign(:edit_id, nil)
              |> assign(:edit_form, nil)
              |> load_tag_data()
              |> put_flash(:info, gettext("Renamed tag to \"%{name}\".", name: tag.name))
              |> push_patch(
                to: tags_path(socket.assigns.language_code, socket.assigns.route_prefix)
              )

            {:noreply, socket}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply,
             socket
             |> assign(:edit_form, to_form(changeset, as: :tag))
             |> put_flash(:error, gettext("Could not rename that tag."))}

          {:error, :not_found} ->
            {:noreply,
             socket
             |> assign(:edit_id, nil)
             |> assign(:edit_form, nil)
             |> put_flash(:error, gettext("That tag is no longer available."))
             |> push_patch(
               to: tags_path(socket.assigns.language_code, socket.assigns.route_prefix)
             )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("rename_tag", _params, socket), do: {:noreply, socket}

  def handle_event("delete_tag", %{"id" => id_param}, socket) do
    user = socket.assigns.current_user

    with {id, ""} <- Integer.parse(to_string(id_param)),
         {:ok, tag} <- Vocabulary.delete_tag(user.id, id) do
      editing_deleted? = socket.assigns.edit_id == id
      socket = load_tag_data(socket)

      socket =
        if editing_deleted? do
          socket
          |> assign(:edit_id, nil)
          |> assign(:edit_form, nil)
          |> push_patch(to: tags_path(socket.assigns.language_code, socket.assigns.route_prefix))
        else
          socket
        end

      {:noreply,
       put_flash(
         socket,
         :info,
         gettext("Removed \"%{name}\". Its words keep their other tags.", name: tag.name)
       )}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("That tag is no longer available."))}
    end
  end

  def handle_event("delete_tag", _params, socket), do: {:noreply, socket}

  defp tags_path(language_code, prefix, params \\ %{}) do
    path = route_language_path(prefix, language_code, ~p"/vocab/tags")

    case URI.encode_query(params) do
      "" -> path
      query -> path <> "?" <> query
    end
  end

  defp canonicalize(socket) do
    socket
    |> assign(:edit_id, nil)
    |> assign(:edit_form, nil)
    |> push_patch(
      to: tags_path(socket.assigns.language_code, socket.assigns.route_prefix),
      replace: true
    )
  end

  defp load_tag_data(socket) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code
    tags = Vocabulary.list_tags(user.id)

    saved_words =
      Vocabulary.list_saved_words(user.id, status: :all, language: language_code)

    word_counts =
      Enum.reduce(saved_words, %{}, fn progress, acc ->
        Enum.reduce(progress.tags, acc, fn tag, acc ->
          Map.update(acc, tag.id, 1, &(&1 + 1))
        end)
      end)

    due_counts =
      user.id
      |> Vocabulary.due_tag_counts(language: language_code)
      |> Map.get(:tags, %{})

    tagged_words_count = Enum.count(saved_words, &(&1.tags != []))

    assign(socket,
      tags: tags,
      word_counts: word_counts,
      due_counts: due_counts,
      tagged_words_count: tagged_words_count,
      total_words_count: length(saved_words)
    )
  end

  defp new_tag_form(params) do
    changeset = Vocabulary.change_tag(%Tag{}, params)
    to_form(changeset, as: :tag)
  end

  defp tag_form(tag, params) do
    changeset = Vocabulary.change_tag(tag, params)
    to_form(changeset, as: :tag)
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

  defp due_count_label(0), do: gettext("Nothing due")
  defp due_count_label(1), do: gettext("1 due")
  defp due_count_label(count), do: gettext("%{count} due", count: count)

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:vocab}
    >
      <div id="tags-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Vocabulary")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Tags")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext(
                "Tag words by class, topic, teacher, or anything else — then combine tags in review."
              )}
            </p>
          </div>
          <.link
            id="tags-back-link"
            navigate={route_language_path(@route_prefix, @language, ~p"/vocab")}
            class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-base-300 bg-base-200/60 px-3.5 py-2 text-sm font-semibold text-base-content/80 transition-all duration-150 hover:border-primary/40 hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-left" class="size-4" />
            {gettext("Vocabulary")}
          </.link>
        </header>

        <section
          id="tag-new-panel"
          class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/10 via-base-200/70 to-base-200/40 p-5 shadow-sm"
        >
          <div class="flex items-start gap-3">
            <div class="flex size-10 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-tag" class="size-5" />
            </div>
            <div class="min-w-0">
              <h2 class="text-base font-semibold tracking-tight">{gettext("New tag")}</h2>
              <p class="mt-0.5 text-sm text-base-content/65">
                {gettext(
                  "A word can have as many tags as you like. Create tags once and reuse them everywhere."
                )}
              </p>
            </div>
          </div>

          <.form
            for={@new_form}
            id="tag-new-form"
            phx-change="validate_new_tag"
            phx-submit="create_tag"
            class="mt-4 flex flex-col gap-3 sm:flex-row sm:items-start"
          >
            <div class="min-w-0 flex-1">
              <.input
                field={@new_form[:name]}
                type="text"
                id="tag-new-name"
                label={gettext("Tag name")}
                placeholder={gettext("e.g. Class 5 or Teacher Mary")}
                maxlength="40"
                autocomplete="off"
                class="w-full input bg-base-100/60"
              />
            </div>
            <button
              id="tag-create-submit"
              type="submit"
              class="inline-flex min-h-12 shrink-0 items-center justify-center gap-1.5 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary sm:mt-6"
            >
              <.icon name="hero-plus" class="size-5" />
              {gettext("Create")}
            </button>
          </.form>
        </section>

        <section
          id="tags-summary"
          class="grid grid-cols-2 gap-3 rounded-2xl border border-base-300/60 bg-base-200/40 p-3.5"
        >
          <div class="flex items-center gap-2.5">
            <span class="flex size-9 shrink-0 items-center justify-center rounded-xl bg-violet-500/12 text-violet-700 dark:text-violet-300">
              <.icon name="hero-tag" class="size-4.5" />
            </span>
            <div class="min-w-0">
              <p class="text-lg font-semibold leading-tight tabular-nums">{length(@tags)}</p>
              <p class="truncate text-[0.68rem] font-medium uppercase tracking-wider text-base-content/50">
                {gettext("Tags")}
              </p>
            </div>
          </div>
          <div class="flex items-center gap-2.5">
            <span class="flex size-9 shrink-0 items-center justify-center rounded-xl bg-sky-500/12 text-sky-700 dark:text-sky-300">
              <.icon name="hero-bookmark" class="size-4.5" />
            </span>
            <div class="min-w-0">
              <p class="text-lg font-semibold leading-tight tabular-nums">
                {@tagged_words_count}<span class="text-sm font-medium text-base-content/45">/{@total_words_count}</span>
              </p>
              <p class="truncate text-[0.68rem] font-medium uppercase tracking-wider text-base-content/50">
                {gettext("Tagged words")}
              </p>
            </div>
          </div>
        </section>

        <section id="tags-list-section" class="space-y-3">
          <div class="flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
              {gettext("Your tags")}
            </h2>
            <span
              id="tags-count"
              class="rounded-full bg-base-300/60 px-2 py-0.5 text-xs font-semibold tabular-nums text-base-content/60"
            >
              {length(@tags)}
            </span>
          </div>

          <div
            :if={@tags == []}
            id="tags-empty"
            class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
          >
            <div class="mx-auto flex size-12 items-center justify-center rounded-2xl bg-violet-500/10 text-violet-600 dark:text-violet-300">
              <.icon name="hero-tag" class="size-6" />
            </div>
            <p class="mt-3 text-sm font-medium text-base-content/80">
              {gettext("No tags yet")}
            </p>
            <p class="mt-1 text-sm text-base-content/60">
              {gettext("Create one above, or add a new tag while importing words.")}
            </p>
          </div>

          <div :if={@tags != []} id="tags-list" class="grid gap-3 sm:grid-cols-2">
            <%= for tag <- @tags do %>
              <article
                id={"tag-row-#{tag.id}"}
                class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/35 hover:bg-base-200/80 hover:shadow-md"
              >
                <%= if @edit_id == tag.id do %>
                  <.form
                    for={@edit_form}
                    id={"tag-edit-form-#{tag.id}"}
                    phx-change="validate_edit_tag"
                    phx-submit="rename_tag"
                    class="space-y-3"
                  >
                    <.input
                      field={@edit_form[:name]}
                      type="text"
                      id={"tag-edit-name-#{tag.id}"}
                      label={gettext("Tag name")}
                      maxlength="40"
                      autocomplete="off"
                      class="w-full input bg-base-100/60"
                    />
                    <div class="flex flex-wrap items-center gap-2">
                      <button
                        id={"tag-save-#{tag.id}"}
                        type="submit"
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        <.icon name="hero-check" class="size-4" />
                        {gettext("Save")}
                      </button>
                      <.link
                        id={"tag-cancel-#{tag.id}"}
                        patch={tags_path(@language_code, @route_prefix)}
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        {gettext("Cancel")}
                      </.link>
                      <button
                        id={"tag-delete-#{tag.id}"}
                        type="button"
                        phx-click="delete_tag"
                        phx-value-id={tag.id}
                        data-confirm={
                          gettext(
                            "Remove tag \"%{name}\"? Its words keep their other tags.",
                            name: tag.name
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
                    <div class="flex min-w-0 flex-1 items-start gap-2.5">
                      <span class={[
                        "mt-0.5 inline-flex size-8 shrink-0 items-center justify-center rounded-xl",
                        tag_chip_class(tag)
                      ]}>
                        <.icon name="hero-tag" class="size-4" />
                      </span>
                      <div class="min-w-0 flex-1">
                        <p
                          id={"tag-name-#{tag.id}"}
                          class="truncate text-base font-semibold tracking-tight"
                        >
                          {tag.name}
                        </p>
                        <div class="mt-1 flex flex-wrap items-center gap-x-2.5 gap-y-0.5 text-xs text-base-content/55">
                          <span id={"tag-word-count-#{tag.id}"}>
                            {word_count_label(Map.get(@word_counts, tag.id, 0))}
                          </span>
                          <span class="text-base-content/25">·</span>
                          <span id={"tag-due-count-#{tag.id}"} class="text-primary/80">
                            {due_count_label(Map.get(@due_counts, tag.id, 0))}
                          </span>
                        </div>
                      </div>
                    </div>
                    <div class="flex shrink-0 items-center gap-1.5">
                      <.link
                        id={"tag-edit-#{tag.id}"}
                        patch={tags_path(@language_code, @route_prefix, %{"edit" => tag.id})}
                        aria-label={gettext("Rename %{name}", name: tag.name)}
                        class="inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-primary/30 bg-primary/10 px-3 py-1.5 text-xs font-semibold text-primary transition-colors hover:bg-primary/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        <.icon name="hero-pencil-square" class="size-3.5" />
                        {gettext("Rename")}
                      </.link>
                      <button
                        id={"tag-delete-#{tag.id}"}
                        type="button"
                        phx-click="delete_tag"
                        phx-value-id={tag.id}
                        data-confirm={
                          gettext(
                            "Remove tag \"%{name}\"? Its words keep their other tags.",
                            name: tag.name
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
