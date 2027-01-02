defmodule LanguageAppWeb.LibraryLive do
  @moduledoc """
  Home / Library (`/`).

  A calm discovery hub for published stories:

    * Continue reading hero for signed-in learners with in-progress stories
    * Lightweight category rail (library, community, personal stories)
    * Curated horizontal shelves (new at your level, community picks)
    * URL-driven browse catalogue with content search across English, pinyin,
      and Chinese characters (ranked by word frequency), HSK level, category,
      and progressive "load more" pagination

  All interactive browse state lives in query params (`q`, `level`, `category`,
  `page`) and round-trips through `handle_params/3`; the catalogue uses a
  LiveView stream reset on every filter change. Search queries are matched
  against story titles/descriptions and story content via
  `LanguageApp.Library.search_story_matches/2`, ordered by how often the word
  appears in each story.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.LibraryComponents

  alias LanguageApp.{CustomStories, Languages, Library, Settings, Storage}

  @per_page 12
  @param_keys ~w(q level category page)

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns[:current_user]
    language_code = socket.assigns.language_code || "zh"
    viewer_id = user && user.id
    official_stories = Library.list_published_stories(nil, language: language_code)

    community_entries =
      CustomStories.list_community_stories(nil, viewer_id: viewer_id, language: language_code)

    progress_records = load_progress_records(user, language_code)
    progress_by_story = Map.new(progress_records, &{&1.story_id, &1})
    all_stories = official_stories ++ Enum.map(community_entries, & &1.story)
    known_word_stats = load_known_word_stats(user, all_stories)

    official_cards =
      build_cards(official_stories, progress_by_story, known_word_stats, :official, %{
        language: language_code
      })

    community_cards =
      Enum.map(community_entries, fn entry ->
        build_cards(
          [entry.story],
          progress_by_story,
          known_word_stats,
          :community,
          %{
            author_username: entry.author_username,
            upvotes_count: entry.upvotes_count,
            is_mine?: not is_nil(viewer_id) and entry.story.author_id == viewer_id,
            language: language_code
          }
        )
        |> List.first()
      end)

    all_cards = sort_cards(official_cards ++ community_cards)
    cards_by_id = Map.new(all_cards, &{&1.id, &1})

    continue_cards =
      progress_records
      |> Enum.filter(&is_nil(&1.completed_at))
      |> Enum.map(&Map.get(cards_by_id, &1.story_id))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)
      |> Enum.take(3)

    target_level = target_level(progress_records)
    new_shelf_level = new_shelf_level(target_level, official_cards)
    new_shelf_title = new_shelf_title(target_level, official_cards, language_code)
    new_shelf_cards = new_shelf_cards(official_cards, target_level, new_shelf_title)

    community_shelf_cards =
      community_cards
      |> Enum.sort_by(fn card ->
        {-card.upvotes_count, -timestamp_ms(card.published_at), -card.id}
      end)
      |> Enum.take(6)

    levels =
      (Library.list_hsk_levels(language: language_code) ++
         CustomStories.list_community_hsk_levels(
           language: language_code,
           viewer_id: viewer_id
         ))
      |> Enum.uniq()
      |> Enum.sort()

    socket =
      socket
      |> assign(:page_title, gettext("Library"))
      |> assign(
        :page_description,
        "BornFluent helps you read with graded stories, synchronized audio, tap-to-look-up words, and spaced-repetition vocabulary review."
      )
      |> assign(:canonical_url, absolute_language_url(socket.assigns.language, "/"))
      |> assign(:levels, levels)
      |> assign(:official_count, length(official_cards))
      |> assign(:community_count, length(community_cards))
      |> assign(
        :mine_count,
        Enum.count(community_cards, & &1.is_mine?)
      )
      |> assign(:all_cards, all_cards)
      |> assign(:official_cards, official_cards)
      |> assign(:community_cards, community_cards)
      |> assign(:continue_hero, List.first(continue_cards))
      |> assign(:continue_rest, Enum.drop(continue_cards, 1))
      |> assign(:new_shelf_title, new_shelf_title)
      |> assign(:new_shelf_level, new_shelf_level)
      |> assign(:new_shelf_cards, new_shelf_cards)
      |> assign(:community_shelf_cards, community_shelf_cards)
      |> assign(:query, "")
      |> assign(:selected_level, nil)
      |> assign(:selected_category, "all")
      |> assign(:page, 1)
      |> assign(:page_count, 1)
      |> assign(:total_count, 0)
      |> assign(:has_more?, false)
      |> assign(:empty?, true)
      |> assign(:filtering?, false)
      |> assign(:signed_in?, not is_nil(user))
      |> assign(:library_base_path, language_path(socket.assigns.language, "/"))
      |> stream_configure(:stories, dom_id: &"story-card-#{&1.id}")
      |> stream(:stories, [], reset: true)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, uri, socket) do
    path = URI.parse(uri).path || "/"
    session_language = socket.assigns[:session_language_code] || "zh"

    default_language =
      case socket.assigns[:current_user] do
        %{id: user_id} ->
          case Settings.get_persisted_user_settings(user_id) do
            %{default_language: code} when is_binary(code) -> code
            _ -> session_language
          end

        _ ->
          session_language
      end

    if path == "/" and default_language not in [nil, "zh"] and
         Languages.supported?(default_language) do
      canonical =
        canonical_params_map(
          normalize_query(params["q"]),
          parse_level(default_language, params["level"]),
          parse_category(params["category"], socket.assigns.signed_in?),
          parse_page(params["page"])
        )

      {:noreply, push_navigate(socket, to: path_from_params(canonical, "/#{default_language}"))}
    else
      socket =
        assign(socket, :library_base_path, library_base_path(path, socket.assigns.language_code))

      do_handle_params(params, uri, socket)
    end
  end

  defp do_handle_params(params, uri, socket) do
    signed_in? = socket.assigns.signed_in?
    query = normalize_query(params["q"])
    level = parse_level(socket.assigns.language_code, params["level"])
    category = parse_category(params["category"], signed_in?)
    requested_page = parse_page(params["page"])

    cards = socket.assigns.all_cards
    filtered = filter_cards(cards, category, level, query)
    total_count = length(filtered)
    page_count = max(1, ceil(total_count / @per_page))
    page = requested_page |> max(1) |> min(page_count)
    visible_cards = Enum.take(filtered, page * @per_page)
    filtering? = query != "" or level != nil or category != "all"

    socket =
      socket
      |> assign(:query, query)
      |> assign(:selected_level, level)
      |> assign(:selected_category, category)
      |> assign(:page, page)
      |> assign(:page_count, page_count)
      |> assign(:total_count, total_count)
      |> assign(:has_more?, page < page_count)
      |> assign(:empty?, total_count == 0)
      |> assign(:filtering?, filtering?)
      |> stream(:stories, visible_cards, reset: true)

    canonical_params = canonical_params_map(query, level, category, page)
    incoming_params = incoming_params_map(params)
    unknown_params? = Enum.any?(Map.keys(params), &(&1 not in ["language" | @param_keys]))

    if canonical_params != incoming_params or unknown_params? or requested_page != page do
      {:noreply,
       push_patch(socket,
         to: path_from_params(canonical_params, socket.assigns.library_base_path),
         replace: true
       )}
    else
      {:noreply, assign(socket, :current_path, URI.parse(uri).path || "/")}
    end
  end

  ## Filter events (URL-driven)

  @impl true
  def handle_event("filter_hsk", %{"level" => level}, socket) do
    level = parse_level(socket.assigns.language_code, level)

    {:noreply,
     push_patch(
       socket,
       to:
         browse_path(
           socket.assigns.query,
           level,
           socket.assigns.selected_category,
           1,
           socket.assigns.library_base_path
         )
     )}
  end

  def handle_event("filter_category", %{"category" => category}, socket) do
    category = parse_category(category, socket.assigns.signed_in?)

    {:noreply,
     push_patch(
       socket,
       to:
         browse_path(
           socket.assigns.query,
           socket.assigns.selected_level,
           category,
           1,
           socket.assigns.library_base_path
         )
     )}
  end

  def handle_event("select_category", %{"category" => category}, socket) do
    category = parse_category(category, socket.assigns.signed_in?)

    socket =
      socket
      |> push_patch(
        to:
          browse_path(
            socket.assigns.query,
            socket.assigns.selected_level,
            category,
            1,
            socket.assigns.library_base_path
          )
      )
      |> push_event("scroll-to-browse", %{})

    {:noreply, socket}
  end

  def handle_event("select_new_shelf", %{"level" => level}, socket) do
    level = parse_level(socket.assigns.language_code, level)

    socket =
      socket
      |> push_patch(to: browse_path("", level, "official", 1, socket.assigns.library_base_path))
      |> push_event("scroll-to-browse", %{})

    {:noreply, socket}
  end

  def handle_event("search_changed", params, socket) when is_map(params) do
    query = normalize_query(params["q"])

    {:noreply,
     push_patch(
       socket,
       to:
         browse_path(
           query,
           socket.assigns.selected_level,
           socket.assigns.selected_category,
           1,
           socket.assigns.library_base_path
         )
     )}
  end

  def handle_event("search_submitted", params, socket) when is_map(params) do
    handle_event("search_changed", params, socket)
  end

  def handle_event("clear_search", _params, socket) do
    {:noreply,
     push_patch(
       socket,
       to:
         browse_path(
           "",
           socket.assigns.selected_level,
           socket.assigns.selected_category,
           1,
           socket.assigns.library_base_path
         )
     )}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: socket.assigns.library_base_path)}
  end

  def handle_event("filter_hsk", _params, socket) do
    {:noreply,
     push_patch(
       socket,
       to:
         browse_path(
           socket.assigns.query,
           nil,
           socket.assigns.selected_category,
           1,
           socket.assigns.library_base_path
         )
     )}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  ## Data helpers

  defp load_progress_records(nil, _language_code), do: []

  defp load_progress_records(%{id: user_id}, language_code) do
    Library.list_user_story_progress(user_id)
    |> Enum.filter(fn
      %{story: %{language_code: story_language}} -> story_language == language_code
      _ -> false
    end)
  end

  defp load_known_word_stats(nil, _stories), do: %{}

  defp load_known_word_stats(%{id: user_id}, stories) do
    story_ids = Enum.map(stories, & &1.id)
    Library.story_known_word_stats(user_id, story_ids)
  end

  defp build_cards(stories, progress_by_story, known_word_stats, source, extra) do
    Enum.map(stories, fn story ->
      chapters = story.chapters || []
      chapter_count = length(chapters)
      progress = Map.get(progress_by_story, story.id)
      known_stats = Map.get(known_word_stats, story.id)

      source_label =
        cond do
          source == :community and Map.get(extra, :is_mine?) ->
            gettext("Your story")

          source == :community ->
            gettext("Community")

          true ->
            nil
        end

      %{
        id: story.id,
        source: source,
        source_label: source_label,
        title_zh: story.title_zh,
        title_en: story.title_en,
        description: story.description,
        hsk_level: story.hsk_level,
        level_label: Languages.level_label(Map.get(extra, :language, "zh"), story.hsk_level),
        language_code: story.language_code,
        chapter_count: chapter_count,
        cover_url: resolve_cover_url(story.cover_image_url),
        continue?: not is_nil(progress),
        progress_percent: progress_percent(progress),
        progress_label: progress_label(progress, chapters, chapter_count),
        known_word_percent: known_text_percent(known_stats),
        known_word_stats: known_stats,
        published_at: story.published_at,
        author_username: Map.get(extra, :author_username),
        upvotes_count: Map.get(extra, :upvotes_count, 0),
        is_mine?: Map.get(extra, :is_mine?, false),
        match_count: 0,
        match_snippet: nil,
        title_match?: false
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

  defp target_level([]), do: nil

  defp target_level(progress_records) do
    case Enum.find(progress_records, fn progress -> is_nil(progress.completed_at) end) ||
           List.first(progress_records) do
      %{story: %{hsk_level: level}} when is_integer(level) -> level
      _ -> nil
    end
  end

  defp new_shelf_level(level, official_cards) do
    if is_integer(level) and Enum.any?(official_cards, &(&1.hsk_level == level)), do: level
  end

  defp new_shelf_title(level, official_cards, language_code) do
    cond do
      is_integer(level) and Enum.any?(official_cards, &(&1.hsk_level == level)) ->
        gettext("New at %{level}", level: Languages.level_label(language_code, level))

      true ->
        gettext("New stories")
    end
  end

  defp new_shelf_cards(official_cards, level, _title) do
    matching =
      if is_integer(level), do: Enum.filter(official_cards, &(&1.hsk_level == level)), else: []

    candidates = if matching == [], do: official_cards, else: matching

    candidates
    |> Enum.sort_by(fn card ->
      {-timestamp_ms(card.published_at), -card.id}
    end)
    |> Enum.take(6)
  end

  defp timestamp_ms(%DateTime{} = value), do: DateTime.to_unix(value, :millisecond)
  defp timestamp_ms(_), do: 0

  defp sort_cards(cards) do
    Enum.sort_by(cards, fn card ->
      {card.hsk_level || 99, -timestamp_ms(card.published_at), -card.id}
    end)
  end

  defp filter_cards(cards, category, level, query) do
    filtered =
      cards
      |> Enum.filter(fn card ->
        cond do
          category == "official" -> card.source == :official
          category == "community" -> card.source == :community
          category == "mine" -> card.is_mine?
          true -> true
        end
      end)
      |> Enum.filter(fn card -> is_nil(level) or card.hsk_level == level end)

    case String.trim(query || "") do
      "" ->
        filtered
        |> Enum.map(fn card ->
          Map.merge(card, %{match_count: 0, match_snippet: nil, title_match?: false})
        end)
        |> sort_cards()

      trimmed ->
        story_ids = Enum.map(filtered, & &1.id)
        matches = Library.search_story_matches(trimmed, story_ids: story_ids)

        filtered
        |> Enum.flat_map(fn card ->
          case Map.get(matches, card.id) do
            nil ->
              []

            match ->
              [
                Map.merge(card, %{
                  match_count: match.count,
                  match_snippet: match.snippet,
                  title_match?: match.title_match?
                })
              ]
          end
        end)
        |> sort_search_results()
    end
  end

  defp sort_search_results(cards) do
    Enum.sort_by(cards, fn card ->
      {
        -card.match_count,
        if(card.title_match?, do: 0, else: 1),
        card.hsk_level || 99,
        -timestamp_ms(card.published_at),
        -card.id
      }
    end)
  end

  ## URL helpers

  defp normalize_query(value) when is_binary(value) do
    value |> String.trim() |> String.slice(0, 120)
  end

  defp normalize_query(_), do: ""

  defp parse_category("official", _signed_in?), do: "official"
  defp parse_category("community", _signed_in?), do: "community"
  defp parse_category("mine", true), do: "mine"
  defp parse_category("mine", false), do: "all"
  defp parse_category(_, _), do: "all"

  defp parse_level(_language, "all"), do: nil

  defp parse_level(language, level) do
    Languages.parse_level(language, level)
  end

  defp parse_page(value) when is_integer(value) and value > 0, do: value

  defp parse_page(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} when integer > 0 -> integer
      _ -> 1
    end
  end

  defp parse_page(_), do: 1

  defp canonical_params_map(query, level, category, page) do
    params = %{}
    params = if query != "", do: Map.put(params, "q", query), else: params
    params = if is_integer(level), do: Map.put(params, "level", to_string(level)), else: params
    params = if category != "all", do: Map.put(params, "category", category), else: params
    if page > 1, do: Map.put(params, "page", to_string(page)), else: params
  end

  defp incoming_params_map(params) do
    params
    |> Map.take(@param_keys)
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new(fn {key, value} -> {key, to_string(value)} end)
  end

  defp canonical_query(params) do
    params
    |> Enum.sort()
    |> URI.encode_query()
  end

  defp library_base_path(path, language_code) do
    case route_prefix(path) do
      "" -> language_path(language_code, "/")
      prefix -> prefix
    end
  end

  defp path_from_params(params, base) do
    case canonical_query(params) do
      "" -> base
      query -> base <> "?" <> query
    end
  end

  defp browse_path(query, level, category, page, base) do
    query
    |> canonical_params_map(level, category, page)
    |> path_from_params(base)
  end

  ## Presentation helpers

  defp count_label(0), do: gettext("No stories")
  defp count_label(1), do: gettext("1 story")
  defp count_label(count), do: gettext("%{count} stories", count: count)

  defp search_rank_label(0), do: gettext("No matches")
  defp search_rank_label(1), do: gettext("1 story contains this word")
  defp search_rank_label(count), do: gettext("%{count} stories contain this word", count: count)

  defp library_action_class do
    "inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-200/50 px-3.5 py-2 text-xs font-semibold text-base-content/75 transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/40 hover:bg-base-200 hover:text-base-content active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
  end

  defp filter_pill_class(true) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-200"
  end

  defp filter_pill_class(false) do
    "flex min-h-11 shrink-0 items-center gap-2 rounded-full border border-base-300/70 bg-base-200/50 px-4 py-2 text-sm font-medium text-base-content/70 transition-all duration-200 hover:border-base-300 hover:bg-base-200 hover:text-base-content active:scale-95"
  end

  defp category_tile_class(true) do
    "group flex min-w-[10.5rem] shrink-0 snap-start flex-col gap-3 rounded-2xl border border-primary/45 bg-primary/10 p-4 text-left shadow-sm transition-all duration-200 sm:min-w-0"
  end

  defp category_tile_class(false) do
    "group flex min-w-[10.5rem] shrink-0 snap-start flex-col gap-3 rounded-2xl border border-base-300/70 bg-base-100/60 p-4 text-left transition-all duration-200 hover:-translate-y-0.5 hover:border-primary/35 hover:bg-base-200/60 hover:shadow-sm sm:min-w-0"
  end

  defp category_pill_class(true) do
    "flex min-h-10 shrink-0 items-center rounded-full bg-primary px-3.5 py-2 text-xs font-semibold text-primary-content shadow-sm transition-all duration-200"
  end

  defp category_pill_class(false) do
    "flex min-h-10 shrink-0 items-center rounded-full border border-base-300/70 bg-base-200/50 px-3.5 py-2 text-xs font-medium text-base-content/70 transition-all duration-200 hover:border-base-300 hover:bg-base-200 hover:text-base-content active:scale-95"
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

  defp search_placeholder(language) do
    case Languages.code(language) do
      "ru" -> gettext("Search English, Russian, or stress marks…")
      "es" -> gettext("Search English, Spanish, or accents…")
      "fr" -> gettext("Search English, French, or accents…")
      _ -> gettext("Search English, pinyin, or Chinese characters…")
    end
  end

  defp search_hint(language) do
    if Languages.code(language) == "zh" do
      gettext(
        "Find stories by meaning, pinyin, or characters — ranked by how often the word appears."
      )
    else
      gettext("Find stories by meaning or words — ranked by how often the word appears.")
    end
  end

  defp greeting(language) do
    case Languages.code(language) do
      "ru" -> "Привет"
      "es" -> "Hola"
      "fr" -> "Bonjour"
      _ -> gettext("你好")
    end
  end

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:library}
      main_class="mx-auto w-full max-w-5xl flex-1 px-4 pt-5 pb-28 sm:px-6"
    >
      <div id="library-page" phx-hook=".LibraryHome" class="space-y-8 py-1">
        <header id="library-header" class="space-y-3">
          <div class="flex items-center justify-between gap-3">
            <div class="flex min-w-0 items-center gap-2">
              <Layouts.brand id="library-brand" size={:sm} />
              <span class="h-3.5 w-px shrink-0 bg-base-content/20"></span>
              <p class="truncate text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                {gettext("读故事")}
              </p>
            </div>

            <div class="flex shrink-0 items-center gap-2">
              <%= if @current_user do %>
                <.link
                  id="library-account-link"
                  navigate={language_path(@language, "/account")}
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
            </div>
          </div>

          <div class="flex flex-col gap-1">
            <h1 class="truncate text-2xl font-semibold tracking-tight sm:text-3xl">
              <%= if @current_user do %>
                <span id="library-greeting" class="font-cjk">{greeting(@language)}，{@current_user.username}</span>
              <% else %>
                <span id="library-greeting" class="font-cjk">{greeting(@language)}，reader</span>
              <% end %>
            </h1>
            <p class="text-sm text-base-content/60">
              {gettext("Pick up where you left off, or find your next story.")}
            </p>
          </div>
        </header>

        <section :if={@continue_hero} id="library-continue-section" class="space-y-3">
          <div class="flex items-end justify-between gap-3">
            <div>
              <p class="text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                {gettext("Continue reading")}
              </p>
              <h2 class="mt-0.5 text-base font-semibold tracking-tight">
                {gettext("Your story is waiting")}
              </h2>
            </div>
            <p class="text-xs font-medium text-base-content/45">
              {@continue_hero.progress_percent}%
            </p>
          </div>

          <div
            id="continue-hero"
            class="overflow-hidden rounded-3xl border border-primary/20 bg-gradient-to-br from-primary/15 via-base-200/65 to-base-200/30 p-4 shadow-sm sm:p-5"
          >
            <div class="flex flex-col gap-4 sm:flex-row sm:items-center">
              <.link
                navigate={language_path(@language, "/stories/#{@continue_hero.id}")}
                id={"continue-hero-link-#{@continue_hero.id}"}
                class="block w-full shrink-0 overflow-hidden rounded-2xl border border-base-300/50 bg-base-200 shadow-sm sm:w-56"
              >
                <%= if @continue_hero.cover_url do %>
                  <img
                    id={"continue-hero-cover-#{@continue_hero.id}"}
                    src={@continue_hero.cover_url}
                    alt=""
                    class="aspect-[16/10] h-full w-full object-contain"
                  />
                <% else %>
                  <div
                    id={"continue-hero-cover-placeholder-#{@continue_hero.id}"}
                    class={[
                      "flex aspect-[16/10] h-full w-full items-center justify-center bg-linear-to-br",
                      level_gradient(@continue_hero.hsk_level)
                    ]}
                  >
                    <.icon name="hero-book-open" class="size-9 text-white/75" />
                  </div>
                <% end %>
              </.link>

              <div class="min-w-0 flex-1 space-y-3">
                <div class="flex flex-wrap items-center gap-1.5">
                  <span class="rounded-full bg-base-100/75 px-2 py-0.5 text-[0.65rem] font-semibold text-base-content/65">
                    {Languages.level_label(@language, @continue_hero.hsk_level)}
                  </span>
                  <span
                    :if={@continue_hero.source != :official}
                    class="rounded-full bg-primary/15 px-2 py-0.5 text-[0.65rem] font-semibold text-primary"
                  >
                    {@continue_hero.source_label}
                  </span>
                </div>

                <div class="min-w-0">
                  <h3
                    id={"continue-hero-title-en-#{@continue_hero.id}"}
                    class="line-clamp-2 text-lg font-semibold leading-snug tracking-tight"
                  >
                    {@continue_hero.title_en || @continue_hero.title_zh}
                  </h3>
                  <p
                    :if={@continue_hero.title_en not in [nil, ""]}
                    class="truncate font-cjk text-sm text-base-content/55"
                  >
                    {@continue_hero.title_zh}
                  </p>
                </div>

                <div class="space-y-1.5">
                  <div class="flex items-center justify-between gap-2 text-xs">
                    <span
                      id={"continue-hero-meta-#{@continue_hero.id}"}
                      class="font-medium text-base-content/65"
                    >
                      {@continue_hero.progress_label}
                    </span>
                    <span class="font-semibold tabular-nums text-primary">
                      {@continue_hero.progress_percent}%
                    </span>
                  </div>
                  <div
                    id={"continue-hero-progress-#{@continue_hero.id}"}
                    role="progressbar"
                    aria-valuenow={@continue_hero.progress_percent}
                    aria-valuemin="0"
                    aria-valuemax="100"
                    class="h-2 overflow-hidden rounded-full bg-base-300/60"
                  >
                    <div
                      class="h-full rounded-full bg-primary transition-all duration-300"
                      style={"width: #{@continue_hero.progress_percent}%"}
                    >
                    </div>
                  </div>
                </div>

                <.link
                  navigate={language_path(@language, "/stories/#{@continue_hero.id}")}
                  id={"continue-hero-resume-#{@continue_hero.id}"}
                  class="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-primary px-4 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95 sm:w-auto"
                >
                  <.icon name="hero-play" class="size-4" />
                  {gettext("Resume")}
                </.link>
              </div>
            </div>
          </div>

          <div
            :if={@continue_rest != []}
            class="flex snap-x gap-3 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
          >
            <.story_card
              :for={card <- @continue_rest}
              card={card}
              language={@language}
              dom_id={"continue-story-card-#{card.id}"}
              prefix="continue-story"
              variant="shelf"
            />
          </div>
        </section>

        <section id="library-categories" class="space-y-2.5">
          <div class="flex items-center justify-between gap-3 px-0.5">
            <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
              {gettext("Browse by category")}
            </h2>
            <span class="text-xs text-base-content/45">{gettext("All in one place")}</span>
          </div>

          <div class={[
            "flex snap-x gap-3 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden sm:grid sm:overflow-visible sm:pb-0",
            if(@current_user, do: "sm:grid-cols-3", else: "sm:grid-cols-2")
          ]}>
            <button
              type="button"
              id="library-category-library"
              phx-click="select_category"
              phx-value-category="official"
              aria-pressed={to_string(@selected_category == "official")}
              class={category_tile_class(@selected_category == "official")}
            >
              <span class="flex size-10 items-center justify-center rounded-2xl bg-sky-500/15 text-sky-700 dark:text-sky-300">
                <.icon name="hero-book-open" class="size-5" />
              </span>
              <span class="min-w-0">
                <span class="block text-sm font-semibold">{gettext("Library")}</span>
                <span class="mt-0.5 block text-xs text-base-content/55">
                  {gettext("Graded stories by level")}
                </span>
              </span>
              <span class="mt-auto block text-xs font-semibold tabular-nums text-base-content/65">
                {count_label(@official_count)}
              </span>
            </button>

            <button
              type="button"
              id="library-category-community"
              phx-click="select_category"
              phx-value-category="community"
              aria-pressed={to_string(@selected_category == "community")}
              class={category_tile_class(@selected_category == "community")}
            >
              <span class="flex size-10 items-center justify-center rounded-2xl bg-violet-500/15 text-violet-700 dark:text-violet-300">
                <.icon name="hero-users" class="size-5" />
              </span>
              <span class="min-w-0">
                <span class="block text-sm font-semibold">{gettext("Community")}</span>
                <span class="mt-0.5 block text-xs text-base-content/55">
                  {gettext("Stories by learners")}
                </span>
              </span>
              <span class="mt-auto block text-xs font-semibold tabular-nums text-base-content/65">
                {count_label(@community_count)}
              </span>
            </button>

            <button
              :if={@current_user}
              type="button"
              id="library-category-mine"
              phx-click="select_category"
              phx-value-category="mine"
              aria-pressed={to_string(@selected_category == "mine")}
              class={category_tile_class(@selected_category == "mine")}
            >
              <span class="flex size-10 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                <.icon name="hero-sparkles" class="size-5" />
              </span>
              <span class="min-w-0">
                <span class="block text-sm font-semibold">{gettext("My stories")}</span>
                <span class="mt-0.5 block text-xs text-base-content/55">
                  {gettext("Your custom creations")}
                </span>
              </span>
              <span class="mt-auto block text-xs font-semibold tabular-nums text-base-content/65">
                {count_label(@mine_count)}
              </span>
            </button>
          </div>
        </section>

        <div id="library-actions" class="flex flex-wrap gap-2">
          <.link
            id="library-community-link"
            navigate={language_path(@language, "/community")}
            class={library_action_class()}
          >
            <.icon name="hero-users" class="size-4 shrink-0 text-primary" />
            {gettext("Community")}
          </.link>
          <.link
            :if={@current_user}
            id="library-custom-link"
            navigate={language_path(@language, "/custom")}
            class={library_action_class()}
          >
            <.icon name="hero-sparkles" class="size-4 shrink-0 text-primary" />
            {gettext("Create story")}
          </.link>
          <.link
            id="library-car-mode-link"
            navigate={language_path(@language, "/car-mode")}
            class={library_action_class()}
          >
            <.icon name="hero-truck" class="size-4 shrink-0 text-primary" />
            {gettext("Car mode")}
          </.link>
          <.link
            :if={not is_nil(@current_user) and @language_features[:tone_guesser]}
            id="library-tone-guess-link"
            navigate={language_path(@language, "/vocab/tone-guess")}
            class={library_action_class()}
          >
            <.icon name="hero-speaker-wave" class="size-4 shrink-0 text-primary" />
            {gettext("Tone guesser")}
          </.link>
          <.link
            :if={not is_nil(@current_user) and @language_features[:listening_game]}
            id="library-listening-game-link"
            navigate={language_path(@language, "/vocab/listen")}
            class={library_action_class()}
          >
            <.icon name="hero-language" class="size-4 shrink-0 text-primary" />
            {gettext("Listening game")}
          </.link>
        </div>

        <section :if={@new_shelf_cards != []} id="library-new-shelf" class="space-y-2.5">
          <div class="flex items-end justify-between gap-3 px-0.5">
            <div>
              <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
                {@new_shelf_title}
              </h2>
              <p class="mt-0.5 text-xs text-base-content/45">
                {gettext("Fresh stories picked for your reading level")}
              </p>
            </div>
            <button
              type="button"
              id="library-new-shelf-see-all"
              phx-click="select_new_shelf"
              phx-value-level={@new_shelf_level || "all"}
              class="shrink-0 text-xs font-semibold text-primary transition-colors hover:text-primary/80"
            >
              {gettext("See all")} →
            </button>
          </div>

          <div class="flex snap-x gap-3 overflow-x-auto px-0.5 pb-2 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden">
            <.story_card
              :for={card <- @new_shelf_cards}
              card={card}
              language={@language}
              dom_id={"new-shelf-card-#{card.id}"}
              prefix="new-shelf-story"
              variant="shelf"
            />
          </div>
        </section>

        <section
          :if={@community_shelf_cards != []}
          id="library-community-shelf"
          class="space-y-2.5"
        >
          <div class="flex items-end justify-between gap-3 px-0.5">
            <div>
              <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
                {gettext("Community picks")}
              </h2>
              <p class="mt-0.5 text-xs text-base-content/45">
                {gettext("Original stories from other learners")}
              </p>
            </div>
            <.link
              id="library-community-shelf-see-all"
              navigate={language_path(@language, "/community")}
              class="shrink-0 text-xs font-semibold text-primary transition-colors hover:text-primary/80"
            >
              {gettext("Explore")} →
            </.link>
          </div>

          <div class="flex snap-x gap-3 overflow-x-auto px-0.5 pb-2 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden">
            <.story_card
              :for={card <- @community_shelf_cards}
              card={card}
              language={@language}
              dom_id={"community-shelf-card-#{card.id}"}
              prefix="community-shelf-story"
              variant="shelf"
            />
          </div>
        </section>

        <section id="browse-stories" class="space-y-4 scroll-mt-4">
          <div class="flex items-end justify-between gap-3 px-0.5">
            <div>
              <h2 class="text-xs font-semibold uppercase tracking-[0.22em] text-base-content/55">
                {gettext("Browse stories")}
              </h2>
              <p class="mt-0.5 text-sm text-base-content/50">
                {gettext("Search, filter, and find your next read")}
              </p>
            </div>
            <p
              id="library-count"
              class="shrink-0 text-xs font-medium tabular-nums text-base-content/45"
            >
              {count_label(@total_count)}
            </p>
          </div>

          <form
            id="library-search-form"
            phx-change="search_changed"
            phx-submit="search_submitted"
            class="relative"
          >
            <span class="pointer-events-none absolute inset-y-0 left-3.5 flex items-center text-base-content/40">
              <.icon name="hero-magnifying-glass" class="size-4" />
            </span>
            <input
              type="search"
              id="library-search-input"
              name="q"
              value={@query}
              phx-debounce="250"
              placeholder={search_placeholder(@language)}
              autocomplete="off"
              aria-label={gettext("Search stories by word")}
              class="input min-h-12 w-full rounded-2xl border-base-300/70 bg-base-100/70 pl-10 pr-10 text-sm shadow-sm transition-shadow focus:border-primary focus:shadow-md"
            />
            <button
              :if={@query != ""}
              type="button"
              id="library-search-clear"
              phx-click="clear_search"
              aria-label={gettext("Clear search")}
              class="absolute inset-y-0 right-2.5 flex items-center justify-center text-base-content/45 transition-colors hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </form>

          <p
            :if={@query == ""}
            id="library-search-hint"
            class="flex flex-wrap items-center gap-x-1.5 gap-y-0.5 px-0.5 text-[0.7rem] leading-relaxed text-base-content/45"
          >
            <.icon name="hero-sparkles" class="size-3.5 shrink-0 text-primary/60" />
            <span>
              {search_hint(@language)}
            </span>
          </p>

          <div
            :if={@query != ""}
            id="library-search-summary"
            class="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-primary/20 bg-primary/8 px-3.5 py-2.5"
          >
            <div class="flex min-w-0 items-center gap-2">
              <.icon name="hero-sparkles" class="size-4 shrink-0 text-primary" />
              <p class="min-w-0 text-xs leading-relaxed text-base-content/75 sm:text-sm">
                {gettext("Showing stories containing")}
                <span class="font-semibold text-base-content">“{@query}”</span>
                <span class="text-base-content/50">· {gettext("most frequent first")}</span>
              </p>
            </div>
            <p class="shrink-0 text-[0.7rem] font-medium tabular-nums text-primary/80">
              {search_rank_label(@total_count)}
            </p>
          </div>

          <nav
            id="library-category-filters"
            aria-label={gettext("Filter by story category")}
            class="flex gap-2 overflow-x-auto pb-0.5 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
          >
            <button
              type="button"
              id="filter-category-all"
              phx-click="filter_category"
              phx-value-category="all"
              aria-pressed={to_string(@selected_category == "all")}
              class={category_pill_class(@selected_category == "all")}
            >
              {gettext("All")}
            </button>
            <button
              type="button"
              id="filter-category-official"
              phx-click="filter_category"
              phx-value-category="official"
              aria-pressed={to_string(@selected_category == "official")}
              class={category_pill_class(@selected_category == "official")}
            >
              {gettext("Library")}
              <span class="tabular-nums opacity-65">{@official_count}</span>
            </button>
            <button
              type="button"
              id="filter-category-community"
              phx-click="filter_category"
              phx-value-category="community"
              aria-pressed={to_string(@selected_category == "community")}
              class={category_pill_class(@selected_category == "community")}
            >
              {gettext("Community")}
              <span class="tabular-nums opacity-65">{@community_count}</span>
            </button>
            <button
              :if={@current_user}
              type="button"
              id="filter-category-mine"
              phx-click="filter_category"
              phx-value-category="mine"
              aria-pressed={to_string(@selected_category == "mine")}
              class={category_pill_class(@selected_category == "mine")}
            >
              {gettext("Mine")}
              <span class="tabular-nums opacity-65">{@mine_count}</span>
            </button>
          </nav>

          <nav
            id="hsk-filters"
            aria-label={gettext("Filter by level")}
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
              {gettext("All levels")}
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
              <span class={["size-2 rounded-full", level_dot_class(level)]}></span> {Languages.level_label(
                @language,
                level
              )}
            </button>
          </nav>

          <div
            id="story-grid"
            phx-update="stream"
            class="grid grid-cols-2 gap-x-3 gap-y-5 sm:gap-x-4 sm:gap-y-6 md:grid-cols-3 lg:grid-cols-4"
          >
            <.story_card
              :for={{dom_id, card} <- @streams.stories}
              dom_id={dom_id}
              card={card}
              language={@language}
              prefix="story"
              variant="grid"
            />
          </div>

          <div :if={@has_more?} class="flex justify-center pt-1">
            <.link
              id="library-load-more"
              patch={
                browse_path(
                  @query,
                  @selected_level,
                  @selected_category,
                  @page + 1,
                  @library_base_path
                )
              }
              class="inline-flex min-h-11 items-center justify-center gap-2 rounded-full border border-base-300/70 bg-base-200/60 px-5 py-2.5 text-sm font-semibold text-base-content/75 transition-all duration-150 hover:border-primary/35 hover:bg-base-200 hover:text-base-content active:scale-95"
            >
              {gettext("Load more stories")}
              <.icon name="hero-chevron-down" class="size-4" />
            </.link>
          </div>

          <div
            :if={@empty?}
            id="library-empty"
            class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
          >
            <.icon name="hero-book-open" class="mx-auto size-8 text-base-content/35" />
            <p class="mt-3 text-sm font-medium text-base-content/75">
              <%= if @filtering? do %>
                {gettext("No stories match these filters")}
              <% else %>
                {gettext("No stories yet")}
              <% end %>
            </p>
            <p class="mt-1 text-xs leading-relaxed text-base-content/50">
              <%= if @filtering? do %>
                {gettext("Try another level, category, or search term.")}
              <% else %>
                {gettext("Published stories graded by level will appear here.")}
              <% end %>
            </p>
            <button
              :if={@filtering?}
              type="button"
              id="library-clear-filter"
              phx-click="clear_filters"
              class="mt-4 inline-flex min-h-11 items-center rounded-full bg-primary px-4 py-2 text-sm font-semibold text-primary-content"
            >
              {gettext("Clear filters")}
            </button>
          </div>
        </section>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".LibraryHome">
        export default {
          mounted() {
            this.handleEvent("scroll-to-browse", () => {
              window.requestAnimationFrame(() => {
                window.requestAnimationFrame(() => {
                  const target = document.getElementById("browse-stories");
                  if (!target) return;
                  const reduced =
                    window.matchMedia &&
                    window.matchMedia("(prefers-reduced-motion: reduce)").matches;
                  target.scrollIntoView({
                    behavior: reduced ? "auto" : "smooth",
                    block: "start"
                  });
                });
              });
            });
          }
        };
      </script>
    </Layouts.app>
    """
  end
end
