defmodule LanguageAppWeb.CommunityLive do
  @moduledoc """
  Community story browser (`/community`).

  Public page listing published user-generated stories (`source: "custom"`,
  created through `/custom`) newest first in a simple vertical scroller with
  HSK level filters. Signed-in learners also see a "Liked stories" section with
  the stories they have upvoted. Each card shows the author, cover, title,
  description, the word list used for generation, an upvote button (signed-in
  users can toggle one upvote per story), and a link to the reader at
  `/stories/:id`.

  Both lists are LiveView streams (`:stories` and `:liked_stories`) and refresh
  via PubSub when a custom story is published or upvoted.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{CustomStories, Storage}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: CustomStories.subscribe_community()

    viewer_id = viewer_id(socket)

    levels =
      CustomStories.list_community_hsk_levels(
        language: socket.assigns.language_code,
        viewer_id: viewer_id
      )

    cards = load_cards(nil, viewer_id, socket.assigns.language_code)
    liked_cards = load_liked_cards(nil, viewer_id, socket.assigns.language_code)

    socket =
      socket
      |> assign(:page_title, gettext("Community Stories"))
      |> assign(:canonical_url, absolute_language_url(socket.assigns.language, "/community"))
      |> assign(:levels, levels)
      |> assign(:selected_level, nil)
      |> assign(:story_count, length(cards))
      |> assign(:empty?, cards == [])
      |> assign(:show_liked?, not is_nil(viewer_id))
      |> assign(:liked_count, length(liked_cards))
      |> assign(:liked_empty?, liked_cards == [])
      |> stream_configure(:stories, dom_id: &"community-story-#{&1.id}")
      |> stream_configure(:liked_stories, dom_id: &"community-liked-story-#{&1.id}")
      |> stream(:stories, cards, reset: true)
      |> stream(:liked_stories, liked_cards, reset: true)

    {:ok, socket}
  end

  @impl true
  def handle_event("filter_hsk", %{"level" => level}, socket) do
    selected_level = parse_level(level)
    {:noreply, assign_filtered(socket, selected_level)}
  end

  def handle_event("filter_hsk", _params, socket) do
    {:noreply, assign_filtered(socket, nil)}
  end

  def handle_event("toggle_upvote", %{"story-id" => story_id}, socket) do
    with %{id: user_id} <- socket.assigns.current_user,
         id when is_integer(id) <- parse_integer(story_id) do
      case CustomStories.toggle_upvote(id, user_id) do
        {:ok, _result} ->
          {:noreply, assign_filtered(socket, socket.assigns.selected_level)}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Could not update that upvote."))}
      end
    else
      nil ->
        {:noreply, put_flash(socket, :error, gettext("Sign in to upvote community stories."))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_upvote", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:community_stories_updated}, socket) do
    levels =
      CustomStories.list_community_hsk_levels(
        language: socket.assigns.language_code,
        viewer_id: viewer_id(socket)
      )

    socket =
      socket
      |> assign(:levels, levels)
      |> assign_filtered(socket.assigns.selected_level)

    {:noreply, socket}
  end

  defp assign_filtered(socket, selected_level) do
    viewer_id = viewer_id(socket)
    language_code = socket.assigns.language_code
    cards = load_cards(selected_level, viewer_id, language_code)
    liked_cards = load_liked_cards(selected_level, viewer_id, language_code)

    socket
    |> assign(:selected_level, selected_level)
    |> assign(:story_count, length(cards))
    |> assign(:empty?, cards == [])
    |> assign(:liked_count, length(liked_cards))
    |> assign(:liked_empty?, liked_cards == [])
    |> stream(:stories, cards, reset: true)
    |> stream(:liked_stories, liked_cards, reset: true)
  end

  defp load_cards(level, viewer_id, language_code) do
    level
    |> CustomStories.list_community_stories(viewer_id: viewer_id, language: language_code)
    |> Enum.map(&build_card/1)
  end

  defp load_liked_cards(_level, nil, _language_code), do: []

  defp load_liked_cards(level, viewer_id, language_code) do
    viewer_id
    |> CustomStories.list_liked_community_stories(level, language: language_code)
    |> Enum.map(&build_card/1)
  end

  defp build_card(%{
         story: story,
         author_username: author_username,
         word_list: word_list,
         upvotes_count: upvotes_count,
         upvoted?: upvoted?
       }) do
    chapters = story.chapters || []

    %{
      id: story.id,
      title_zh: story.title_zh,
      title_en: story.title_en,
      description: story.description,
      hsk_level: story.hsk_level,
      level_label: LanguageApp.Languages.level_label(story.language_code, story.hsk_level),
      chapter_count: length(chapters),
      cover_url: resolve_cover_url(story.cover_image_url),
      author_username: author_username,
      word_list: word_list || [],
      upvotes_count: upvotes_count || 0,
      upvoted?: upvoted? == true
    }
  end

  defp viewer_id(socket) do
    case socket.assigns[:current_user] do
      %{id: id} -> id
      _ -> nil
    end
  end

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

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp count_label(0), do: "No community stories"
  defp count_label(1), do: "1 community story"
  defp count_label(count), do: "#{count} community stories"

  defp liked_count_label(0), do: gettext("No liked stories")
  defp liked_count_label(1), do: gettext("1 liked story")
  defp liked_count_label(count), do: gettext("%{count} liked stories", count: count)

  defp filter_pill_class(true) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-200"
  end

  defp filter_pill_class(false) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full border border-base-300/70 bg-base-200/50 px-4 py-2 text-sm font-medium text-base-content/70 transition-all duration-200 hover:border-base-300 hover:bg-base-200 hover:text-base-content active:scale-95"
  end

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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:library}
    >
      <div id="community-page" class="space-y-5 py-1">
        <header id="community-header" class="space-y-3">
          <div class="flex items-center justify-between gap-3">
            <div class="min-w-0">
              <div class="flex items-center gap-2">
                <Layouts.brand
                  id="community-brand"
                  size={:sm}
                  navigate={language_path(@language, ~p"/")}
                />
                <span class="h-3.5 w-px shrink-0 bg-base-content/20"></span>
                <p class="truncate text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                  {gettext("Community")}
                </p>
              </div>
              <h1 class="mt-1 truncate text-2xl font-semibold tracking-tight">
                {gettext("Community stories")}
              </h1>
            </div>

            <.link
              id="community-create-link"
              navigate={language_path(@language, ~p"/custom")}
              class="flex min-h-11 shrink-0 items-center gap-1.5 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95"
            >
              <.icon name="hero-sparkles" class="size-4" />
              {gettext("Create")}
            </.link>
          </div>
          <p class="text-sm leading-relaxed text-base-content/65">
            {gettext("Original stories generated by learners from their own word lists.")}
          </p>
        </header>

        <nav
          id="community-hsk-filters"
          aria-label={gettext("Filter community stories by level")}
          class="flex gap-2 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
        >
          <button
            type="button"
            id="community-filter-hsk-all"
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
            id={"community-filter-hsk-#{level}"}
            phx-click="filter_hsk"
            phx-value-level={level}
            aria-pressed={to_string(@selected_level == level)}
            class={filter_pill_class(@selected_level == level)}
          >
            {LanguageApp.Languages.level_label(@language, level)}
          </button>
        </nav>

        <section :if={@show_liked?} id="community-liked-section" class="space-y-3">
          <div class="flex items-end justify-between gap-3 px-0.5">
            <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
              {gettext("Liked stories")}
            </h2>
            <p
              id="community-liked-count"
              class="text-xs font-medium tabular-nums text-base-content/45"
            >
              {liked_count_label(@liked_count)}
            </p>
          </div>

          <div id="community-liked-list" phx-update="stream" class="space-y-3">
            <.story_card
              :for={{dom_id, card} <- @streams.liked_stories}
              card={card}
              language={@language}
              dom_id={dom_id}
              prefix="community-liked-story"
              upvote_prefix="community-liked-upvote"
            />
          </div>

          <div
            :if={@liked_empty?}
            id="community-liked-empty"
            class="rounded-2xl border border-dashed border-base-300 bg-base-200/30 px-4 py-5 text-center"
          >
            <.icon name="hero-arrow-up" class="mx-auto size-5 text-base-content/30" />
            <p class="mt-2 text-xs leading-relaxed text-base-content/55">
              {gettext("Stories you like will appear here.")}
            </p>
          </div>
        </section>

        <div class="flex items-end justify-between gap-3 px-0.5">
          <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
            {gettext("Latest")}
          </h2>
          <p id="community-count" class="text-xs font-medium tabular-nums text-base-content/45">
            {count_label(@story_count)}
          </p>
        </div>

        <div id="community-list" phx-update="stream" class="space-y-3">
          <.story_card
            :for={{dom_id, card} <- @streams.stories}
            card={card}
            language={@language}
            dom_id={dom_id}
            prefix="community-story"
            upvote_prefix="community-upvote"
          />
        </div>

        <div
          :if={@empty?}
          id="community-empty"
          class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
        >
          <.icon name="hero-users" class="mx-auto size-8 text-base-content/35" />
          <p class="mt-3 text-sm font-medium text-base-content/75">
            {gettext("No community stories yet")}
          </p>
          <p class="mt-1 text-xs leading-relaxed text-base-content/50">
            {gettext("Be the first to generate a story from your own word list.")}
          </p>
          <.link
            id="community-empty-create-link"
            navigate={language_path(@language, ~p"/custom")}
            class="mt-4 inline-flex min-h-11 items-center rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content"
          >
            {gettext("Create a story")}
          </.link>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :card, :map, required: true
  attr :language, :any, default: nil
  attr :dom_id, :string, required: true
  attr :prefix, :string, required: true
  attr :upvote_prefix, :string, required: true

  defp story_card(assigns) do
    ~H"""
    <article
      id={@dom_id}
      class="group overflow-hidden rounded-2xl border border-base-300/60 bg-base-200/40 shadow-sm transition-shadow duration-300 hover:shadow-md"
    >
      <div class="flex gap-3 p-3">
        <.link
          navigate={language_path(@language, ~p"/stories/#{@card.id}")}
          id={"#{@prefix}-cover-link-#{@card.id}"}
          class="relative aspect-[16/10] w-24 shrink-0 overflow-hidden rounded-xl border border-base-300/40 bg-base-200 outline-none focus-visible:ring-2 focus-visible:ring-primary/60 sm:w-32"
        >
          <%= if @card.cover_url do %>
            <img
              id={"#{@prefix}-cover-#{@card.id}"}
              src={@card.cover_url}
              alt=""
              loading="lazy"
              decoding="async"
              class="absolute inset-0 h-full w-full object-contain transition-transform duration-500 group-hover:scale-[1.04]"
            />
          <% else %>
            <div
              id={"#{@prefix}-cover-placeholder-#{@card.id}"}
              class={[
                "absolute inset-0 flex h-full w-full items-center justify-center bg-linear-to-br",
                level_gradient(@card.hsk_level)
              ]}
            >
              <.icon name="hero-book-open" class="size-7 text-white/75" />
            </div>
          <% end %>
        </.link>

        <div class="min-w-0 flex-1 space-y-1">
          <div class="flex flex-wrap items-center gap-1.5 text-[0.7rem]">
            <span class="rounded-full bg-primary/10 px-2 py-0.5 font-semibold text-primary">
              {@card.level_label || LanguageApp.Languages.level_label(@language, @card.hsk_level)}
            </span>
            <span id={"#{@prefix}-author-#{@card.id}"} class="text-base-content/55">
              {gettext("by")} {@card.author_username || gettext("learner")}
            </span>
          </div>

          <h3
            id={"#{@prefix}-title-#{@card.id}"}
            class="line-clamp-2 text-sm font-semibold leading-snug text-base-content transition-colors group-hover:text-primary sm:text-base"
          >
            <.link
              navigate={language_path(@language, ~p"/stories/#{@card.id}")}
              id={"#{@prefix}-link-#{@card.id}"}
              class="outline-none focus-visible:ring-2 focus-visible:ring-primary/60"
            >
              {@card.title_en || @card.title_zh}
            </.link>
          </h3>
          <p
            :if={@card.title_en not in [nil, ""] && @card.title_zh not in [nil, ""]}
            class="font-cjk truncate text-xs text-base-content/55"
          >
            {@card.title_zh}
          </p>
          <p
            :if={@card.description not in [nil, ""]}
            class="line-clamp-2 text-xs leading-relaxed text-base-content/60"
          >
            {@card.description}
          </p>
        </div>
      </div>

      <div class="flex flex-wrap items-center gap-1.5 border-t border-base-300/50 px-3 py-2.5">
        <span
          :for={word <- Enum.take(@card.word_list, 6)}
          class="font-cjk rounded-md bg-base-100/70 px-1.5 py-0.5 text-[0.7rem] text-base-content/70 ring-1 ring-base-300/60"
        >
          {word}
        </span>
        <span
          :if={length(@card.word_list) > 6}
          class="text-[0.7rem] text-base-content/45"
        >
          +{length(@card.word_list) - 6}
        </span>
        <span class="ml-auto shrink-0 text-[0.7rem] text-base-content/50">
          {chapter_count_label(@card.chapter_count)}
        </span>
        <button
          type="button"
          id={"#{@upvote_prefix}-#{@card.id}"}
          phx-click="toggle_upvote"
          phx-value-story-id={@card.id}
          aria-pressed={to_string(@card.upvoted?)}
          aria-label={gettext("Upvote story")}
          class={[
            "inline-flex min-h-11 shrink-0 items-center gap-1 rounded-full border px-3 py-1.5 text-xs font-semibold transition-all duration-150 active:scale-95",
            if(@card.upvoted?,
              do: "border-primary/40 bg-primary/15 text-primary",
              else:
                "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-primary/35 hover:text-primary"
            )
          ]}
        >
          <.icon
            name={if(@card.upvoted?, do: "hero-arrow-up-solid", else: "hero-arrow-up")}
            class="size-4"
          />
          <span id={"#{@upvote_prefix}-count-#{@card.id}"} class="tabular-nums">
            {@card.upvotes_count}
          </span>
        </button>
      </div>
    </article>
    """
  end

  defp chapter_count_label(1), do: gettext("1 chapter")
  defp chapter_count_label(count), do: gettext("%{count} chapters", count: count)
end
