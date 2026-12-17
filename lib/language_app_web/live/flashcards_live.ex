defmodule LanguageAppWeb.FlashcardsLive do
  @moduledoc """
  Flashcard review (`/vocab/review`), requires authentication.

  Builds a session queue from `LanguageApp.Vocabulary.due_words/2` (up to 50
  due `learning`/`needs_practice` words). Cards reveal pinyin and definitions
  and rating buttons call `LanguageApp.Vocabulary.review_word/4`, advancing to
  the next card until the queue is complete.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents

  alias LanguageApp.Vocabulary

  @session_limit 50
  @rating_keys ~w(again hard good easy)

  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    queue = Vocabulary.due_words(user.id, limit: @session_limit)
    total = length(queue)

    socket =
      socket
      |> assign(:page_title, "Review")
      |> assign(:noindex, true)
      |> assign(:rating_options, rating_options())
      |> assign(:queue, queue)
      |> assign(:total, total)
      |> assign(:completed, 0)
      |> assign(:remaining, total)
      |> assign(:revealed?, false)
      |> assign(:finished?, false)
      |> assign(:ratings, Map.new(@rating_keys, &{&1, 0}))
      |> assign_current()

    {:ok, socket}
  end

  def handle_event("reveal", _params, socket) do
    {:noreply, assign(socket, :revealed?, true)}
  end

  def handle_event("rate", %{"rating" => rating} = params, socket)
      when rating in @rating_keys do
    current = socket.assigns.current

    # Ignore ratings for unrevealed cards or stale events (e.g. a mobile
    # double-tap that lands after the queue has already advanced).
    if socket.assigns.revealed? and current != nil and
         entry_matches?(params["entry-id"], current.dictionary_entry_id) do
      case Vocabulary.review_word(
             socket.assigns.current_user.id,
             current.dictionary_entry_id,
             rating
           ) do
        {:ok, _progress} ->
          [_rated | rest] = socket.assigns.queue

          socket =
            socket
            |> assign(:queue, rest)
            |> assign(:completed, socket.assigns.completed + 1)
            |> assign(:remaining, length(rest))
            |> assign(:ratings, Map.update!(socket.assigns.ratings, rating, &(&1 + 1)))
            |> assign(:revealed?, false)
            |> assign(:finished?, rest == [])
            |> assign_current()

          {:noreply, socket}

        {:error, _changeset} ->
          {:noreply,
           put_flash(socket, :error, gettext("Could not save your review. Please try again."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("rate", _params, socket), do: {:noreply, socket}

  defp entry_matches?(value, entry_id) when is_integer(entry_id) do
    value == entry_id or value == Integer.to_string(entry_id)
  end

  defp entry_matches?(_value, _entry_id), do: false

  defp assign_current(socket) do
    current = List.first(socket.assigns.queue)

    socket
    |> assign(:current, current)
    |> assign(:current_entry, current && current.dictionary_entry)
  end

  defp progress_percent(_completed, total) when total <= 0, do: 0

  defp progress_percent(completed, total) do
    completed
    |> Kernel./(total)
    |> Kernel.*(100)
    |> round()
    |> min(100)
    |> max(0)
  end

  defp rating_options do
    [
      %{
        key: "again",
        label: gettext("Again"),
        class:
          "border-rose-500/30 bg-rose-500/10 text-rose-700 hover:bg-rose-500/20 dark:text-rose-300"
      },
      %{
        key: "hard",
        label: gettext("Hard"),
        class:
          "border-amber-500/30 bg-amber-500/10 text-amber-700 hover:bg-amber-500/20 dark:text-amber-300"
      },
      %{
        key: "good",
        label: gettext("Good"),
        class:
          "border-sky-500/30 bg-sky-500/10 text-sky-700 hover:bg-sky-500/20 dark:text-sky-300"
      },
      %{
        key: "easy",
        label: gettext("Easy"),
        class:
          "border-emerald-500/30 bg-emerald-500/10 text-emerald-700 hover:bg-emerald-500/20 dark:text-emerald-300"
      }
    ]
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
      <div id="flashcards-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Review")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Flashcards")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext("Recall the meaning before revealing the answer.")}
            </p>
          </div>
          <.link
            id="flashcards-back-link"
            navigate={~p"/vocab"}
            aria-label={gettext("Back to vocabulary")}
            class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-left" class="size-5" />
          </.link>
        </header>

        <%= cond do %>
          <% @finished? -> %>
            <div
              id="flashcard-summary"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                <.icon name="hero-trophy" class="size-7" />
              </div>
              <h2 class="mt-4 text-xl font-semibold tracking-tight">
                {gettext("Review complete")}
              </h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("You reviewed")} {@total} {if @total == 1,
                  do: gettext("word"),
                  else: gettext("words")}.
              </p>

              <div class="mt-5 grid grid-cols-4 gap-2">
                <%= for rating <- @rating_options do %>
                  <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-2.5 text-center">
                    <p
                      id={"summary-#{rating.key}-count"}
                      class="text-lg font-semibold tabular-nums"
                    >
                      {@ratings[rating.key]}
                    </p>
                    <p class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/55">
                      {rating.label}
                    </p>
                  </div>
                <% end %>
              </div>

              <div class="mt-6 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <.link
                  id="flashcards-summary-back-link"
                  navigate={~p"/vocab"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
                <.link
                  navigate={~p"/"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-book-open" class="size-4" />
                  {gettext("Read a story")}
                </.link>
              </div>
            </div>
          <% is_nil(@current) -> %>
            <div
              id="flashcard-empty"
              class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-emerald-500/10 text-emerald-600 dark:text-emerald-300">
                <.icon name="hero-check-circle" class="size-7" />
              </div>
              <h2 class="mt-4 text-lg font-semibold">{gettext("No words due")}</h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("You're all caught up. Save new words while reading or come back later.")}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <.link
                  id="flashcards-empty-back-link"
                  navigate={~p"/vocab"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
                <.link
                  navigate={~p"/"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-book-open" class="size-4" />
                  {gettext("Read a story")}
                </.link>
              </div>
            </div>
          <% true -> %>
            <div class="space-y-1.5">
              <div class="flex items-center justify-between gap-3 text-xs font-medium text-base-content/60">
                <span id="flashcard-progress">
                  {gettext("Reviewed")} {@completed} {gettext("of")} {@total}
                </span>
                <span id="flashcard-remaining">
                  {@remaining} {gettext("remaining")}
                </span>
              </div>
              <div
                class="h-1.5 overflow-hidden rounded-full bg-base-300/60"
                role="progressbar"
                aria-valuemin="0"
                aria-valuemax={@total}
                aria-valuenow={@completed}
              >
                <div
                  class="h-full rounded-full bg-primary transition-all duration-300"
                  style={"width: #{progress_percent(@completed, @total)}%"}
                >
                </div>
              </div>
            </div>

            <div
              id="flashcard"
              phx-click={if not @revealed?, do: "reveal"}
              class={[
                "overflow-hidden rounded-3xl border border-base-300/70 bg-gradient-to-br from-base-200/90 via-base-200/70 to-base-100/60 p-5 shadow-sm sm:p-6",
                not @revealed? && "cursor-pointer"
              ]}
            >
              <div class="flex items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <.hsk_badge level={@current_entry.hsk_level} />
                  <.status_badge status={@current.status} />
                </div>
                <span class="text-xs font-medium tabular-nums text-base-content/45">
                  {gettext("Card")} {@completed + 1}
                </span>
              </div>

              <div class="flex min-h-48 flex-col items-center justify-center py-8 text-center">
                <p class="font-cjk text-6xl font-semibold leading-none tracking-tight sm:text-7xl">
                  {@current_entry.simplified}
                </p>
                <%= if @revealed? do %>
                  <p class="mt-5 text-lg font-medium text-primary">
                    {@current_entry.pinyin}
                  </p>
                  <p class="mt-2 max-w-md text-base leading-relaxed text-base-content/80">
                    {format_definitions(@current_entry.definitions, 3)}
                  </p>
                <% else %>
                  <p class="mt-6 text-sm text-base-content/50">{gettext("Tap to reveal")}</p>
                <% end %>
              </div>

              <%= if @revealed? do %>
                <div id="flashcard-ratings" class="grid grid-cols-2 gap-2 sm:grid-cols-4">
                  <button
                    :for={rating <- @rating_options}
                    id={"rate-#{rating.key}"}
                    type="button"
                    phx-click="rate"
                    phx-value-rating={rating.key}
                    phx-value-entry-id={@current.dictionary_entry_id}
                    class={[
                      "flex min-h-14 flex-col items-center justify-center gap-0.5 rounded-2xl border px-3 py-2 transition-all duration-150 active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                      rating.class
                    ]}
                  >
                    <span class="text-sm font-semibold">{rating.label}</span>
                    <span class="text-[0.68rem] font-normal tabular-nums opacity-80">
                      {rating_interval_label(@current, rating.key)}
                    </span>
                  </button>
                </div>
              <% else %>
                <button
                  id="show-answer-button"
                  type="button"
                  phx-click="reveal"
                  class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl border border-dashed border-primary/40 bg-primary/5 px-4 py-3 text-sm font-semibold text-primary transition-colors duration-150 hover:bg-primary/10 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-eye" class="size-5" />
                  {gettext("Show answer")}
                </button>
              <% end %>
            </div>

            <p class="text-center text-xs text-base-content/45">
              {gettext("Rate honestly — cards you find hard come back sooner.")}
            </p>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
