defmodule LanguageAppWeb.LibraryLive do
  @moduledoc """
  Library home (`/`).

  Public page listing published stories in a responsive grid (single column on
  narrow phones, two columns from small screens up) with cover images that
  preserve their natural 16:10 aspect ratio without cropping.
  Supports discrete HSK level filter pills (no bands), signed URL cover images
  via `LanguageApp.Storage.signed_get_url/1`, and "Continue" progress for
  signed-in users from `LanguageApp.Library.list_user_story_progress/1`.

  Stories are rendered with a LiveView stream (`:stories`) and re-streamed with
  `reset: true` when the HSK filter changes.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{Library, Storage}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    levels = Library.list_hsk_levels()
    progress_by_story = load_progress(user)
    stories = Library.list_published_stories(nil)
    known_word_stats = load_known_word_stats(user, stories)
    cards = build_cards(stories, progress_by_story, known_word_stats)

    socket =
      socket
      |> assign(:page_title, gettext("Library"))
      |> assign(
        :page_description,
        "BornFluent helps you read Mandarin Chinese with free stories graded HSK 1–9, synchronized audio, pinyin, tap-to-look-up words, and spaced-repetition vocabulary review."
      )
      |> assign(:canonical_url, url(~p"/"))
      |> assign(:levels, levels)
      |> assign(:selected_level, nil)
      |> assign(:progress_by_story, progress_by_story)
      |> assign(:known_word_stats, known_word_stats)
      |> assign(:story_count, length(cards))
      |> assign(:empty?, cards == [])
      |> stream_configure(:stories, dom_id: &"story-card-#{&1.id}")
      |> stream(:stories, cards, reset: true)

    {:ok, socket}
  end

  @impl true
  def handle_event("filter_hsk", %{"level" => level}, socket) do
    selected_level = parse_level(level)
    stories = Library.list_published_stories(selected_level)

    cards =
      build_cards(
        stories,
        socket.assigns.progress_by_story,
        socket.assigns.known_word_stats
      )

    socket =
      socket
      |> assign(:selected_level, selected_level)
      |> assign(:story_count, length(cards))
      |> assign(:empty?, cards == [])
      |> stream(:stories, cards, reset: true)

    {:noreply, socket}
  end

  def handle_event("filter_hsk", _params, socket) do
    stories = Library.list_published_stories(nil)

    cards =
      build_cards(
        stories,
        socket.assigns.progress_by_story,
        socket.assigns.known_word_stats
      )

    {:noreply,
     socket
     |> assign(:selected_level, nil)
     |> assign(:story_count, length(cards))
     |> assign(:empty?, cards == [])
     |> stream(:stories, cards, reset: true)}
  end

  ## Helpers

  defp load_progress(nil), do: %{}

  defp load_progress(%{id: user_id}) do
    user_id
    |> Library.list_user_story_progress()
    |> Map.new(fn progress -> {progress.story_id, progress} end)
  end

  defp load_known_word_stats(nil, _stories), do: %{}

  defp load_known_word_stats(%{id: user_id}, stories) do
    story_ids = Enum.map(stories, & &1.id)
    Library.story_known_word_stats(user_id, story_ids)
  end

  defp build_cards(stories, progress_by_story, known_word_stats) do
    Enum.map(stories, fn story ->
      chapters = story.chapters || []
      chapter_count = length(chapters)
      progress = Map.get(progress_by_story, story.id)
      known_stats = Map.get(known_word_stats, story.id)

      %{
        id: story.id,
        title_zh: story.title_zh,
        title_en: story.title_en,
        hsk_level: story.hsk_level,
        chapter_count: chapter_count,
        cover_url: resolve_cover_url(story.cover_image_url),
        continue?: not is_nil(progress),
        progress_percent: progress_percent(progress),
        progress_label: progress_label(progress, chapters, chapter_count),
        known_word_percent: known_text_percent(known_stats),
        known_word_stats: known_stats
      }
    end)
  end

  defp known_text_percent(%{percent: percent}) when is_integer(percent), do: percent
  defp known_text_percent(_), do: nil

  defp progress_percent(nil), do: 0

  defp progress_percent(%{percent_complete: percent}) when is_number(percent) do
    percent |> max(0.0) |> min(100.0) |> round()
  end

  defp progress_percent(_progress), do: 0

  defp progress_label(nil, chapters, chapter_count) do
    chapter_count_label(chapters, chapter_count)
  end

  defp progress_label(%{chapter_id: chapter_id}, chapters, chapter_count)
       when is_integer(chapter_id) do
    case Enum.find_index(chapters, &(&1.id == chapter_id)) do
      nil -> chapter_count_label(chapters, chapter_count)
      index -> "Chapter #{index + 1} of #{chapter_count}"
    end
  end

  defp progress_label(_progress, chapters, chapter_count) do
    chapter_count_label(chapters, chapter_count)
  end

  defp chapter_count_label(_chapters, 1), do: "1 chapter"
  defp chapter_count_label(_chapters, count), do: "#{count} chapters"

  defp resolve_cover_url(key) when is_binary(key) do
    case String.trim(key) do
      "" ->
        nil

      key ->
        try do
          Storage.signed_get_url(key)
        rescue
          ArgumentError -> nil
          RuntimeError -> nil
        end
    end
  end

  defp resolve_cover_url(_key), do: nil

  defp parse_level("all"), do: nil

  defp parse_level(level) when is_integer(level) and level >= 1 and level <= 9, do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(level) do
      {integer, ""} when integer >= 1 and integer <= 9 -> integer
      _ -> nil
    end
  end

  defp parse_level(_level), do: nil

  defp count_label(0), do: "No stories"
  defp count_label(1), do: "1 story"
  defp count_label(count), do: "#{count} stories"

  defp filter_pill_class(true) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-200"
  end

  defp filter_pill_class(false) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full border border-base-300/70 bg-base-200/50 px-4 py-2 text-sm font-medium text-base-content/70 transition-all duration-200 hover:border-base-300 hover:bg-base-200 hover:text-base-content active:scale-95"
  end

  defp level_dot_class(1), do: "bg-sky-400"
  defp level_dot_class(2), do: "bg-emerald-400"
  defp level_dot_class(3), do: "bg-amber-400"
  defp level_dot_class(4), do: "bg-rose-400"
  defp level_dot_class(5), do: "bg-violet-400"
  defp level_dot_class(6), do: "bg-fuchsia-400"
  defp level_dot_class(7), do: "bg-teal-400"
  defp level_dot_class(8), do: "bg-indigo-400"
  defp level_dot_class(9), do: "bg-red-400"
  defp level_dot_class(_), do: "bg-primary"

  defp level_gradient(1), do: "from-sky-500/80 to-emerald-500/70"
  defp level_gradient(2), do: "from-emerald-500/80 to-teal-500/70"
  defp level_gradient(3), do: "from-amber-500/80 to-orange-500/70"
  defp level_gradient(4), do: "from-rose-500/80 to-pink-500/70"
  defp level_gradient(5), do: "from-violet-500/80 to-purple-500/70"
  defp level_gradient(6), do: "from-fuchsia-500/80 to-pink-500/70"
  defp level_gradient(7), do: "from-teal-500/80 to-cyan-500/70"
  defp level_gradient(8), do: "from-indigo-500/80 to-blue-500/70"
  defp level_gradient(9), do: "from-red-500/80 to-orange-500/70"
  defp level_gradient(_), do: "from-primary/80 to-accent/70"

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:library}>
      <div id="library-page" class="space-y-5 py-1">
        <header id="library-header" class="flex items-center justify-between gap-3">
          <div class="min-w-0">
            <div class="flex items-center gap-2">
              <Layouts.brand id="library-brand" size={:sm} />
              <span class="h-3.5 w-px shrink-0 bg-base-content/20"></span>
              <p class="truncate text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                {gettext("读故事")}
              </p>
            </div>
            <h1 class="mt-1 truncate text-2xl font-semibold tracking-tight">
              <%= if @current_user do %>
                <span id="library-greeting">{gettext("你好")}，{@current_user.username}</span>
              <% else %>
                <span id="library-greeting">{gettext("你好")}，reader</span>
              <% end %>
            </h1>
          </div>

          <%= if @current_user do %>
            <.link
              id="library-account-link"
              navigate={~p"/account"}
              aria-label={gettext("Account")}
              class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/60 text-primary transition-colors hover:bg-base-300"
            >
              <.icon name="hero-user-circle" class="size-6" />
            </.link>
          <% else %>
            <.link
              id="library-sign-in"
              navigate={~p"/users/log-in"}
              class="flex min-h-11 shrink-0 items-center rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95"
            >
              {gettext("Sign in")}
            </.link>
          <% end %>
        </header>

        <div class="flex flex-wrap gap-2">
          <.link
            id="library-community-link"
            navigate={~p"/community"}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-200/50 px-3.5 py-2 text-xs font-semibold text-base-content/75 transition-colors hover:bg-base-200"
          >
            <.icon name="hero-users" class="size-4" />
            {gettext("Community")}
          </.link>
          <.link
            :if={@current_user}
            id="library-custom-link"
            navigate={~p"/custom"}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full bg-primary/10 px-3.5 py-2 text-xs font-semibold text-primary transition-colors hover:bg-primary/15"
          >
            <.icon name="hero-sparkles" class="size-4" />
            {gettext("Create story")}
          </.link>
          <.link
            id="library-car-mode-link"
            navigate={~p"/car-mode"}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-primary/30 bg-primary/10 px-3.5 py-2 text-xs font-semibold text-primary transition-colors hover:bg-primary/15"
          >
            <.icon name="hero-truck" class="size-4" />
            {gettext("Car mode")}
          </.link>
          <.link
            :if={@current_user}
            id="library-tone-guess-link"
            navigate={~p"/vocab/tone-guess"}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-primary/30 bg-primary/10 px-3.5 py-2 text-xs font-semibold text-primary transition-colors hover:bg-primary/15"
          >
            <.icon name="hero-speaker-wave" class="size-4" />
            {gettext("Tone guesser")}
          </.link>
        </div>

        <nav
          id="hsk-filters"
          aria-label={gettext("Filter by HSK level")}
          class="flex gap-2 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
        >
          <button
            type="button"
            id="filter-hsk-all"
            phx-click="filter_hsk"
            phx-value-level="all"
            aria-pressed={to_string(@selected_level == nil)}
            class={filter_pill_class(@selected_level == nil)}
          >
            {gettext("All")}
          </button>
          <button
            :for={level <- @levels}
            type="button"
            id={"filter-hsk-#{level}"}
            phx-click="filter_hsk"
            phx-value-level={level}
            aria-pressed={to_string(@selected_level == level)}
            class={filter_pill_class(@selected_level == level)}
          >
            <span class={["size-2 rounded-full", level_dot_class(level)]}></span> HSK {level}
          </button>
        </nav>

        <div class="flex items-end justify-between gap-3 px-0.5">
          <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
            {gettext("Library")}
          </h2>
          <p id="library-count" class="text-xs font-medium tabular-nums text-base-content/45">
            {count_label(@story_count)}
          </p>
        </div>

        <div
          id="story-grid"
          phx-update="stream"
          class="grid grid-cols-1 gap-x-3 gap-y-5 min-[480px]:grid-cols-2 sm:gap-x-4 sm:gap-y-6"
        >
          <div :for={{dom_id, card} <- @streams.stories} id={dom_id} class="group min-w-0">
            <.link
              navigate={~p"/stories/#{card.id}"}
              id={"story-link-#{card.id}"}
              class="block rounded-2xl outline-none transition-transform duration-200 focus-visible:ring-2 focus-visible:ring-primary/60 active:scale-[0.98]"
            >
              <div class="relative aspect-[16/10] overflow-hidden rounded-2xl border border-base-300/40 bg-base-200 shadow-sm transition-shadow duration-300 group-hover:shadow-lg">
                <%= if card.cover_url do %>
                  <img
                    id={"story-cover-#{card.id}"}
                    src={card.cover_url}
                    alt=""
                    loading="lazy"
                    decoding="async"
                    class="absolute inset-0 h-full w-full object-contain transition-transform duration-500 group-hover:scale-[1.04]"
                  />
                <% else %>
                  <div
                    id={"story-cover-placeholder-#{card.id}"}
                    class={[
                      "absolute inset-0 flex h-full w-full items-center justify-center bg-linear-to-br",
                      level_gradient(card.hsk_level)
                    ]}
                  >
                    <.icon name="hero-book-open" class="size-9 text-white/75" />
                  </div>
                <% end %>

                <span
                  :if={card.continue?}
                  id={"story-continue-#{card.id}"}
                  class="absolute left-2 top-2 rounded-full bg-base-100/90 px-2.5 py-1 text-[0.68rem] font-semibold text-base-content shadow-sm backdrop-blur-sm"
                >
                  {gettext("Continue")}
                </span>

                <span class="absolute right-2 top-2 rounded-full bg-black/45 px-2 py-0.5 text-[0.65rem] font-semibold text-white backdrop-blur-sm">
                  HSK {card.hsk_level}
                </span>

                <div
                  :if={card.continue?}
                  class="absolute inset-x-0 bottom-0 bg-black/25 p-1.5 backdrop-blur-[1px]"
                >
                  <div
                    id={"story-progress-#{card.id}"}
                    role="progressbar"
                    aria-valuenow={card.progress_percent}
                    aria-valuemin="0"
                    aria-valuemax="100"
                    class="h-1.5 overflow-hidden rounded-full bg-white/25"
                  >
                    <div
                      class="h-full rounded-full bg-primary transition-all duration-300"
                      style={"width: #{card.progress_percent}%"}
                    >
                    </div>
                  </div>
                </div>
              </div>

              <div class="mt-2.5 space-y-0.5 px-0.5">
                <h3
                  id={"story-title-en-#{card.id}"}
                  class="line-clamp-2 text-[0.95rem] font-semibold leading-snug text-base-content transition-colors duration-200 group-hover:text-primary"
                >
                  {card.title_en || card.title_zh}
                </h3>
                <p
                  :if={card.title_en not in [nil, ""] && card.title_zh not in [nil, ""]}
                  id={"story-title-zh-#{card.id}"}
                  class="font-cjk truncate text-xs text-base-content/55"
                >
                  {card.title_zh}
                </p>
                <div class="flex items-center justify-between gap-2 pt-0.5">
                  <p
                    id={"story-meta-#{card.id}"}
                    class="truncate text-xs text-base-content/55"
                  >
                    {card.progress_label}
                  </p>
                  <div class="flex shrink-0 items-center gap-1.5">
                    <span
                      :if={not is_nil(card.known_word_percent)}
                      id={"story-known-percent-#{card.id}"}
                      class="rounded-full bg-primary/10 px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums text-primary"
                      title={gettext("Percentage of this story's words you have marked as known")}
                    >
                      {card.known_word_percent}% {gettext("known")}
                    </span>
                    <span
                      :if={card.continue?}
                      id={"story-progress-label-#{card.id}"}
                      class="shrink-0 text-[0.7rem] font-semibold tabular-nums text-primary"
                    >
                      {card.progress_percent}%
                    </span>
                  </div>
                </div>
              </div>
            </.link>
          </div>
        </div>

        <div
          :if={@empty?}
          id="library-empty"
          class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
        >
          <.icon name="hero-book-open" class="mx-auto size-8 text-base-content/35" />
          <p class="mt-3 text-sm font-medium text-base-content/75">
            {gettext("No stories yet")}
          </p>
          <p class="mt-1 text-xs leading-relaxed text-base-content/50">
            {gettext("Published stories graded by HSK level will appear here.")}
          </p>
          <button
            :if={@selected_level}
            type="button"
            id="library-clear-filter"
            phx-click="filter_hsk"
            phx-value-level="all"
            class="mt-4 inline-flex min-h-11 items-center rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content"
          >
            {gettext("Show all levels")}
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
