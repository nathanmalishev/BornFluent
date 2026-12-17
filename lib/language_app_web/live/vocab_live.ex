defmodule LanguageAppWeb.VocabLive do
  @moduledoc """
  Vocabulary (`/vocab`), requires authentication.

  Shows due-word stats and a review call-to-action, then the signed-in user's
  saved words with status filters and search. The word list is rendered with a
  LiveView stream (reset on filter/search changes) and each card can mark a
  word as known or needs practice via `LanguageApp.Vocabulary.mark_word/3`.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents

  alias LanguageApp.Vocabulary

  @filters ~w(all needs_practice learning known)

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Vocabulary")
      |> assign(:noindex, true)
      |> assign(:filter, "all")
      |> assign(:query, "")
      |> load_vocab()

    {:ok, socket}
  end

  def handle_event("filter", %{"filter" => filter}, socket) when filter in @filters do
    {:noreply, load_vocab(socket, filter: filter)}
  end

  def handle_event("filter", _params, socket), do: {:noreply, socket}

  def handle_event("search", %{"query" => query}, socket) when is_binary(query) do
    {:noreply, load_vocab(socket, query: String.slice(query, 0, 80))}
  end

  def handle_event("search", _params, socket), do: {:noreply, socket}

  def handle_event("reset_filters", _params, socket) do
    {:noreply, load_vocab(socket, filter: "all", query: "")}
  end

  def handle_event("mark_word", %{"entry-id" => entry_id, "status" => status}, socket)
      when status in ["known", "needs_practice", "learning"] do
    with {id, ""} <- Integer.parse(to_string(entry_id)),
         {:ok, _progress} <-
           Vocabulary.mark_word(socket.assigns.current_user.id, id, status) do
      {:noreply, load_vocab(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("mark_word", _params, socket), do: {:noreply, socket}

  defp load_vocab(socket, opts \\ []) do
    user = socket.assigns.current_user
    filter = Keyword.get(opts, :filter, socket.assigns.filter)
    query = Keyword.get(opts, :query, socket.assigns.query)

    all = Vocabulary.list_saved_words(user.id, status: :all)

    counts = %{
      all: length(all),
      needs_practice: Enum.count(all, &(&1.status == "needs_practice")),
      learning: Enum.count(all, &(&1.status == "learning")),
      known: Enum.count(all, &(&1.status == "known"))
    }

    words =
      all
      |> Enum.filter(&matches_filter?(&1, filter))
      |> Enum.filter(&matches_query?(&1, query))

    socket
    |> assign(:filter, filter)
    |> assign(:query, query)
    |> assign(:search_form, to_form(%{"query" => query}))
    |> assign(:due_count, Vocabulary.count_due_words(user.id))
    |> assign(:counts, counts)
    |> assign(:words_empty?, words == [])
    |> assign(:has_saved_words?, counts.all > 0)
    |> stream(:words, words, reset: true, dom_id: &word_dom_id/1)
  end

  defp word_dom_id(%{dictionary_entry_id: entry_id}), do: "vocab-word-#{entry_id}"

  defp matches_filter?(_progress, "all"), do: true
  defp matches_filter?(progress, status), do: progress.status == status

  defp matches_query?(_progress, query) when query in [nil, ""], do: true

  defp matches_query?(progress, query) do
    needle = query |> String.trim() |> String.downcase()

    if needle == "" do
      true
    else
      entry = progress.dictionary_entry

      haystack =
        [
          entry.simplified,
          entry.traditional,
          entry.pinyin,
          format_definitions(entry.definitions, 10)
        ]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(haystack, needle)
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
      <div id="vocab-page" class="space-y-5 py-2">
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Review")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Vocabulary")}</h1>
          <p class="text-sm text-base-content/70">
            {gettext("Words you've saved and marked while reading. Review them before they slip.")}
          </p>
        </header>

        <section
          id="vocab-due-summary"
          class="relative overflow-hidden rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/20 via-base-200/80 to-base-200/50 p-5 shadow-sm"
        >
          <div class="flex items-start justify-between gap-4">
            <div class="min-w-0">
              <p class="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                {gettext("Due today")}
              </p>
              <p id="due-count" class="mt-1 text-4xl font-semibold tabular-nums">
                {@due_count}
              </p>
              <p class="mt-1 text-sm text-base-content/65">
                {if @due_count > 0,
                  do: gettext("Ready when you are — a quick session keeps your streak alive."),
                  else: gettext("Nothing due right now. Nice work!")}
              </p>
            </div>
            <div class="flex size-12 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-fire" class="size-6" />
            </div>
          </div>

          <div class="mt-4">
            <%= if @due_count > 0 do %>
              <.link
                id="start-review-link"
                navigate={~p"/vocab/review"}
                class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                <.icon name="hero-bolt" class="size-5" />
                {gettext("Start review")}
                <span class="rounded-full bg-primary-content/20 px-2 py-0.5 text-xs font-semibold tabular-nums">
                  {@due_count} {gettext("due")}
                </span>
              </.link>
            <% else %>
              <button
                id="start-review-link"
                type="button"
                disabled
                class="flex min-h-12 w-full cursor-not-allowed items-center justify-center gap-2 rounded-2xl border border-dashed border-base-300 bg-base-100/30 px-4 py-3 text-sm font-medium text-base-content/50"
              >
                <.icon name="hero-check-circle" class="size-5" />
                {gettext("All caught up — nothing due")}
              </button>
            <% end %>
          </div>
        </section>

        <section id="vocab-stats" class="grid grid-cols-3 gap-3">
          <div
            id="vocab-saved-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-bookmark" class="size-3.5" />
              {gettext("Saved")}
            </p>
            <p id="saved-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.all}
            </p>
          </div>
          <div
            id="vocab-learning-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-arrow-path" class="size-3.5" />
              {gettext("Learning")}
            </p>
            <p id="learning-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.learning}
            </p>
          </div>
          <div
            id="vocab-known-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-check-circle" class="size-3.5" />
              {gettext("Known")}
            </p>
            <p id="known-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.known}
            </p>
          </div>
        </section>

        <div id="vocab-filters" class="space-y-3">
          <div
            role="group"
            aria-label={gettext("Filter saved words")}
            class="flex flex-wrap gap-2"
          >
            <%= for {key, label, count} <- [
                  {"all", gettext("All"), @counts.all},
                  {"needs_practice", gettext("Needs practice"), @counts.needs_practice},
                  {"learning", gettext("Learning"), @counts.learning},
                  {"known", gettext("Known"), @counts.known}
                ] do %>
              <button
                id={"vocab-filter-#{key}"}
                type="button"
                phx-click="filter"
                phx-value-filter={key}
                aria-pressed={to_string(@filter == key)}
                class={[
                  "inline-flex min-h-11 items-center gap-1.5 rounded-full border px-3.5 py-2 text-sm font-medium transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                  if(@filter == key,
                    do: "border-primary/60 bg-primary/15 text-primary shadow-sm",
                    else:
                      "border-base-300/70 bg-base-200/40 text-base-content/65 hover:border-primary/30 hover:bg-base-200/80 hover:text-base-content"
                  )
                ]}
              >
                <span>{label}</span>
                <span class={[
                  "rounded-full px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums",
                  if(@filter == key,
                    do: "bg-primary/20 text-primary",
                    else: "bg-base-300/60 text-base-content/60"
                  )
                ]}>
                  {count}
                </span>
              </button>
            <% end %>
          </div>

          <.form
            for={@search_form}
            id="vocab-search-form"
            phx-change="search"
            phx-submit="search"
          >
            <.input
              field={@search_form[:query]}
              type="search"
              id="vocab-search"
              label={gettext("Search saved words")}
              placeholder={gettext("Hanzi, pinyin, or English")}
              phx-debounce="200"
              autocomplete="off"
              class="w-full input bg-base-100/60"
            />
          </.form>
        </div>

        <div id="vocab-list" phx-update="stream" class="space-y-3">
          <.vocab_word_card
            :for={{dom_id, progress} <- @streams.words}
            id={dom_id}
            progress={progress}
          />
        </div>

        <div
          :if={@words_empty?}
          id="vocab-empty"
          class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
        >
          <div class="mx-auto flex size-12 items-center justify-center rounded-2xl bg-base-300/50 text-base-content/50">
            <.icon
              name={if @has_saved_words?, do: "hero-magnifying-glass", else: "hero-rectangle-stack"}
              class="size-6"
            />
          </div>
          <p class="mt-3 text-sm font-medium text-base-content/80">
            {if @has_saved_words?,
              do: gettext("No matching words"),
              else: gettext("No saved words yet")}
          </p>
          <p class="mt-1 text-sm text-base-content/60">
            {if @has_saved_words?,
              do: gettext("Try a different search or filter."),
              else: gettext("Tap a word while reading a story to save it for review.")}
          </p>
          <button
            :if={@has_saved_words?}
            id="vocab-reset-filters"
            type="button"
            phx-click="reset_filters"
            class="mt-4 inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-path" class="size-4" />
            {gettext("Show all words")}
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
