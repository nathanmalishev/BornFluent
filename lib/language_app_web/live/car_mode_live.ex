defmodule LanguageAppWeb.CarModeLive do
  @moduledoc """
  Hands-free Car Mode (`/car-mode`).

  Step 1 lets the learner select a whole HSK category or individual published
  stories (official, community, and their own custom stories). Step 2
  configures shadow-reading pauses, sentence repetition, and story repetition.
  Step 3 auto-plays through the selected stories using each chapter's audio
  with a dedicated control bar for pause, sentence navigation, and story
  navigation.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{CustomStories, Library, Settings, Storage}
  alias LanguageApp.Settings.UserSettings
  alias LanguageAppWeb.ReaderHelpers

  @max_story_repeats 50
  @story_page_size 6
  @car_param_keys ~w(
    step stories shadow english shadow_mode pause custom repeat_sentence repeat_pause repeat_custom
    repeat_story repeat_count speed
    story story_id story_play chapter sentence t playing finished
  )

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns[:current_user]
    settings = settings_for(user)
    available_stories = load_available_stories(user, socket.assigns.language_code || "zh")
    levels = available_stories |> Enum.map(& &1.hsk_level) |> Enum.uniq() |> Enum.sort()

    {:ok,
     socket
     |> assign(:page_title, gettext("Car mode"))
     |> assign(:step, :select)
     |> assign(:available_stories, available_stories)
     |> assign(:stories_by_id, Map.new(available_stories, &{&1.id, &1}))
     |> assign(:levels, levels)
     |> assign(:selected_story_ids, [])
     |> assign(:shadow_enabled, settings.shadow_reading)
     |> assign(:shadow_mode, false)
     |> assign(:shadow_pause_seconds, settings.shadow_pause_seconds)
     |> assign(
       :shadow_pause_custom?,
       not ReaderHelpers.pause_preset?(settings.shadow_pause_seconds)
     )
     |> assign(:repeat_sentence, false)
     |> assign(:repeat_pause_seconds, settings.repeat_pause_seconds)
     |> assign(
       :repeat_pause_custom?,
       not ReaderHelpers.pause_preset?(settings.repeat_pause_seconds)
     )
     |> assign(:repeat_story, false)
     |> assign(:repeat_story_count, 2)
     |> assign(:playback_speed, settings.playback_speed)
     |> assign(:playlist, [])
     |> assign(:story_index, 0)
     |> assign(:story_play_number, 1)
     |> assign(:current_story, nil)
     |> assign(:story_chapters, [])
     |> assign(:chapter_index, 0)
     |> assign(:current_chapter, nil)
     |> assign(:chapter_audio_url, nil)
     |> assign(:sentences, [])
     |> assign(:sentence_index, 0)
     |> assign(:current_sentence, nil)
     |> assign(:preload_audio_urls, [])
     |> assign(:next_story_audio_url, nil)
     |> assign(:playing?, false)
     |> assign(:seek_ms, 0)
     |> assign(:seek_request, 0)
     |> assign(:checkpoint_saved_at, 0)
     |> assign(:finished?, false)
     |> assign(:can_prev_sentence?, false)
     |> assign(:can_next_sentence?, false)
     |> assign(:story_search, "")
     |> assign(:story_page, 1)
     |> assign(:filtered_stories, [])
     |> assign(:filtered_story_count, 0)
     |> assign(:story_page_count, 1)
     |> assign(:paged_stories, [])
     |> assign(:synced_query, nil)
     |> assign_story_pagination()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    params =
      params
      |> Map.take(@car_param_keys)
      |> Enum.filter(fn {_key, value} -> is_binary(value) end)
      |> Map.new()

    query = URI.encode_query(params)

    if socket.assigns[:synced_query] == query do
      {:noreply, socket}
    else
      socket = socket |> apply_car_params(params) |> assign(:synced_query, query)

      if query == "" do
        {:noreply, socket}
      else
        canonical = socket.assigns |> car_params_from_assigns() |> URI.encode_query()

        if canonical == query do
          {:noreply, socket}
        else
          {:noreply,
           socket
           |> assign(:synced_query, canonical)
           |> push_patch(
             to: car_path(canonical, route_prefix(URI.parse(uri).path || "/")),
             replace: true
           )}
        end
      end
    end
  end

  ## Selection events

  @impl true
  def handle_event(
        "toggle_story",
        %{"story-id" => story_id},
        %{assigns: %{step: :select}} = socket
      ) do
    with id when is_integer(id) <- parse_integer(story_id),
         true <- Map.has_key?(socket.assigns.stories_by_id, id) do
      selected = toggle_id(socket.assigns.selected_story_ids, id)

      {:noreply,
       socket
       |> assign(:selected_story_ids, selected)
       |> sync_car_url()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_category", %{"level" => level}, %{assigns: %{step: :select}} = socket) do
    level = parse_integer(level)
    level_ids = story_ids_for_level(socket.assigns.available_stories, level)
    selected = socket.assigns.selected_story_ids

    selected =
      if level_ids != [] and Enum.all?(level_ids, &(&1 in selected)) do
        Enum.reject(selected, &(&1 in level_ids))
      else
        Enum.reduce(level_ids, selected, fn id, acc ->
          if id in acc, do: acc, else: acc ++ [id]
        end)
      end

    {:noreply,
     socket
     |> assign(:selected_story_ids, selected)
     |> sync_car_url()}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_story_ids, [])
     |> sync_car_url()}
  end

  def handle_event("search_stories", params, %{assigns: %{step: :select}} = socket)
      when is_map(params) do
    value =
      case ReaderHelpers.first_present_param(params, ["value", "search"]) do
        value when is_binary(value) -> value
        _ -> ""
      end

    {:noreply,
     socket
     |> assign(:story_search, value)
     |> assign(:story_page, 1)
     |> assign_story_pagination()}
  end

  def handle_event("clear_story_search", _params, %{assigns: %{step: :select}} = socket) do
    {:noreply,
     socket
     |> assign(:story_search, "")
     |> assign(:story_page, 1)
     |> assign_story_pagination()}
  end

  def handle_event("prev_story_page", _params, %{assigns: %{step: :select}} = socket) do
    {:noreply,
     socket
     |> assign(:story_page, max(1, socket.assigns.story_page - 1))
     |> assign_story_pagination()}
  end

  def handle_event("next_story_page", _params, %{assigns: %{step: :select}} = socket) do
    {:noreply,
     socket
     |> assign(:story_page, socket.assigns.story_page + 1)
     |> assign_story_pagination()}
  end

  def handle_event("continue_to_options", _params, socket) do
    if socket.assigns.selected_story_ids == [] do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> assign(:step, :options)
       |> sync_car_url()}
    end
  end

  def handle_event("back_to_select", _params, socket) do
    {:noreply,
     socket
     |> assign(:step, :select)
     |> sync_car_url()}
  end

  ## Option events

  def handle_event("toggle_car_shadow", _params, socket) do
    {:noreply,
     socket
     |> assign(:shadow_enabled, not socket.assigns.shadow_enabled)
     |> sync_car_url()}
  end

  def handle_event("toggle_car_shadow_mode", _params, socket) do
    {:noreply,
     socket
     |> assign(:shadow_mode, not socket.assigns.shadow_mode)
     |> sync_car_url()}
  end

  def handle_event("set_car_shadow_pause", %{"custom" => "true"}, socket) do
    {:noreply,
     socket
     |> assign(:shadow_pause_custom?, true)
     |> sync_car_url()}
  end

  def handle_event("set_car_shadow_pause", params, socket) when is_map(params) do
    value =
      ReaderHelpers.first_present_param(params, ["value", "seconds", "shadow_pause_seconds"])

    case ReaderHelpers.parse_pause_seconds(value) do
      nil ->
        {:noreply, socket}

      seconds ->
        custom? =
          if params["preset"] == "true" do
            false
          else
            socket.assigns.shadow_pause_custom?
          end

        {:noreply,
         socket
         |> assign(:shadow_pause_custom?, custom?)
         |> assign(:shadow_pause_seconds, seconds)
         |> sync_car_url()}
    end
  end

  def handle_event("set_car_repeat_pause", %{"custom" => "true"}, socket) do
    {:noreply,
     socket
     |> assign(:repeat_pause_custom?, true)
     |> sync_car_url()}
  end

  def handle_event("set_car_repeat_pause", params, socket) when is_map(params) do
    value =
      ReaderHelpers.first_present_param(params, ["value", "seconds", "repeat_pause_seconds"])

    case ReaderHelpers.parse_pause_seconds(value) do
      nil ->
        {:noreply, socket}

      seconds ->
        custom? =
          if params["preset"] == "true" do
            false
          else
            socket.assigns.repeat_pause_custom?
          end

        {:noreply,
         socket
         |> assign(:repeat_pause_custom?, custom?)
         |> assign(:repeat_pause_seconds, seconds)
         |> sync_car_url()}
    end
  end

  def handle_event("toggle_car_repeat_sentence", _params, socket) do
    {:noreply,
     socket
     |> assign(:repeat_sentence, not socket.assigns.repeat_sentence)
     |> sync_car_url()}
  end

  def handle_event("toggle_car_repeat_story", _params, socket) do
    {:noreply,
     socket
     |> assign(:repeat_story, not socket.assigns.repeat_story)
     |> sync_car_url()}
  end

  def handle_event("set_car_repeat_count", params, socket) when is_map(params) do
    value =
      ReaderHelpers.first_present_param(params, ["value", "count", "story_repeat_count"])

    case parse_integer(value) do
      count when is_integer(count) and count >= 1 and count <= @max_story_repeats ->
        {:noreply,
         socket
         |> assign(:repeat_story_count, count)
         |> sync_car_url()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("start_car_mode", _params, socket) do
    playlist = socket.assigns.selected_story_ids

    if playlist == [] do
      {:noreply, socket}
    else
      {:noreply, socket |> start_playlist(playlist) |> sync_car_url()}
    end
  end

  ## Playback events

  def handle_event(
        "car_toggle_play",
        _params,
        %{assigns: %{step: :play, finished?: false}} = socket
      ) do
    {:noreply,
     socket
     |> assign(:playing?, not socket.assigns.playing?)
     |> sync_car_url()}
  end

  def handle_event("car_toggle_play", _params, socket), do: {:noreply, socket}

  def handle_event(
        "car_media_play",
        _params,
        %{assigns: %{step: :play, finished?: false}} = socket
      ) do
    {:noreply,
     socket
     |> assign(:playing?, true)
     |> sync_car_url()}
  end

  def handle_event("car_media_play", _params, socket), do: {:noreply, socket}

  def handle_event(
        "car_media_pause",
        _params,
        %{assigns: %{step: :play, finished?: false}} = socket
      ) do
    {:noreply,
     socket
     |> assign(:playing?, false)
     |> sync_car_url()}
  end

  def handle_event("car_media_pause", _params, socket), do: {:noreply, socket}

  def handle_event(
        "car_seek_to_ms",
        %{"time_ms" => time_ms} = params,
        %{assigns: %{step: :play, finished?: false}} = socket
      ) do
    current_chapter = socket.assigns.current_chapter

    with %{} = current_chapter <- current_chapter,
         true <- current_chapter.id == parse_integer(params["chapter_id"]),
         ms when is_integer(ms) and ms >= 0 <- parse_integer(time_ms) do
      {:noreply,
       socket
       |> assign(:seek_ms, ms)
       |> assign(:seek_request, socket.assigns.seek_request + 1)
       |> sync_car_url()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("car_seek_to_ms", _params, socket), do: {:noreply, socket}

  def handle_event("car_english_audio_url", params, socket) when is_map(params) do
    {:reply, english_audio_url_reply(socket, params), socket}
  end

  def handle_event("car_english_audio_url", _params, socket), do: {:reply, %{url: nil}, socket}

  def handle_event("car_playback_blocked", _params, socket) do
    {:noreply,
     socket
     |> assign(:playing?, false)
     |> sync_car_url()}
  end

  def handle_event("car_prev_sentence", _params, socket) do
    {:noreply, socket |> move_car_sentence(-1) |> sync_car_url()}
  end

  def handle_event("car_next_sentence", _params, socket) do
    {:noreply, socket |> move_car_sentence(1) |> sync_car_url()}
  end

  def handle_event("car_prev_story", _params, socket) do
    {:noreply, socket |> jump_car_story(-1) |> sync_car_url()}
  end

  def handle_event("car_next_story", _params, socket) do
    {:noreply, socket |> jump_car_story(1) |> sync_car_url()}
  end

  def handle_event("car_sentence_changed", %{"sentence_id" => sentence_id} = params, socket) do
    with id when is_integer(id) <- parse_integer(sentence_id),
         index when is_integer(index) <-
           Enum.find_index(socket.assigns.sentences, &(&1.id == id)) do
      sentence = Enum.at(socket.assigns.sentences, index)

      seek_ms =
        case parse_integer(params["time_ms"]) do
          ms when is_integer(ms) and ms >= 0 -> ms
          _ -> sentence.start_ms
        end

      {:noreply,
       socket
       |> assign(:sentence_index, index)
       |> assign(:current_sentence, sentence)
       |> assign(:seek_ms, seek_ms)
       |> assign_sentence_nav_flags()
       |> sync_car_url()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("car_playback_position", %{"chapter_id" => chapter_id} = params, socket) do
    current_chapter = socket.assigns.current_chapter

    with true <- socket.assigns.step == :play and not socket.assigns.finished?,
         %{} = current_chapter <- current_chapter,
         true <- current_chapter.id == parse_integer(chapter_id),
         true <- parse_integer(params["seek_request"]) == socket.assigns.seek_request,
         ms when is_integer(ms) and ms >= 0 <- parse_integer(params["time_ms"]) do
      {:noreply,
       socket
       |> assign(:seek_ms, ms)
       |> sync_car_url()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("car_reconcile_checkpoint", params, socket) when is_map(params) do
    current_chapter = socket.assigns.current_chapter

    with true <- socket.assigns.step == :play and not socket.assigns.finished?,
         %{} = current_chapter <- current_chapter,
         true <- current_chapter.id == parse_integer(params["chapter_id"]),
         true <- checkpoint_story_matches?(params["story_id"], socket.assigns.current_story),
         ms when is_integer(ms) and ms >= 0 <- parse_integer(params["time_ms"]),
         true <- ms <= chapter_duration_ms(current_chapter),
         saved_at when is_integer(saved_at) <- parse_integer(params["saved_at"]),
         true <- fresh_checkpoint?(saved_at),
         true <- saved_at > (socket.assigns[:checkpoint_saved_at] || 0) do
      playing = parse_bool_param(params["playing"], socket.assigns.playing?)

      socket =
        socket
        |> assign(:seek_ms, ms)
        |> assign(:playing?, playing)
        |> assign(:checkpoint_saved_at, saved_at)
        |> assign(:seek_request, socket.assigns.seek_request + 1)
        |> apply_checkpoint_sentence(params["sentence_id"])
        |> sync_car_url()

      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("car_chapter_ended", %{"chapter_id" => chapter_id}, socket) do
    current_chapter = socket.assigns.current_chapter

    if (socket.assigns.step == :play and not socket.assigns.finished? and current_chapter) &&
         current_chapter.id == parse_integer(chapter_id) do
      {:noreply, socket |> after_chapter_ended() |> sync_car_url()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("change_stories", _params, socket) do
    {:noreply,
     socket
     |> assign(:step, :select)
     |> assign(:playing?, false)
     |> assign(:finished?, false)
     |> sync_car_url()}
  end

  def handle_event("restart_queue", _params, socket) do
    playlist = socket.assigns.playlist
    playlist = if playlist == [], do: socket.assigns.selected_story_ids, else: playlist

    if playlist == [] do
      {:noreply, socket |> assign(:step, :select) |> sync_car_url()}
    else
      {:noreply, socket |> start_playlist(playlist) |> sync_car_url()}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @doc false
  def english_audio_url_reply(%{assigns: assigns}, params) when is_map(params) do
    current_chapter = assigns[:current_chapter]
    key = params["key"]

    with :play <- assigns[:step],
         %{} = current_chapter <- current_chapter,
         true <- current_chapter.id == parse_integer(params["chapter_id"]),
         true <- is_binary(key) and String.trim(key) != "",
         true <- english_audio_key_allowed?(current_chapter, key),
         true <- english_audio_sentence_allowed?(current_chapter, params["sentence_id"], key) do
      %{url: resolve_audio_url(key)}
    else
      _ -> %{url: nil}
    end
  end

  def english_audio_url_reply(_socket, _params), do: %{url: nil}

  ## Data loading

  defp settings_for(nil), do: %UserSettings{}
  defp settings_for(%{id: user_id}), do: Settings.get_user_settings(user_id)

  defp load_available_stories(user, language_code) do
    viewer_id = user && user.id

    official =
      Library.list_published_stories(nil, language: language_code)
      |> Enum.map(&story_card(&1, :official, nil, user))

    community =
      CustomStories.list_community_stories(nil, viewer_id: viewer_id, language: language_code)
      |> Enum.map(fn %{story: story, author_username: author_username} ->
        story_card(story, :community, author_username, user)
      end)

    (official ++ community)
    |> Enum.uniq_by(& &1.id)
    |> Enum.filter(&(&1.chapter_count > 0))
  end

  defp story_card(story, kind, author_username, user) do
    %{
      id: story.id,
      title_zh: story.title_zh,
      title_en: story.title_en,
      hsk_level: story.hsk_level,
      level_label: LanguageApp.Languages.level_label(story.language_code, story.hsk_level),
      chapter_count: length(story.chapters || []),
      kind: kind,
      author_username: author_username,
      yours?: not is_nil(user) and story.author_id == user.id
    }
  end

  defp load_story_chapters(story_id) do
    case Library.get_published_story_with_content(story_id) do
      nil ->
        []

      story ->
        story.chapters
        |> Enum.sort_by(& &1.position)
        |> Enum.map(&build_car_chapter/1)
        |> Enum.filter(&(&1.has_audio? and &1.sentences != []))
    end
  end

  defp build_car_chapter(chapter) do
    sentences =
      (chapter.sentences || [])
      |> Enum.sort_by(& &1.position)
      |> Enum.map(&build_car_sentence/1)

    audio_url = resolve_audio_url(chapter.audio_url)

    duration_ms =
      case chapter.audio_duration_ms do
        ms when is_integer(ms) and ms > 0 -> ms
        _ -> sentences |> Enum.map(& &1.end_ms) |> Enum.max(fn -> 0 end)
      end

    %{
      id: chapter.id,
      position: chapter.position,
      title_zh: chapter.title_zh,
      title_en: chapter.title_en,
      audio_url: audio_url,
      has_audio?: is_binary(audio_url),
      duration_ms: duration_ms,
      sentences: sentences
    }
  end

  defp build_car_sentence(sentence) do
    start_ms = sentence.audio_start_ms || 0

    max_token_end_ms =
      (sentence.tokens || [])
      |> Enum.map(&(&1.end_ms || 0))
      |> Enum.max(fn -> 0 end)

    end_ms =
      case sentence.audio_end_ms do
        end_ms when is_integer(end_ms) -> end_ms
        _ -> start_ms + max_token_end_ms
      end

    end_ms = max(end_ms, start_ms + 1)

    pause_points =
      ReaderHelpers.sentence_pause_points(
        sentence.zh_text,
        sentence.tokens || [],
        start_ms,
        end_ms
      )

    boundary_ms = List.last(pause_points) || end_ms

    %{
      id: sentence.id,
      chapter_id: sentence.chapter_id,
      position: sentence.position,
      zh_text: sentence.zh_text,
      pinyin: sentence.pinyin,
      en_text: sentence.en_text,
      english_audio_key: normalize_audio_key(sentence.english_audio_url),
      english_audio_url: resolve_audio_url(sentence.english_audio_url),
      start_ms: start_ms,
      end_ms: end_ms,
      boundary_ms: boundary_ms,
      pause_points: pause_points
    }
  end

  defp resolve_audio_url(key) when is_binary(key) do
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

  defp resolve_audio_url(_key), do: nil

  defp normalize_audio_key(key) when is_binary(key) do
    case String.trim(key) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_audio_key(_key), do: nil

  ## Playback state machine

  defp start_playlist(socket, playlist) do
    socket =
      socket
      |> assign(:playlist, playlist)
      |> assign(:finished?, false)
      |> assign(:playing?, true)
      |> assign(:step, :play)

    case load_playable_story(socket, 0) do
      {:ok, socket} ->
        socket

      :finished ->
        socket
        |> assign(:playing?, false)
        |> assign(:finished?, true)
        |> assign(:current_story, nil)
        |> assign(:story_chapters, [])
        |> assign(:current_chapter, nil)
        |> assign(:chapter_audio_url, nil)
        |> assign(:sentences, [])
        |> assign(:current_sentence, nil)
        |> assign(:preload_audio_urls, [])
        |> assign(:next_story_audio_url, nil)
        |> assign_sentence_nav_flags()
    end
  end

  defp load_playable_story(socket, index) do
    if index >= length(socket.assigns.playlist) do
      :finished
    else
      case load_story_at(socket, index) do
        {:ok, socket} -> {:ok, socket}
        :error -> load_playable_story(socket, index + 1)
      end
    end
  end

  defp load_story_at(socket, index) do
    playlist = socket.assigns.playlist

    if index >= 0 and index < length(playlist) do
      story_id = Enum.at(playlist, index)

      case load_story_chapters(story_id) do
        [] ->
          :error

        chapters ->
          story =
            Map.get(socket.assigns.stories_by_id, story_id) ||
              %{
                id: story_id,
                title_zh: gettext("Story"),
                title_en: nil,
                hsk_level: nil,
                kind: :official,
                author_username: nil,
                yours?: false
              }

          {:ok,
           socket
           |> assign(:story_index, index)
           |> assign(:story_play_number, 1)
           |> assign(:current_story, story)
           |> assign(:story_chapters, chapters)
           |> assign(:next_story_audio_url, next_story_audio_url(socket, index))
           |> assign(:seek_ms, 0)
           |> assign(:seek_request, socket.assigns.seek_request + 1)
           |> load_chapter(0)}
      end
    else
      :error
    end
  end

  defp load_chapter(socket, chapter_index) do
    chapters = socket.assigns.story_chapters

    case Enum.at(chapters, chapter_index) do
      nil ->
        socket

      chapter ->
        sentences = chapter.sentences
        sentence = List.first(sentences)

        socket
        |> assign(:chapter_index, chapter_index)
        |> assign(:current_chapter, chapter)
        |> assign(:chapter_audio_url, chapter.audio_url)
        |> assign(:sentences, sentences)
        |> assign(:sentence_index, 0)
        |> assign(:current_sentence, sentence)
        |> assign_sentence_nav_flags()
        |> assign_preload_audio_urls()
    end
  end

  defp assign_preload_audio_urls(socket) do
    assigns = socket.assigns
    chapters = assigns[:story_chapters] || []
    chapter_index = assigns[:chapter_index] || 0
    current_url = assigns[:chapter_audio_url]

    next_chapter_url =
      case Enum.at(chapters, chapter_index + 1) do
        %{audio_url: url} when is_binary(url) -> url
        _ -> nil
      end

    repeat_url =
      if is_nil(next_chapter_url) and assigns[:repeat_story] and
           (assigns[:story_play_number] || 1) < effective_story_plays(socket) do
        case Enum.at(chapters, 0) do
          %{audio_url: url} when is_binary(url) -> url
          _ -> nil
        end
      end

    urls =
      [next_chapter_url, repeat_url, assigns[:next_story_audio_url]]
      |> Enum.filter(&is_binary/1)
      |> Enum.reject(&(&1 == current_url))
      |> Enum.uniq()

    assign(socket, :preload_audio_urls, urls)
  end

  defp next_story_audio_url(socket, current_story_index) do
    playlist = socket.assigns.playlist

    playlist
    |> Enum.drop(current_story_index + 1)
    |> Enum.find_value(fn story_id ->
      case load_story_chapters(story_id) do
        [%{audio_url: url} | _] when is_binary(url) -> url
        _ -> nil
      end
    end)
  end

  defp assign_sentence_nav_flags(socket) do
    chapters = socket.assigns[:story_chapters] || []
    chapter_index = socket.assigns[:chapter_index] || 0
    sentence_index = socket.assigns[:sentence_index] || 0

    socket
    |> assign(
      :can_prev_sentence?,
      not is_nil(sentence_target(chapters, chapter_index, sentence_index, -1))
    )
    |> assign(
      :can_next_sentence?,
      not is_nil(sentence_target(chapters, chapter_index, sentence_index, 1))
    )
  end

  defp move_car_sentence(socket, delta) do
    if socket.assigns.step != :play or socket.assigns.finished? do
      socket
    else
      chapters = socket.assigns.story_chapters

      case sentence_target(
             chapters,
             socket.assigns.chapter_index,
             socket.assigns.sentence_index,
             delta
           ) do
        nil ->
          socket

        {chapter_index, sentence_index} when chapter_index == socket.assigns.chapter_index ->
          sentence = Enum.at(socket.assigns.sentences, sentence_index)

          socket
          |> assign(:sentence_index, sentence_index)
          |> assign(:current_sentence, sentence)
          |> assign(:seek_ms, sentence.start_ms)
          |> assign(:seek_request, socket.assigns.seek_request + 1)
          |> assign_sentence_nav_flags()

        {chapter_index, sentence_index} ->
          chapter = Enum.at(chapters, chapter_index)
          sentence = Enum.at(chapter.sentences, sentence_index)

          socket
          |> assign(:seek_ms, sentence.start_ms)
          |> assign(:seek_request, socket.assigns.seek_request + 1)
          |> assign(:chapter_index, chapter_index)
          |> assign(:current_chapter, chapter)
          |> assign(:chapter_audio_url, chapter.audio_url)
          |> assign(:sentences, chapter.sentences)
          |> assign(:sentence_index, sentence_index)
          |> assign(:current_sentence, sentence)
          |> assign_sentence_nav_flags()
          |> assign_preload_audio_urls()
      end
    end
  end

  defp jump_car_story(socket, delta) do
    if socket.assigns.step != :play or socket.assigns.finished? do
      socket
    else
      target_index = socket.assigns.story_index + delta

      case load_story_at(socket, target_index) do
        {:ok, socket} ->
          socket
          |> assign(:finished?, false)
          |> assign(:playing?, socket.assigns.playing?)

        :error ->
          socket
      end
    end
  end

  defp after_chapter_ended(socket) do
    chapters = socket.assigns.story_chapters
    next_chapter_index = socket.assigns.chapter_index + 1

    if next_chapter_index < length(chapters) do
      socket
      |> assign(:seek_ms, 0)
      |> assign(:seek_request, socket.assigns.seek_request + 1)
      |> assign(:playing?, true)
      |> load_chapter(next_chapter_index)
    else
      after_story_ended(socket)
    end
  end

  defp after_story_ended(socket) do
    if socket.assigns.story_play_number < effective_story_plays(socket) do
      socket
      |> assign(:story_play_number, socket.assigns.story_play_number + 1)
      |> assign(:seek_ms, 0)
      |> assign(:seek_request, socket.assigns.seek_request + 1)
      |> assign(:playing?, true)
      |> load_chapter(0)
    else
      case load_playable_story(socket, socket.assigns.story_index + 1) do
        {:ok, socket} ->
          socket
          |> assign(:playing?, true)
          |> assign(:finished?, false)

        :finished ->
          socket
          |> assign(:playing?, false)
          |> assign(:finished?, true)
          |> assign_sentence_nav_flags()
      end
    end
  end

  defp effective_story_plays(socket) do
    if socket.assigns.repeat_story do
      max(socket.assigns.repeat_story_count, 1)
    else
      1
    end
  end

  defp sentence_target(chapters, chapter_index, sentence_index, delta) do
    current_chapter = Enum.at(chapters, chapter_index)

    cond do
      is_nil(current_chapter) or current_chapter.sentences == [] ->
        nil

      delta > 0 and sentence_index + 1 < length(current_chapter.sentences) ->
        {chapter_index, sentence_index + 1}

      delta > 0 ->
        find_next_chapter(chapters, chapter_index + 1)

      delta < 0 and sentence_index > 0 ->
        {chapter_index, sentence_index - 1}

      delta < 0 ->
        find_prev_chapter(chapters, chapter_index - 1)

      true ->
        nil
    end
  end

  defp find_next_chapter(_chapters, index) when index < 0, do: nil

  defp find_next_chapter(chapters, index) do
    chapter = Enum.at(chapters, index)

    cond do
      is_nil(chapter) -> nil
      chapter.sentences == [] -> find_next_chapter(chapters, index + 1)
      true -> {index, 0}
    end
  end

  defp find_prev_chapter(_chapters, index) when index < 0, do: nil

  defp find_prev_chapter(chapters, index) do
    chapter = Enum.at(chapters, index)

    cond do
      is_nil(chapter) -> nil
      chapter.sentences == [] -> find_prev_chapter(chapters, index - 1)
      true -> {index, length(chapter.sentences) - 1}
    end
  end

  ## URL persistence

  defp sync_car_url(socket) do
    query = socket.assigns |> car_params_from_assigns() |> URI.encode_query()

    if socket.assigns[:synced_query] == query do
      socket
    else
      socket
      |> assign(:synced_query, query)
      |> push_patch(
        to: car_path(query, route_prefix(socket.assigns[:current_path])),
        replace: true
      )
    end
  end

  defp car_path(query, prefix) do
    base = prefix <> "/car-mode"
    if query == "", do: base, else: base <> "?#{query}"
  end

  defp car_params_from_assigns(assigns) do
    params = %{
      "step" => to_string(assigns.step),
      "stories" => Enum.map_join(assigns.selected_story_ids, ",", &to_string/1),
      "shadow" => bool_param(assigns.shadow_enabled),
      "shadow_mode" => bool_param(assigns.shadow_mode),
      "pause" => numeric_param(assigns.shadow_pause_seconds),
      "custom" => bool_param(assigns.shadow_pause_custom?),
      "repeat_sentence" => bool_param(assigns.repeat_sentence),
      "repeat_pause" => numeric_param(assigns.repeat_pause_seconds),
      "repeat_custom" => bool_param(assigns.repeat_pause_custom?),
      "repeat_story" => bool_param(assigns.repeat_story),
      "repeat_count" => Integer.to_string(assigns.repeat_story_count),
      "speed" => numeric_param(assigns.playback_speed)
    }

    if assigns.step == :play do
      params =
        params
        |> Map.put("story", Integer.to_string(assigns.story_index))

      params =
        case assigns.current_story do
          %{id: story_id} when is_integer(story_id) ->
            Map.put(params, "story_id", Integer.to_string(story_id))

          _ ->
            params
        end

      params
      |> Map.put("story_play", Integer.to_string(assigns.story_play_number))
      |> Map.put("chapter", Integer.to_string(assigns.chapter_index))
      |> Map.put("sentence", Integer.to_string(assigns.sentence_index))
      |> Map.put("t", Integer.to_string(max(0, assigns.seek_ms || 0)))
      |> Map.put("playing", bool_param(assigns.playing?))
      |> Map.put("finished", bool_param(assigns.finished?))
    else
      params
    end
  end

  defp numeric_param(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, [:short])
  end

  defp bool_param(true), do: "1"
  defp bool_param(_), do: "0"

  defp parse_bool_param(value, _default) when value in ["1", "true"], do: true
  defp parse_bool_param(value, _default) when value in ["0", "false"], do: false
  defp parse_bool_param(_value, default), do: default

  defp parse_step_param("options"), do: :options
  defp parse_step_param("play"), do: :play
  defp parse_step_param("select"), do: :select
  defp parse_step_param(_), do: :select

  defp parse_nonneg_int(value, default) do
    case parse_integer(value) do
      int when is_integer(int) and int >= 0 -> int
      _ -> default
    end
  end

  defp parse_positive_int(value, default) do
    case parse_integer(value) do
      int when is_integer(int) and int >= 1 -> int
      _ -> default
    end
  end

  defp parse_story_ids(value, stories_by_id) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&parse_integer/1)
    |> Enum.filter(&(is_integer(&1) and Map.has_key?(stories_by_id, &1)))
    |> Enum.uniq()
  end

  defp parse_story_ids(_value, _stories_by_id), do: []

  defp apply_car_params(socket, params) do
    assigns = socket.assigns
    step = parse_step_param(params["step"])

    selected_ids =
      if Map.has_key?(params, "stories") do
        parse_story_ids(params["stories"], assigns.stories_by_id)
      else
        assigns.selected_story_ids
      end

    shadow_enabled =
      case params["english"] do
        "1" -> true
        "true" -> true
        "0" -> false
        "false" -> false
        _ -> parse_bool_param(params["shadow"], assigns.shadow_enabled)
      end

    shadow_mode = parse_bool_param(params["shadow_mode"], assigns.shadow_mode)
    pause = ReaderHelpers.parse_pause_seconds(params["pause"]) || assigns.shadow_pause_seconds

    custom? =
      if Map.has_key?(params, "custom") do
        parse_bool_param(params["custom"], assigns.shadow_pause_custom?)
      else
        if Map.has_key?(params, "pause"),
          do: not ReaderHelpers.pause_preset?(pause),
          else: assigns.shadow_pause_custom?
      end

    repeat_sentence = parse_bool_param(params["repeat_sentence"], assigns.repeat_sentence)

    repeat_pause =
      ReaderHelpers.parse_pause_seconds(params["repeat_pause"]) || assigns.repeat_pause_seconds

    repeat_custom? =
      if Map.has_key?(params, "repeat_custom") do
        parse_bool_param(params["repeat_custom"], assigns.repeat_pause_custom?)
      else
        if Map.has_key?(params, "repeat_pause"),
          do: not ReaderHelpers.pause_preset?(repeat_pause),
          else: assigns.repeat_pause_custom?
      end

    repeat_story = parse_bool_param(params["repeat_story"], assigns.repeat_story)

    repeat_count =
      case parse_integer(params["repeat_count"]) do
        count when is_integer(count) and count >= 1 and count <= @max_story_repeats -> count
        _ -> assigns.repeat_story_count
      end

    speed = ReaderHelpers.parse_speed(params["speed"]) || assigns.playback_speed

    socket =
      socket
      |> assign(:selected_story_ids, selected_ids)
      |> assign(:shadow_enabled, shadow_enabled)
      |> assign(:shadow_mode, shadow_mode)
      |> assign(:shadow_pause_seconds, pause)
      |> assign(:shadow_pause_custom?, custom?)
      |> assign(:repeat_sentence, repeat_sentence)
      |> assign(:repeat_pause_seconds, repeat_pause)
      |> assign(:repeat_pause_custom?, repeat_custom?)
      |> assign(:repeat_story, repeat_story)
      |> assign(:repeat_story_count, repeat_count)
      |> assign(:playback_speed, speed)

    case step do
      :select ->
        socket
        |> assign(:step, :select)
        |> assign(:playing?, false)
        |> assign(:finished?, false)

      :options ->
        socket
        |> assign(:step, :options)
        |> assign(:playing?, false)
        |> assign(:finished?, false)

      :play ->
        if selected_ids == [] do
          socket
          |> assign(:step, :select)
          |> assign(:playing?, false)
          |> assign(:finished?, false)
        else
          if params["finished"] == "1" do
            restore_finished(socket, selected_ids)
          else
            story_index = parse_nonneg_int(params["story"], 0)
            story_id = parse_integer(params["story_id"])
            story_play_number = parse_positive_int(params["story_play"], 1)
            chapter_index = parse_nonneg_int(params["chapter"], 0)
            sentence_index = parse_nonneg_int(params["sentence"], 0)

            seek_ms =
              if Map.has_key?(params, "t"),
                do: parse_nonneg_int(params["t"], 0),
                else: nil

            playing = parse_bool_param(params["playing"], true)

            restore_playback(
              socket,
              selected_ids,
              story_index,
              story_id,
              chapter_index,
              sentence_index,
              seek_ms,
              playing,
              story_play_number
            )
          end
        end
    end
  end

  defp restore_playback(
         socket,
         playlist,
         story_index,
         story_id,
         chapter_index,
         sentence_index,
         seek_ms,
         playing,
         story_play_number
       ) do
    socket =
      socket
      |> assign(:selected_story_ids, playlist)
      |> assign(:playlist, playlist)
      |> assign(:step, :play)
      |> assign(:finished?, false)
      |> assign(:playing?, playing)
      |> assign(:story_play_number, max(story_play_number, 1))

    {resolved_index, fallback?} =
      case story_id do
        id when is_integer(id) ->
          case Enum.find_index(playlist, &(&1 == id)) do
            nil -> {0, true}
            index -> {index, false}
          end

        _ ->
          {story_index, false}
      end

    case load_story_at(socket, resolved_index) do
      {:ok, socket} ->
        if fallback? do
          socket
          |> assign(:playing?, false)
          |> assign(:story_play_number, 1)
          |> restore_chapter_position(0, 0, nil)
        else
          socket
          |> assign(:story_play_number, max(story_play_number, 1))
          |> restore_chapter_position(chapter_index, sentence_index, seek_ms)
        end

      :error ->
        case load_playable_story(socket, 0) do
          {:ok, socket} ->
            socket
            |> assign(:playing?, false)
            |> assign(:story_play_number, 1)
            |> restore_chapter_position(0, 0, nil)

          :finished ->
            restore_finished(socket, playlist)
        end
    end
  end

  defp restore_chapter_position(socket, chapter_index, sentence_index, seek_ms) do
    chapters = socket.assigns.story_chapters
    chapter_index = chapter_index |> max(0) |> min(max(length(chapters) - 1, 0))
    socket = load_chapter(socket, chapter_index)
    sentences = socket.assigns.sentences

    sentence_index =
      if sentences == [] do
        0
      else
        sentence_index |> max(0) |> min(length(sentences) - 1)
      end

    sentence = Enum.at(sentences, sentence_index)

    resolved_seek_ms =
      cond do
        is_integer(seek_ms) and seek_ms >= 0 -> seek_ms
        sentence -> sentence.start_ms
        true -> 0
      end

    socket
    |> assign(:sentence_index, sentence_index)
    |> assign(:current_sentence, sentence)
    |> assign(:seek_ms, resolved_seek_ms)
    |> assign(:seek_request, socket.assigns.seek_request + 1)
    |> assign_sentence_nav_flags()
  end

  defp restore_finished(socket, playlist) do
    socket
    |> assign(:selected_story_ids, playlist)
    |> assign(:playlist, playlist)
    |> assign(:step, :play)
    |> assign(:finished?, true)
    |> assign(:playing?, false)
    |> assign(:story_index, max(length(playlist) - 1, 0))
    |> assign(:story_play_number, 1)
    |> assign(:story_chapters, [])
    |> assign(:chapter_index, 0)
    |> assign(:current_story, nil)
    |> assign(:current_chapter, nil)
    |> assign(:chapter_audio_url, nil)
    |> assign(:sentences, [])
    |> assign(:sentence_index, 0)
    |> assign(:current_sentence, nil)
    |> assign(:preload_audio_urls, [])
    |> assign(:next_story_audio_url, nil)
    |> assign_sentence_nav_flags()
  end

  @checkpoint_max_age_ms 24 * 60 * 60 * 1000
  @checkpoint_future_skew_ms 5 * 60 * 1000

  defp english_audio_key_allowed?(chapter, key) do
    Enum.any?(chapter.sentences, fn sentence ->
      sentence[:english_audio_key] == key
    end)
  end

  defp english_audio_sentence_allowed?(chapter, sentence_id, key) do
    case parse_integer(sentence_id) do
      nil ->
        is_nil(sentence_id) or sentence_id in ["", nil]

      id ->
        Enum.any?(chapter.sentences, fn sentence ->
          sentence.id == id and sentence[:english_audio_key] == key
        end)
    end
  end

  defp chapter_duration_ms(chapter) do
    case chapter[:duration_ms] do
      ms when is_integer(ms) and ms > 0 -> ms
      _ -> chapter.sentences |> Enum.map(& &1.end_ms) |> Enum.max(fn -> 0 end)
    end
  end

  defp checkpoint_story_matches?(nil, _current_story), do: true
  defp checkpoint_story_matches?("", _current_story), do: true

  defp checkpoint_story_matches?(story_id, %{id: current_story_id}) do
    parse_integer(story_id) == current_story_id
  end

  defp checkpoint_story_matches?(_story_id, _current_story), do: false

  defp fresh_checkpoint?(saved_at) do
    now = System.system_time(:millisecond)
    saved_at <= now + @checkpoint_future_skew_ms and now - saved_at <= @checkpoint_max_age_ms
  end

  defp apply_checkpoint_sentence(socket, sentence_id) do
    with id when is_integer(id) <- parse_integer(sentence_id),
         index when is_integer(index) <-
           Enum.find_index(socket.assigns.sentences, &(&1.id == id)) do
      sentence = Enum.at(socket.assigns.sentences, index)

      socket
      |> assign(:sentence_index, index)
      |> assign(:current_sentence, sentence)
      |> assign_sentence_nav_flags()
    else
      _ -> socket
    end
  end

  ## Helpers

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp toggle_id(list, id) do
    if id in list, do: Enum.reject(list, &(&1 == id)), else: list ++ [id]
  end

  defp filtered_stories(stories, query) do
    terms =
      (query || "")
      |> String.downcase()
      |> String.split(~r/\s+/, trim: true)

    if terms == [] do
      stories
    else
      Enum.filter(stories, fn story ->
        haystack =
          [
            story.title_en,
            story.title_zh,
            story.author_username,
            story_kind_label(story),
            story.level_label || "",
            "hsk #{story.hsk_level}"
          ]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join(" ")
          |> String.downcase()

        Enum.all?(terms, &String.contains?(haystack, &1))
      end)
    end
  end

  defp assign_story_pagination(socket) do
    stories = filtered_stories(socket.assigns.available_stories, socket.assigns.story_search)
    total = length(stories)
    page_count = max(1, div(total + @story_page_size - 1, @story_page_size))
    page = socket.assigns.story_page |> max(1) |> min(page_count)
    offset = (page - 1) * @story_page_size
    paged = Enum.slice(stories, offset, @story_page_size)

    socket
    |> assign(:filtered_stories, stories)
    |> assign(:filtered_story_count, total)
    |> assign(:story_page, page)
    |> assign(:story_page_count, page_count)
    |> assign(:paged_stories, paged)
  end

  defp story_ids_for_level(stories, level) do
    for story <- stories, story.hsk_level == level, do: story.id
  end

  defp level_selected?(stories, selected_ids, level) do
    ids = story_ids_for_level(stories, level)
    ids != [] and Enum.all?(ids, &(&1 in selected_ids))
  end

  defp story_kind_label(%{kind: :official}), do: gettext("Official")
  defp story_kind_label(%{kind: :community, yours?: true}), do: gettext("Your story")
  defp story_kind_label(%{kind: :community}), do: gettext("Community")

  defp chapter_count_label(1), do: gettext("1 chapter")
  defp chapter_count_label(count), do: gettext("%{count} chapters", count: count)

  defp selected_count_label(0), do: gettext("No stories selected")
  defp selected_count_label(1), do: gettext("1 story selected")
  defp selected_count_label(count), do: gettext("%{count} stories selected", count: count)

  defp story_results_label(0, _page, _page_count), do: gettext("No matching stories")

  defp story_results_label(count, page, _page_count) do
    first = (page - 1) * @story_page_size + 1
    last = min(count, page * @story_page_size)
    gettext("%{first}-%{last} of %{count}", first: first, last: last, count: count)
  end

  defp story_position_label(story_index, playlist) do
    "#{story_index + 1}/#{length(playlist)}"
  end

  defp story_play_label(story_play_number, repeat_story, repeat_story_count) do
    total = if repeat_story, do: repeat_story_count, else: 1
    "#{story_play_number}/#{total}"
  end

  defp car_media_title(story) do
    (story && (story.title_en || story.title_zh)) || gettext("Car mode")
  end

  defp car_media_album(chapter, chapter_index, chapter_count) do
    title = chapter && (chapter.title_en || chapter.title_zh)

    if is_binary(title) and String.trim(title) != "" do
      "#{title} · #{chapter_index + 1}/#{chapter_count}"
    else
      "#{gettext("Chapter")} #{chapter_index + 1}/#{chapter_count}"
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
      hide_nav={@step == :play}
      hide_footer
      main_class="mx-auto w-full max-w-2xl flex-1 px-3 pb-36 pt-3 sm:px-5"
    >
      <div id="car-mode-page" data-step={to_string(@step)} class="space-y-5">
        <header class="flex items-center justify-between gap-3">
          <div class="flex min-w-0 items-center gap-2">
            <.link
              id="car-mode-home-link"
              navigate={language_path(@language, ~p"/")}
              class="flex size-10 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/60 text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
              aria-label={gettext("Back to library")}
            >
              <.icon name="hero-arrow-left" class="size-5" />
            </.link>
            <div class="min-w-0">
              <p class="truncate text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                {gettext("Car mode")}
              </p>
              <h1 id="car-mode-title" class="truncate text-2xl font-semibold tracking-tight">
                <%= case @step do %>
                  <% :select -> %>
                    {gettext("Select stories")}
                  <% :options -> %>
                    {gettext("Set up playback")}
                  <% :play -> %>
                    {gettext("Now playing")}
                <% end %>
              </h1>
            </div>
          </div>
        </header>

        <%= if @step == :select do %>
          <section id="car-mode-select" class="space-y-5">
            <div
              id="car-select-toolbar"
              class="sticky top-2 z-20 -mx-1 space-y-2.5 rounded-2xl border border-base-300/70 bg-base-100/95 p-3 shadow-lg backdrop-blur-md sm:mx-0"
            >
              <div class="flex items-center gap-2">
                <p
                  id="car-selected-count"
                  class="min-w-0 flex-1 truncate text-xs font-medium tabular-nums text-base-content/60"
                >
                  {selected_count_label(length(@selected_story_ids))}
                </p>
                <button
                  type="button"
                  id="car-continue-button"
                  phx-click="continue_to_options"
                  disabled={@selected_story_ids == []}
                  class={[
                    "inline-flex min-h-11 shrink-0 items-center justify-center gap-1.5 rounded-xl px-4 py-2 text-sm font-semibold transition-all duration-150",
                    if(@selected_story_ids == [],
                      do: "cursor-not-allowed bg-base-300/60 text-base-content/40",
                      else: "bg-primary text-primary-content hover:brightness-105 active:scale-[0.99]"
                    )
                  ]}
                >
                  {gettext("Next")}
                  <.icon name="hero-arrow-right" class="size-4" />
                </button>
              </div>

              <div class="relative">
                <span class="pointer-events-none absolute inset-y-0 left-3 flex items-center text-base-content/40">
                  <.icon name="hero-magnifying-glass" class="size-4" />
                </span>
                <form
                  id="car-story-search-form"
                  phx-change="search_stories"
                  phx-submit="search_stories"
                >
                  <input
                    type="search"
                    id="car-story-search"
                    name="search"
                    value={@story_search}
                    phx-debounce="250"
                    placeholder={gettext("Search stories")}
                    autocomplete="off"
                    aria-label={gettext("Search stories")}
                    class="input min-h-11 w-full bg-base-100/60 pl-9 text-sm"
                  />
                </form>
              </div>

              <div class="flex items-center justify-between gap-2">
                <span
                  id="car-story-range"
                  class="text-[0.68rem] font-medium tabular-nums text-base-content/50"
                >
                  {story_results_label(
                    @filtered_story_count,
                    @story_page,
                    @story_page_count
                  )}
                </span>
                <div class="flex items-center gap-1.5">
                  <button
                    type="button"
                    id="car-story-prev-page"
                    phx-click="prev_story_page"
                    disabled={@story_page <= 1}
                    aria-label={gettext("Previous page")}
                    class="flex size-9 items-center justify-center rounded-lg border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-30"
                  >
                    <.icon name="hero-chevron-left" class="size-4" />
                  </button>
                  <span
                    id="car-story-page-label"
                    class="min-w-[5.5rem] text-center text-[0.68rem] font-semibold tabular-nums text-base-content/60"
                  >
                    {gettext("Page %{page} of %{total}",
                      page: @story_page,
                      total: @story_page_count
                    )}
                  </span>
                  <button
                    type="button"
                    id="car-story-next-page"
                    phx-click="next_story_page"
                    disabled={@story_page >= @story_page_count}
                    aria-label={gettext("Next page")}
                    class="flex size-9 items-center justify-center rounded-lg border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-30"
                  >
                    <.icon name="hero-chevron-right" class="size-4" />
                  </button>
                </div>
              </div>
            </div>

            <p class="text-sm leading-relaxed text-base-content/65">
              {gettext("Choose whole levels or pick individual stories to play automatically.")}
            </p>

            <section :if={@levels != []} class="space-y-2">
              <div class="flex items-center justify-between gap-3 px-0.5">
                <h2 class="text-xs font-semibold uppercase tracking-[0.2em] text-base-content/55">
                  {gettext("Categories")}
                </h2>
                <button
                  :if={@selected_story_ids != []}
                  type="button"
                  id="car-clear-selection"
                  phx-click="clear_selection"
                  class="text-xs font-semibold text-primary transition-opacity hover:opacity-75"
                >
                  {gettext("Clear")}
                </button>
              </div>

              <div id="car-categories" class="grid grid-cols-2 gap-2 sm:grid-cols-3">
                <button
                  :for={level <- @levels}
                  id={"car-category-hsk-#{level}"}
                  type="button"
                  phx-click="toggle_category"
                  phx-value-level={level}
                  aria-pressed={
                    to_string(level_selected?(@available_stories, @selected_story_ids, level))
                  }
                  class={[
                    "flex min-h-14 items-center justify-between gap-2 rounded-2xl border px-3.5 py-2.5 text-left text-sm font-semibold transition-all duration-150 active:scale-[0.98]",
                    if(level_selected?(@available_stories, @selected_story_ids, level),
                      do: "border-primary/60 bg-primary/15 text-primary ring-1 ring-primary/25",
                      else:
                        "border-base-300/70 bg-base-100/50 text-base-content/75 hover:border-primary/30 hover:bg-base-200/70"
                    )
                  ]}
                >
                  <span>{LanguageApp.Languages.level_label(@language, level)}</span>
                  <span class="text-[0.68rem] font-medium tabular-nums opacity-70">
                    {length(story_ids_for_level(@available_stories, level))}
                  </span>
                </button>
              </div>
            </section>

            <section class="space-y-2">
              <div class="flex items-center justify-between gap-3 px-0.5">
                <h2 class="text-xs font-semibold uppercase tracking-[0.2em] text-base-content/55">
                  {gettext("Stories")}
                </h2>
              </div>

              <div
                :if={@available_stories == []}
                id="car-stories-empty"
                class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
              >
                <p class="text-sm text-base-content/65">
                  {gettext("There are no published stories available yet.")}
                </p>
              </div>

              <div
                :if={@available_stories != [] and @filtered_stories == []}
                id="car-stories-search-empty"
                class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 px-5 py-8 text-center"
              >
                <p class="text-sm text-base-content/65">
                  {gettext("No stories match your search.")}
                </p>
                <button
                  type="button"
                  id="car-clear-story-search"
                  phx-click="clear_story_search"
                  class="mt-3 text-xs font-semibold text-primary transition-opacity hover:opacity-75"
                >
                  {gettext("Clear search")}
                </button>
              </div>

              <div :if={@paged_stories != []} id="car-story-list" class="space-y-2">
                <button
                  :for={story <- @paged_stories}
                  type="button"
                  id={"car-story-option-#{story.id}"}
                  phx-click="toggle_story"
                  phx-value-story-id={story.id}
                  aria-pressed={to_string(story.id in @selected_story_ids)}
                  class={[
                    "flex w-full items-center gap-3 rounded-2xl border px-3.5 py-3 text-left transition-all duration-150 active:scale-[0.99]",
                    if(story.id in @selected_story_ids,
                      do: "border-primary/60 bg-primary/10 ring-1 ring-primary/20",
                      else:
                        "border-base-300/70 bg-base-100/50 hover:border-primary/30 hover:bg-base-200/60"
                    )
                  ]}
                >
                  <span class={[
                    "flex size-6 shrink-0 items-center justify-center rounded-full border transition-colors",
                    if(story.id in @selected_story_ids,
                      do: "border-primary bg-primary text-primary-content",
                      else: "border-base-content/25 text-transparent"
                    )
                  ]}>
                    <.icon name="hero-check" class="size-4" />
                  </span>
                  <span class="min-w-0 flex-1">
                    <span class="block truncate text-sm font-semibold text-base-content/90">
                      {story.title_en || story.title_zh}
                    </span>
                    <span
                      :if={story.title_en not in [nil, ""]}
                      class="block truncate font-cjk text-xs text-base-content/55"
                    >
                      {story.title_zh}
                    </span>
                    <span class="mt-1 flex flex-wrap items-center gap-1.5 text-[0.68rem] font-medium text-base-content/55">
                      <span class="rounded-full bg-base-200/80 px-2 py-0.5">{story.level_label ||
                        LanguageApp.Languages.level_label(@language, story.hsk_level)}</span>
                      <span>{chapter_count_label(story.chapter_count)}</span>
                      <span class={[
                        "rounded-full px-2 py-0.5",
                        if(story.kind == :official,
                          do: "bg-sky-500/10 text-sky-700 dark:text-sky-300",
                          else: "bg-violet-500/10 text-violet-700 dark:text-violet-300"
                        )
                      ]}>
                        {story_kind_label(story)}
                      </span>
                      <span :if={story.author_username} class="truncate">@{story.author_username}</span>
                    </span>
                  </span>
                </button>
              </div>
            </section>
          </section>
        <% end %>

        <%= if @step == :options do %>
          <section id="car-mode-options" class="space-y-4">
            <button
              type="button"
              id="car-options-back"
              phx-click="back_to_select"
              class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-200/50 px-3.5 py-2 text-xs font-semibold text-base-content/70 transition-colors hover:bg-base-200"
            >
              <.icon name="hero-arrow-left" class="size-4" />
              {gettext("Change stories")}
            </button>

            <div class="flex items-center justify-between gap-3 rounded-2xl border border-base-300/70 bg-base-200/40 px-4 py-3">
              <p id="car-options-selected-count" class="text-sm font-medium text-base-content/75">
                {selected_count_label(length(@selected_story_ids))}
              </p>
              <span class="text-xs font-semibold text-primary">{gettext("Auto-play queue")}</span>
            </div>

            <section class="space-y-3 rounded-2xl border border-base-300/70 bg-base-100/50 p-4">
              <div class="flex items-center justify-between gap-4">
                <div class="min-w-0">
                  <h2 class="text-sm font-semibold">{gettext("English mode")}</h2>
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "Play each sentence in the study language, play English, then play it again. Shadow mode controls the pauses around the English segment."
                    )}
                  </p>
                </div>
                <button
                  type="button"
                  id="car-english-mode-toggle"
                  role="switch"
                  aria-checked={to_string(@shadow_enabled)}
                  aria-label={gettext("English mode")}
                  phx-click="toggle_car_shadow"
                  class={[
                    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full transition-colors duration-200",
                    if(@shadow_enabled, do: "bg-primary", else: "bg-base-300")
                  ]}
                >
                  <span class={[
                    "inline-block size-5 rounded-full bg-base-100 shadow-sm transition-transform duration-200",
                    if(@shadow_enabled, do: "translate-x-6", else: "translate-x-1")
                  ]}></span>
                </button>
              </div>

              <div
                :if={@shadow_enabled}
                id="car-english-mode-pause-controls"
                class="space-y-2 border-t border-base-300/60 pt-3"
              >
                <div class="flex items-center justify-between gap-3">
                  <label
                    for="car-english-mode-pause-seconds"
                    class="text-xs font-medium text-base-content/65"
                  >
                    {gettext("Pause length")}
                  </label>
                  <span id="car-english-mode-pause-label" class="text-xs font-semibold text-primary">
                    {ReaderHelpers.format_pause_seconds(@shadow_pause_seconds)}
                  </span>
                </div>
                <div
                  class="flex flex-wrap gap-1.5"
                  role="group"
                  aria-label={gettext("Pause after each sentence")}
                >
                  <button
                    :for={seconds <- ReaderHelpers.shadow_pause_presets()}
                    type="button"
                    id={"car-english-mode-pause-option-#{car_pause_id(seconds)}"}
                    phx-click="set_car_shadow_pause"
                    phx-value-preset="true"
                    phx-value-seconds={seconds}
                    aria-pressed={
                      to_string(
                        not @shadow_pause_custom? and speed_close?(@shadow_pause_seconds, seconds)
                      )
                    }
                    class={
                      car_pill_class(
                        not @shadow_pause_custom? and speed_close?(@shadow_pause_seconds, seconds)
                      )
                    }
                  >
                    {ReaderHelpers.format_speed(seconds)}s
                  </button>
                  <button
                    type="button"
                    id="car-english-mode-pause-option-custom"
                    phx-click="set_car_shadow_pause"
                    phx-value-custom="true"
                    aria-pressed={to_string(@shadow_pause_custom?)}
                    class={car_pill_class(@shadow_pause_custom?)}
                  >
                    {gettext("Custom")}
                  </button>
                </div>
                <form
                  :if={@shadow_pause_custom?}
                  id="car-english-mode-pause-form"
                  phx-change="set_car_shadow_pause"
                  phx-submit="set_car_shadow_pause"
                >
                  <input
                    type="number"
                    id="car-english-mode-pause-seconds"
                    name="seconds"
                    value={ReaderHelpers.format_speed(@shadow_pause_seconds)}
                    min="1"
                    max="30"
                    step="any"
                    inputmode="decimal"
                    aria-label={gettext("Custom pause in seconds")}
                    class="w-full input min-h-11 bg-base-100/60 font-medium tabular-nums"
                  />
                </form>
              </div>
            </section>

            <section
              id="car-shadow-mode-section"
              class="space-y-3 rounded-2xl border border-base-300/70 bg-base-100/50 p-4"
            >
              <div class="flex items-center justify-between gap-4">
                <div class="min-w-0">
                  <h2 class="text-sm font-semibold">{gettext("Shadow mode")}</h2>
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "Pause after each sentence before moving on. In English mode this pauses before English and again after the study-language replay."
                    )}
                  </p>
                </div>
                <button
                  type="button"
                  id="car-shadow-mode-toggle"
                  role="switch"
                  aria-checked={to_string(@shadow_mode)}
                  aria-label={gettext("Shadow mode")}
                  phx-click="toggle_car_shadow_mode"
                  class={[
                    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full transition-colors duration-200",
                    if(@shadow_mode, do: "bg-primary", else: "bg-base-300")
                  ]}
                >
                  <span class={[
                    "inline-block size-5 rounded-full bg-base-100 shadow-sm transition-transform duration-200",
                    if(@shadow_mode, do: "translate-x-6", else: "translate-x-1")
                  ]}></span>
                </button>
              </div>

              <div
                :if={@shadow_mode}
                id="car-shadow-pause-controls"
                class="space-y-2 border-t border-base-300/60 pt-3"
              >
                <div class="flex items-center justify-between gap-3">
                  <label
                    for="car-shadow-pause-seconds"
                    class="text-xs font-medium text-base-content/65"
                  >
                    {gettext("Pause length")}
                  </label>
                  <span id="car-shadow-pause-label" class="text-xs font-semibold text-primary">
                    {ReaderHelpers.format_pause_seconds(@shadow_pause_seconds)}
                  </span>
                </div>
                <div
                  class="flex flex-wrap gap-1.5"
                  role="group"
                  aria-label={gettext("Pause after each sentence")}
                >
                  <button
                    :for={seconds <- ReaderHelpers.shadow_pause_presets()}
                    type="button"
                    id={"car-shadow-pause-option-#{car_pause_id(seconds)}"}
                    phx-click="set_car_shadow_pause"
                    phx-value-preset="true"
                    phx-value-seconds={seconds}
                    aria-pressed={
                      to_string(
                        not @shadow_pause_custom? and speed_close?(@shadow_pause_seconds, seconds)
                      )
                    }
                    class={
                      car_pill_class(
                        not @shadow_pause_custom? and speed_close?(@shadow_pause_seconds, seconds)
                      )
                    }
                  >
                    {ReaderHelpers.format_speed(seconds)}s
                  </button>
                  <button
                    type="button"
                    id="car-shadow-pause-option-custom"
                    phx-click="set_car_shadow_pause"
                    phx-value-custom="true"
                    aria-pressed={to_string(@shadow_pause_custom?)}
                    class={car_pill_class(@shadow_pause_custom?)}
                  >
                    {gettext("Custom")}
                  </button>
                </div>
                <form
                  :if={@shadow_pause_custom?}
                  id="car-shadow-pause-form"
                  phx-change="set_car_shadow_pause"
                  phx-submit="set_car_shadow_pause"
                >
                  <input
                    type="number"
                    id="car-shadow-pause-seconds"
                    name="seconds"
                    value={ReaderHelpers.format_speed(@shadow_pause_seconds)}
                    min="1"
                    max="30"
                    step="any"
                    inputmode="decimal"
                    aria-label={gettext("Custom pause in seconds")}
                    class="w-full input min-h-11 bg-base-100/60 font-medium tabular-nums"
                  />
                </form>
              </div>
            </section>

            <section class="space-y-3 rounded-2xl border border-base-300/70 bg-base-100/50 p-4">
              <div class="flex items-center justify-between gap-4">
                <div class="min-w-0">
                  <h2 class="text-sm font-semibold">{gettext("Repeat sentence")}</h2>
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "Always add one extra replay of each study-language sentence. In English mode this plays once more after the study-language replay."
                    )}
                  </p>
                </div>
                <button
                  type="button"
                  id="car-repeat-sentence-toggle"
                  role="switch"
                  aria-checked={to_string(@repeat_sentence)}
                  aria-label={gettext("Repeat sentence")}
                  phx-click="toggle_car_repeat_sentence"
                  class={[
                    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full transition-colors duration-200",
                    if(@repeat_sentence, do: "bg-primary", else: "bg-base-300")
                  ]}
                >
                  <span class={[
                    "inline-block size-5 rounded-full bg-base-100 shadow-sm transition-transform duration-200",
                    if(@repeat_sentence, do: "translate-x-6", else: "translate-x-1")
                  ]}></span>
                </button>
              </div>

              <div
                :if={@repeat_sentence}
                id="car-repeat-pause-controls"
                class="space-y-2 border-t border-base-300/60 pt-3"
              >
                <div class="flex items-center justify-between gap-3">
                  <label
                    for="car-repeat-pause-seconds"
                    class="text-xs font-medium text-base-content/65"
                  >
                    {gettext("Repeat pause")}
                  </label>
                  <span id="car-repeat-pause-label" class="text-xs font-semibold text-primary">
                    {ReaderHelpers.format_pause_seconds(@repeat_pause_seconds)}
                  </span>
                </div>
                <div
                  class="flex flex-wrap gap-1.5"
                  role="group"
                  aria-label={gettext("Pause after the repeated study-language sentence")}
                >
                  <button
                    :for={seconds <- ReaderHelpers.shadow_pause_presets()}
                    type="button"
                    id={"car-repeat-pause-option-#{car_pause_id(seconds)}"}
                    phx-click="set_car_repeat_pause"
                    phx-value-preset="true"
                    phx-value-seconds={seconds}
                    aria-pressed={
                      to_string(
                        not @repeat_pause_custom? and speed_close?(@repeat_pause_seconds, seconds)
                      )
                    }
                    class={
                      car_pill_class(
                        not @repeat_pause_custom? and speed_close?(@repeat_pause_seconds, seconds)
                      )
                    }
                  >
                    {ReaderHelpers.format_speed(seconds)}s
                  </button>
                  <button
                    type="button"
                    id="car-repeat-pause-option-custom"
                    phx-click="set_car_repeat_pause"
                    phx-value-custom="true"
                    aria-pressed={to_string(@repeat_pause_custom?)}
                    class={car_pill_class(@repeat_pause_custom?)}
                  >
                    {gettext("Custom")}
                  </button>
                </div>
                <form
                  :if={@repeat_pause_custom?}
                  id="car-repeat-pause-form"
                  phx-change="set_car_repeat_pause"
                  phx-submit="set_car_repeat_pause"
                >
                  <input
                    type="number"
                    id="car-repeat-pause-seconds"
                    name="seconds"
                    value={ReaderHelpers.format_speed(@repeat_pause_seconds)}
                    min="1"
                    max="30"
                    step="any"
                    inputmode="decimal"
                    aria-label={gettext("Custom repeat pause in seconds")}
                    class="w-full input min-h-11 bg-base-100/60 font-medium tabular-nums"
                  />
                </form>
              </div>
            </section>

            <section class="space-y-3 rounded-2xl border border-base-300/70 bg-base-100/50 p-4">
              <div class="flex items-center justify-between gap-4">
                <div class="min-w-0">
                  <h2 class="text-sm font-semibold">{gettext("Repeat story")}</h2>
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Play each story several times before moving to the next one.")}
                  </p>
                </div>
                <button
                  type="button"
                  id="car-repeat-story-toggle"
                  role="switch"
                  aria-checked={to_string(@repeat_story)}
                  aria-label={gettext("Repeat story")}
                  phx-click="toggle_car_repeat_story"
                  class={[
                    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full transition-colors duration-200",
                    if(@repeat_story, do: "bg-primary", else: "bg-base-300")
                  ]}
                >
                  <span class={[
                    "inline-block size-5 rounded-full bg-base-100 shadow-sm transition-transform duration-200",
                    if(@repeat_story, do: "translate-x-6", else: "translate-x-1")
                  ]}></span>
                </button>
              </div>

              <div
                :if={@repeat_story}
                id="car-repeat-story-controls"
                class="space-y-2 border-t border-base-300/60 pt-3"
              >
                <label for="car-repeat-story-count" class="text-xs font-medium text-base-content/65">
                  {gettext("Times to play each story")}
                </label>
                <form
                  id="car-repeat-story-form"
                  phx-change="set_car_repeat_count"
                  phx-submit="set_car_repeat_count"
                >
                  <input
                    type="number"
                    id="car-repeat-story-count"
                    name="count"
                    value={@repeat_story_count}
                    min="1"
                    max="50"
                    step="1"
                    inputmode="numeric"
                    class="w-full input min-h-11 bg-base-100/60 font-medium tabular-nums"
                  />
                </form>
              </div>
            </section>

            <button
              type="button"
              id="car-start-button"
              phx-click="start_car_mode"
              class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-105 active:scale-[0.99]"
            >
              <.icon name="hero-play" class="size-5" />
              {gettext("Start car mode")}
            </button>
          </section>
        <% end %>

        <%= if @step == :play do %>
          <%= if @finished? do %>
            <section
              id="car-finished"
              class="space-y-4 rounded-3xl border border-base-300/70 bg-base-100/60 p-6 text-center"
            >
              <.icon name="hero-check-circle" class="mx-auto size-10 text-primary" />
              <div class="space-y-1">
                <h2 class="text-lg font-semibold">{gettext("Your car mode queue is finished")}</h2>
                <p class="text-sm text-base-content/60">
                  {gettext("All selected stories have been played.")}
                </p>
              </div>
              <div class="flex flex-col gap-2">
                <button
                  type="button"
                  id="car-replay-button"
                  phx-click="restart_queue"
                  class="inline-flex min-h-12 items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-105 active:scale-[0.99]"
                >
                  <.icon name="hero-arrow-path" class="size-5" />
                  {gettext("Play again")}
                </button>
                <button
                  type="button"
                  id="car-change-stories-button"
                  phx-click="change_stories"
                  class="inline-flex min-h-12 items-center justify-center gap-2 rounded-2xl border border-base-300/70 bg-base-200/50 px-4 py-3 text-sm font-semibold text-base-content/75 transition-colors hover:bg-base-200"
                >
                  {gettext("Select stories")}
                </button>
              </div>
            </section>
          <% else %>
            <div
              id="car-player"
              phx-hook=".CarAudio"
              data-audio-url={@chapter_audio_url || ""}
              data-chapter-id={@current_chapter && @current_chapter.id}
              data-story-id={@current_story && @current_story.id}
              data-playing={to_string(@playing?)}
              data-seek-ms={@seek_ms}
              data-seek-request={@seek_request}
              data-shadow-enabled={to_string(@shadow_enabled)}
              data-english-mode={to_string(@shadow_enabled)}
              data-shadow-mode={to_string(@shadow_mode)}
              data-shadow-pause-seconds={@shadow_pause_seconds}
              data-english-mode-pause-seconds={@shadow_pause_seconds}
              data-repeat-sentence={to_string(@repeat_sentence)}
              data-repeat-pause-seconds={@repeat_pause_seconds}
              data-speed={@playback_speed}
              data-media-title={car_media_title(@current_story)}
              data-media-artist={
                car_media_album(
                  @current_chapter,
                  @chapter_index,
                  length(@story_chapters)
                )
              }
              data-media-album={gettext("BornFluent")}
              data-media-chapter-index={@chapter_index}
              data-media-chapter-count={length(@story_chapters)}
              class="space-y-4"
            >
              <audio id="car-audio" src={@chapter_audio_url} preload="auto" class="hidden"></audio>
              <audio id="car-english-audio" preload="auto" class="hidden"></audio>
              <div id="car-preload-targets" class="hidden" aria-hidden="true">
                <span
                  :for={url <- @preload_audio_urls}
                  data-car-preload-audio-url={url}
                ></span>
              </div>
              <div id="car-sentence-data" class="hidden">
                <span
                  :for={sentence <- @sentences}
                  data-car-sentence-id={sentence.id}
                  data-start-ms={sentence.start_ms}
                  data-end-ms={sentence.end_ms}
                  data-boundary-ms={sentence.boundary_ms}
                  data-pause-points={Enum.join(sentence.pause_points, ",")}
                  data-en-text={sentence.en_text}
                  data-en-audio-key={sentence.english_audio_key || ""}
                  data-en-audio-url={sentence.english_audio_url || ""}
                ></span>
              </div>

              <section class="space-y-3 rounded-3xl border border-base-300/70 bg-base-100/60 p-4">
                <div class="flex items-start justify-between gap-3">
                  <div class="min-w-0">
                    <p
                      class="truncate text-sm font-semibold text-base-content/85"
                      id="car-current-story-title"
                    >
                      {@current_story && (@current_story.title_en || @current_story.title_zh)}
                    </p>
                    <p
                      class="mt-0.5 truncate font-cjk text-xs text-base-content/50"
                      id="car-current-story-subtitle"
                    >
                      {@current_story && @current_story.title_zh}
                    </p>
                  </div>
                  <button
                    type="button"
                    id="car-exit-button"
                    phx-click="change_stories"
                    class="inline-flex min-h-9 shrink-0 items-center gap-1 rounded-full border border-base-300/70 bg-base-200/50 px-3 py-1.5 text-xs font-semibold text-base-content/65 transition-colors hover:bg-base-200"
                  >
                    <.icon name="hero-x-mark" class="size-3.5" />
                    {gettext("Exit")}
                  </button>
                </div>

                <div class="flex flex-wrap items-center gap-x-2 gap-y-1 text-[0.7rem] font-semibold uppercase tracking-[0.12em] text-base-content/50">
                  <span id="car-story-progress">{gettext("Story")} {story_position_label(
                    @story_index,
                    @playlist
                  )}</span>
                  <span aria-hidden="true">·</span>
                  <span id="car-story-play-progress">{gettext("Play")} {story_play_label(
                    @story_play_number,
                    @repeat_story,
                    @repeat_story_count
                  )}</span>
                  <span aria-hidden="true">·</span>
                  <span id="car-chapter-progress">
                    {gettext("Chapter")} {@chapter_index + 1}/{length(@story_chapters)}
                  </span>
                  <span aria-hidden="true">·</span>
                  <span id="car-sentence-progress">
                    {gettext("Sentence")} {@sentence_index + 1}/{length(@sentences)}
                  </span>
                  <span
                    id="car-shadow-status"
                    class="hidden shrink-0 rounded-full bg-primary/15 px-2 py-0.5 text-[0.6rem] font-semibold uppercase tracking-wide text-primary"
                  ></span>
                </div>

                <div class="rounded-2xl bg-base-200/40 px-4 py-5 text-center">
                  <p
                    id="car-current-zh-text"
                    class="font-cjk text-2xl leading-relaxed tracking-tight text-base-content"
                  >
                    {@current_sentence && @current_sentence.zh_text}
                  </p>
                  <p
                    :if={
                      @language_features[:reading_aid] && @current_sentence &&
                        @current_sentence.pinyin not in [nil, ""]
                    }
                    id="car-current-pinyin"
                    class="mt-2 text-sm font-medium tracking-wide text-base-content/60"
                  >
                    {@current_sentence.pinyin}
                  </p>
                  <p
                    :if={@current_sentence && @current_sentence.en_text not in [nil, ""]}
                    id="car-current-en"
                    class="mt-2 text-xs leading-relaxed text-base-content/55"
                  >
                    {@current_sentence.en_text}
                  </p>
                </div>

                <p class="text-center text-xs text-base-content/45">
                  {gettext("Car mode continues automatically through your queue.")}
                </p>
              </section>

              <div
                id="car-control-bar"
                class="fixed inset-x-0 bottom-[max(0.5rem,env(safe-area-inset-bottom))] z-20 mx-auto w-full max-w-2xl px-2.5 sm:px-5"
              >
                <div class="flex items-center justify-between gap-1 rounded-2xl border border-base-300/70 bg-base-100/95 px-2.5 py-2.5 shadow-xl backdrop-blur-md sm:gap-2 sm:px-3">
                  <button
                    type="button"
                    id="car-prev-story-button"
                    phx-click="car_prev_story"
                    disabled={@story_index <= 0}
                    aria-label={gettext("Previous story")}
                    class="flex size-10 shrink-0 flex-col items-center justify-center rounded-xl text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-11"
                  >
                    <.icon name="hero-backward" class="size-5" />
                    <span class="text-[0.5rem] font-semibold uppercase tracking-wide">{gettext(
                      "Story"
                    )}</span>
                  </button>

                  <button
                    type="button"
                    id="car-prev-sentence-button"
                    phx-click="car_prev_sentence"
                    disabled={!@can_prev_sentence?}
                    aria-label={gettext("Previous sentence")}
                    class="flex size-11 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-12"
                  >
                    <.icon name="hero-chevron-left" class="size-6" />
                  </button>

                  <button
                    type="button"
                    id="car-play-button"
                    phx-click="car_toggle_play"
                    aria-label={
                      if @playing?, do: gettext("Pause car mode"), else: gettext("Play car mode")
                    }
                    class="flex size-12 shrink-0 items-center justify-center rounded-full bg-primary text-primary-content shadow-md transition-all duration-150 hover:brightness-105 active:scale-95 sm:size-14"
                  >
                    <.icon name={if @playing?, do: "hero-pause", else: "hero-play"} class="size-6" />
                  </button>

                  <button
                    type="button"
                    id="car-next-sentence-button"
                    phx-click="car_next_sentence"
                    disabled={!@can_next_sentence?}
                    aria-label={gettext("Next sentence")}
                    class="flex size-11 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-12"
                  >
                    <.icon name="hero-chevron-right" class="size-6" />
                  </button>

                  <button
                    type="button"
                    id="car-next-story-button"
                    phx-click="car_next_story"
                    disabled={@story_index >= length(@playlist) - 1}
                    aria-label={gettext("Next story")}
                    class="flex size-10 shrink-0 flex-col items-center justify-center rounded-xl text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-11"
                  >
                    <.icon name="hero-forward" class="size-5" />
                    <span class="text-[0.5rem] font-semibold uppercase tracking-wide">{gettext(
                      "Story"
                    )}</span>
                  </button>
                </div>
              </div>
            </div>
          <% end %>
        <% end %>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".CarAudio">
        export default {
          mounted() {
            this.audio = this.el.querySelector("#car-audio");
            this.englishAudio = this.el.querySelector("#car-english-audio");
            this.englishCleanup = null;
            this.currentUrl = "";
            this.currentChapterId = "";
            this.lastSeekRequest = 0;
            this.pendingSeekMs = null;
            this.lastKnownMs = 0;
            this.audioReloadTimer = null;
            this.audioReloadAttempts = 0;
            this.stallTimer = null;
            this.lastMediaProgressAt = 0;
            this.preloadAudioNodes = new Map();
            this.sentences = [];
            this.activeSentenceId = "";
            this.lastPushedSentenceId = "";
            this.lastMs = null;
            this.repeatedIds = new Set();
            this.shadowCompletedIds = new Set();
            this.handledPointIds = new Set();
            this.shadowPaused = false;
            this.shadowPausedBoundaryId = null;
            this.shadowPausedPoint = null;
            this.shadowPauseReason = null;
            this.ignoreBoundaryId = null;
            this.shadowDurationMs = 0;
            this.shadowPauseEndsAt = 0;
            this.shadowResumeTimer = null;
            this.shadowCountdownTimer = null;
            this.resumeRetryTimer = null;
            this.resumeAttempts = 0;
            this.blockedPushed = false;
            this.ignorePauseUntil = 0;
            this.shadowStage = null;
            this.shadowStageSentenceId = null;
            this.englishTimer = null;
            this.englishToken = 0;
            this.englishActive = false;
            this.englishPlaybackType = null;
            this.englishPlaybackSentenceId = null;
            this.speechSupported = typeof window !== "undefined" && "speechSynthesis" in window;
            this.mediaSession =
              typeof navigator !== "undefined" && "mediaSession" in navigator
                ? navigator.mediaSession
                : null;
            this.mediaMetadataKey = "";
            this.boundaryTimer = null;
            this.raf = null;
            this.endedPushed = false;
            this.lastPlaying = false;
            this.lastPositionPushAt = 0;
            this.destroyedHook = false;
            this.checkpointKey = "bornfluent-car-checkpoint";
            this.reconciledCheckpointSavedAt = null;
            this.lastWrittenCheckpointSavedAt = null;
            this.localPaused = false;

            this.onTimeUpdate = () => {
              const ms = this.currentTimeMs();
              this.lastMediaProgressAt = Date.now();
              if (ms > (this.lastKnownMs || 0) + 100) this.clearStallTimer();
              this.lastKnownMs = ms;
              this.updatePlaybackUI();
              this.updateMediaPositionState();
            };
            this.onPlay = () => {
              this.clearResumeRetry();
              this.resumeAttempts = 0;
              this.blockedPushed = false;
              this.clearAudioReload();
              this.clearStallTimer();
              this.audioReloadAttempts = 0;
              this.lastMs = this.currentTimeMs();
              this.lastKnownMs = this.lastMs;
              this.scheduleFrame();
              this.updatePlaybackUI();
              this.scheduleBoundaryCheck();
              this.updateMediaPlaybackState();
              this.updateMediaPositionState();
            };
            this.onPause = () => {
              this.clearBoundaryTimer();
              if (!this.shadowPaused) this.lastMs = null;
              this.stopFrame();
              this.updatePlaybackUI();
              this.maybePushPosition(true);
              this.handleUnexpectedPause();
              this.updateMediaPlaybackState();
              this.updateMediaPositionState();
            };
            this.onLoadedMetadata = () => {
              if (this.pendingSeekMs !== null && this.audio) {
                const ms = this.pendingSeekMs;
                this.pendingSeekMs = null;
                try { this.audio.currentTime = Math.max(0, ms) / 1000; } catch (_e) {}
              }
              this.updatePlaybackUI(true);
              this.updateMediaPositionState();
            };
            this.onEnded = () => this.endChapter();
            this.onWaiting = () => this.scheduleStallRecovery();
            this.onPlaying = () => {
              this.clearStallTimer();
              this.clearAudioReload();
              this.audioReloadAttempts = 0;
            };
            this.onAudioError = () => this.handleAudioError();
            this.onAudioProgress = () => {
              this.lastMediaProgressAt = Date.now();
            };
            this.onClick = (e) => this.handleClick(e);
            this.onVisibilityChange = () => {
              if (document.hidden) {
                this.flushPosition();
              } else {
                this.resyncAfterVisibility();
              }
            };
            this.onPageHide = () => this.flushPosition();
            this.onEnglishStateChange = () => {
              this.updateMediaPlaybackState();
              this.updateMediaPositionState();
            };

            this.el.addEventListener("click", this.onClick);
            document.addEventListener("visibilitychange", this.onVisibilityChange);
            window.addEventListener("pagehide", this.onPageHide);
            document.addEventListener("freeze", this.onPageHide);

            if (this.audio) {
              this.audio.addEventListener("timeupdate", this.onTimeUpdate);
              this.audio.addEventListener("play", this.onPlay);
              this.audio.addEventListener("pause", this.onPause);
              this.audio.addEventListener("loadedmetadata", this.onLoadedMetadata);
              this.audio.addEventListener("ended", this.onEnded);
              this.audio.addEventListener("waiting", this.onWaiting);
              this.audio.addEventListener("stalled", this.onWaiting);
              this.audio.addEventListener("playing", this.onPlaying);
              this.audio.addEventListener("error", this.onAudioError);
              this.audio.addEventListener("progress", this.onAudioProgress);
              this.audio.addEventListener("canplay", this.onAudioProgress);
            }

            if (this.englishAudio) {
              this.englishAudio.addEventListener("play", this.onEnglishStateChange);
              this.englishAudio.addEventListener("pause", this.onEnglishStateChange);
              this.englishAudio.addEventListener("timeupdate", this.onEnglishStateChange);
              this.englishAudio.addEventListener("loadedmetadata", this.onEnglishStateChange);
            }

            this.setupMediaSession();
            this.sync();
          },

          updated() {
            this.sync();
          },

          reconnected() {
            if (this.destroyedHook || !this.audio) return;
            this.sync();
            if (!this.el || !this.el.isConnected) return;
            if (this.el.dataset.playing !== "true") return;
            if (!this.audio) return;

            if (
              this.audio.ended &&
              String(this.el.dataset.chapterId || "") === String(this.currentChapterId || "")
            ) {
              this.endedPushed = false;
              this.endChapter();
            } else if (this.audio.error) {
              this.scheduleAudioReload(0);
            } else if (
              this.audio.paused &&
              !this.localPaused &&
              this.el.dataset.audioUrl &&
              this.isRecoverablePlaybackStage()
            ) {
              this.tryPlay();
            }
          },

          destroyed() {
            this.destroyedHook = true;
            this.stopFrame();
            this.clearBoundaryTimer();
            this.clearResumeRetry();
            this.clearAudioReload();
            this.clearStallTimer();
            this.clearPreloads();
            this.cancelEnglishTranslation();
            this.cancelShadowPause(false);
            this.clearMediaSession();
            this.el.removeEventListener("click", this.onClick);
            document.removeEventListener("visibilitychange", this.onVisibilityChange);
            window.removeEventListener("pagehide", this.onPageHide);
            document.removeEventListener("freeze", this.onPageHide);
            if (this.audio) {
              this.audio.removeEventListener("timeupdate", this.onTimeUpdate);
              this.audio.removeEventListener("play", this.onPlay);
              this.audio.removeEventListener("pause", this.onPause);
              this.audio.removeEventListener("loadedmetadata", this.onLoadedMetadata);
              this.audio.removeEventListener("ended", this.onEnded);
              this.audio.removeEventListener("waiting", this.onWaiting);
              this.audio.removeEventListener("stalled", this.onWaiting);
              this.audio.removeEventListener("playing", this.onPlaying);
              this.audio.removeEventListener("error", this.onAudioError);
              this.audio.removeEventListener("progress", this.onAudioProgress);
              this.audio.removeEventListener("canplay", this.onAudioProgress);
              this.audio.pause();
            }

            if (this.englishAudio) {
              this.englishAudio.removeEventListener("play", this.onEnglishStateChange);
              this.englishAudio.removeEventListener("pause", this.onEnglishStateChange);
              this.englishAudio.removeEventListener("timeupdate", this.onEnglishStateChange);
              this.englishAudio.removeEventListener("loadedmetadata", this.onEnglishStateChange);
              this.englishAudio.pause();
            }
          },

          handleClick(e) {
            if (!this.audio) return;
            const playButton = e.target.closest("#car-play-button");
            if (!playButton || playButton.disabled) return;

            if (this.el.dataset.playing === "true" && !this.localPaused) {
              this.pausePlaybackLocally();
            } else {
              this.localPaused = false;
              this.cancelShadowPause(false);
              try { this.audio.play(); } catch (_e) {}
            }
          },

          pausePlaybackLocally() {
            this.localPaused = true;
            this.clearResumeRetry();
            this.resumeAttempts = 0;
            this.cancelShadowPause(false);
            this.cancelEnglishTranslation();
            this.resetShadowStage();
            this.hideShadowStatus();
            if (this.audio) {
              try { this.audio.pause(); } catch (_e) {}
            }
            if (this.englishAudio) {
              try { this.englishAudio.pause(); } catch (_e) {}
            }
            this.writeCheckpoint(false);
            this.flushUrlPosition(false);
            this.updateMediaPlaybackState();
          },

          setupMediaSession() {
            if (!this.mediaSession) return;

            const setHandler = (action, handler) => {
              try {
                this.mediaSession.setActionHandler(action, handler);
              } catch (_e) {}
            };

            setHandler("play", () => {
              const expectedPlaying = this.el.dataset.playing === "true";
              this.localPaused = false;
              this.clearResumeRetry();
              this.resumeAttempts = 0;
              this.blockedPushed = false;

              if (expectedPlaying) {
                if (this.shadowPaused) {
                  this.syncShadowPause();
                } else if (this.shadowStage === "english") {
                  if (this.englishClipOwnsPlayback(this.shadowStageSentenceId)) {
                    try {
                      const promise = this.englishAudio.play();
                      if (promise && promise.catch) promise.catch(() => {});
                    } catch (_e) {}
                  }
                } else if (this.shadowStage === null && this.audio && this.audio.paused) {
                  this.tryPlay();
                }
              } else {
                this.cancelShadowPause(false);
              }

              this.updateMediaPlaybackState();
              this.pushEvent("car_media_play", {});
            });
            setHandler("pause", () => {
              this.pausePlaybackLocally();
              this.pushEvent("car_media_pause", {});
            });
            setHandler("stop", () => {
              this.pausePlaybackLocally();
              this.pushEvent("car_media_pause", {});
            });
            setHandler("previoustrack", () => this.pushEvent("car_prev_sentence", {}));
            setHandler("nexttrack", () => this.pushEvent("car_next_sentence", {}));
            setHandler("seekbackward", (details) => {
              const offset = details && Number.isFinite(details.seekOffset) ? details.seekOffset : 10;
              this.pushEvent("car_seek_to_ms", {
                chapter_id: this.currentChapterId || null,
                time_ms: Math.max(0, Math.round(this.currentTimeMs() - offset * 1000))
              });
            });
            setHandler("seekforward", (details) => {
              const offset = details && Number.isFinite(details.seekOffset) ? details.seekOffset : 10;
              this.pushEvent("car_seek_to_ms", {
                chapter_id: this.currentChapterId || null,
                time_ms: Math.max(0, Math.round(this.currentTimeMs() + offset * 1000))
              });
            });
            setHandler("seekto", (details) => {
              if (details && Number.isFinite(details.seekTime)) {
                this.pushEvent("car_seek_to_ms", {
                  chapter_id: this.currentChapterId || null,
                  time_ms: Math.max(0, Math.round(details.seekTime * 1000))
                });
              }
            });
          },

          clearMediaSession() {
            if (!this.mediaSession) return;

            const clearHandler = (action) => {
              try {
                this.mediaSession.setActionHandler(action, null);
              } catch (_e) {}
            };

            try {
              this.mediaSession.metadata = null;
              this.mediaSession.playbackState = "none";
            } catch (_e) {}

            [
              "play",
              "pause",
              "stop",
              "previoustrack",
              "nexttrack",
              "seekbackward",
              "seekforward",
              "seekto"
            ].forEach(clearHandler);
            this.mediaMetadataKey = "";
          },

          updateMediaMetadata() {
            if (!this.mediaSession) return;

            const data = this.el.dataset;
            const title = data.mediaTitle || "Car mode";
            const artist = data.mediaArtist || "";
            const album = data.mediaAlbum || "BornFluent";
            const key = `${title}|${artist}|${album}`;
            if (key === this.mediaMetadataKey) return;
            this.mediaMetadataKey = key;

            try {
              if (typeof MediaMetadata !== "undefined") {
                this.mediaSession.metadata = new MediaMetadata({
                  title: title,
                  artist: artist,
                  album: album,
                  artwork: [
                    {
                      src: "/android-chrome-192x192.png",
                      sizes: "192x192",
                      type: "image/png"
                    },
                    {
                      src: "/android-chrome-512x512.png",
                      sizes: "512x512",
                      type: "image/png"
                    }
                  ]
                });
              }
            } catch (_e) {}
          },

          activeMediaElement() {
            if (this.englishAudio && !this.englishAudio.paused) return this.englishAudio;
            return this.audio;
          },

          englishClipOwnsPlayback(sentenceId) {
            return (
              this.englishActive === true &&
              this.englishPlaybackType === "clip" &&
              this.englishPlaybackSentenceId === sentenceId &&
              this.englishAudio &&
              this.englishAudio.src &&
              this.englishAudio.paused
            );
          },

          mediaShouldBePlaying() {
            if (!this.el || this.el.dataset.playing !== "true") return false;
            if (this.localPaused) return false;
            // Keep the media session in "playing" state through short
            // intentional gaps (shadow/repeat pauses, English clips and TTS,
            // and Chinese replay handoff). Otherwise Android Auto/media
            // controls can treat playback as ended and stop the session.
            if (this.shadowPaused) return true;
            if (
              this.shadowStage === "english" ||
              this.shadowStage === "pause" ||
              this.shadowStage === "replay" ||
              this.shadowStage === "repeat"
            ) return true;
            if (this.englishActive) return true;
            if (this.englishAudio && !this.englishAudio.paused) return true;
            return !!(this.audio && !this.audio.paused);
          },

          updateMediaPlaybackState() {
            if (!this.mediaSession) return;

            try {
              this.mediaSession.playbackState = this.mediaShouldBePlaying()
                ? "playing"
                : "paused";
            } catch (_e) {}
          },

          updateMediaPositionState() {
            if (!this.mediaSession || !this.audio) return;

            try {
              // Media Session always tracks the chapter timeline, even while
              // the English clip is the audible element.
              const duration = this.audio.duration;
              if (!Number.isFinite(duration) || duration <= 0) return;
              const rate =
                Number.isFinite(this.audio.playbackRate) && this.audio.playbackRate > 0
                  ? this.audio.playbackRate
                  : 1;
              const position = Math.min(
                Math.max(
                  0,
                  Number.isFinite(this.audio.currentTime) ? this.audio.currentTime : 0
                ),
                duration
              );
              this.mediaSession.setPositionState({
                duration: duration,
                playbackRate: rate,
                position: position
              });
            } catch (_e) {}
          },

          flushPosition() {
            this.writeCheckpoint();
            this.flushUrlPosition();
            this.maybePushPosition(true);
          },

          readCheckpoint() {
            try {
              const raw = window.localStorage.getItem(this.checkpointKey);
              if (!raw) return null;
              const checkpoint = JSON.parse(raw);
              if (!checkpoint || typeof checkpoint !== "object") return null;
              return checkpoint;
            } catch (_e) {
              return null;
            }
          },

          writeCheckpoint(playingOverride) {
            if (!this.currentChapterId || this.destroyedHook) return null;

            try {
              const ms = Math.round(this.currentTimeMs());
              const sentence = this.sentenceForTime(ms);
              const playing =
                playingOverride === undefined
                  ? this.el.dataset.playing === "true" && !this.localPaused
                  : !!playingOverride;
              const checkpoint = {
                chapter_id: String(this.currentChapterId),
                story_id: String(this.el.dataset.storyId || ""),
                sentence_id: sentence ? sentence.id : "",
                time_ms: ms,
                playing: playing,
                saved_at: Date.now()
              };
              this.lastWrittenCheckpointSavedAt = checkpoint.saved_at;
              window.localStorage.setItem(this.checkpointKey, JSON.stringify(checkpoint));
              return checkpoint;
            } catch (_e) {
              return null;
            }
          },

          maybeReconcileCheckpoint() {
            if (!this.el || !this.el.isConnected || !this.currentChapterId) return;
            // Never reconcile while a playback cycle is active: this hook writes
            // its own checkpoints continuously, and seeking to one of them during
            // English/replay is what causes mid-sentence jumps and stutters.
            if (this.audio && !this.audio.paused) return;
            if (this.shadowPaused || this.shadowStage !== null) return;

            const checkpoint = this.readCheckpoint();
            if (!checkpoint) return;

            const savedAt = parseInt(checkpoint.saved_at, 10);
            if (!Number.isFinite(savedAt) || savedAt <= 0) return;
            if (this.reconciledCheckpointSavedAt === savedAt) return;
            if (savedAt === this.lastWrittenCheckpointSavedAt) return;

            const chapterId = String(this.currentChapterId);
            if (String(checkpoint.chapter_id || "") !== chapterId) return;

            const storyId = String(this.el.dataset.storyId || "");
            if (
              checkpoint.story_id &&
              storyId &&
              String(checkpoint.story_id) !== storyId
            ) {
              return;
            }

            const data = this.el.dataset;
            const serverSeek = parseInt(data.seekMs || "0", 10) || 0;
            const serverPlaying = data.playing === "true";
            const timeMs = parseInt(checkpoint.time_ms, 10);
            if (!Number.isFinite(timeMs) || timeMs < 0) return;

            const playing =
              checkpoint.playing === true ||
              checkpoint.playing === "1" ||
              checkpoint.playing === 1;
            if (timeMs === serverSeek && playing === serverPlaying) return;
            if (Math.abs(timeMs - serverSeek) <= 500 && playing === serverPlaying) return;

            try {
              const url = new URL(window.location.href);
              const carModePaths = ["/car-mode", "/zh/car-mode", "/ru/car-mode", "/es/car-mode", "/fr/car-mode"];
              if (carModePaths.includes(url.pathname) && url.searchParams.get("step") === "play") {
                const urlT = parseInt(url.searchParams.get("t") || "", 10);
                if (
                  Number.isFinite(urlT) &&
                  Math.abs(urlT - serverSeek) <= 1500 &&
                  Math.abs(urlT - timeMs) > 1500
                ) {
                  return;
                }
              }
            } catch (_e) {}

            this.reconciledCheckpointSavedAt = savedAt;
            this.pushEvent("car_reconcile_checkpoint", {
              chapter_id: chapterId,
              story_id: storyId || null,
              sentence_id: checkpoint.sentence_id || null,
              time_ms: timeMs,
              playing: playing ? "1" : "0",
              saved_at: savedAt
            });
          },

          flushUrlPosition(playingOverride) {
            if (this.destroyedHook || !this.currentChapterId) return;

            try {
              const url = new URL(window.location.href);
              const carModePaths = ["/car-mode", "/zh/car-mode", "/ru/car-mode", "/es/car-mode", "/fr/car-mode"];
              if (!carModePaths.includes(url.pathname)) return;
              const t = Math.round(this.currentTimeMs());
              if (t > 0 || url.searchParams.has("t")) url.searchParams.set("t", String(t));
              if (url.searchParams.get("step") === "play") {
                const playing =
                  playingOverride === undefined
                    ? this.el.dataset.playing === "true" && !this.localPaused
                    : !!playingOverride;
                url.searchParams.set("playing", playing ? "1" : "0");
              }
              window.history.replaceState(window.history.state, "", url.toString());
            } catch (_e) {}
          },

          resyncAfterVisibility() {
            if (!this.audio || this.destroyedHook) return;

            const data = this.el.dataset;
            const speed = parseFloat(data.speed || "1") || 1;
            this.audio.playbackRate = speed;
            this.audio.defaultPlaybackRate = speed;
            this.updateMediaMetadata();
            this.updatePlaybackUI(true);
            this.updateMediaPlaybackState();
            this.updateMediaPositionState();

            if (this.shadowPaused) {
              this.syncShadowPause();
            } else if (this.shadowStage === "english") {
              if (
                this.englishClipOwnsPlayback(this.shadowStageSentenceId) &&
                data.playing === "true"
              ) {
                try {
                  const promise = this.englishAudio.play();
                  if (promise && promise.catch) promise.catch(() => {});
                } catch (_e) {}
              }
            } else if (
              data.playing === "true" &&
              !this.localPaused &&
              data.audioUrl &&
              this.audio.paused
            ) {
              this.clearResumeRetry();
              this.resumeAttempts = 0;
              this.blockedPushed = false;
              this.tryPlay();
            }

            if (this.el.dataset.playing === "true" && !this.localPaused) this.scheduleFrame();
            this.scheduleBoundaryCheck();
          },

          sync() {
            if (!this.audio) this.audio = this.el.querySelector("#car-audio");
            if (!this.audio) return;

            const data = this.el.dataset;
            const url = data.audioUrl || "";
            const chapterId = data.chapterId || "";
            const playing = data.playing === "true";
            const speed = parseFloat(data.speed || "1") || 1;
            const seekRequest = parseInt(data.seekRequest || "0", 10) || 0;
            const seekMs = parseInt(data.seekMs || "0", 10) || 0;
            const shadowEnabled = data.shadowEnabled === "true";
            const urlChanged = this.currentUrl !== url || this.currentChapterId !== chapterId;
            if (!playing) this.localPaused = false;
            const effectivePlaying = playing && !this.localPaused;

            this.updateMediaMetadata();

            if (urlChanged) {
              this.ignorePauseUntil = Date.now() + 1500;
              this.clearResumeRetry();
              this.clearAudioReload();
              this.clearStallTimer();
              this.audioReloadAttempts = 0;
              this.resumeAttempts = 0;
              this.blockedPushed = false;
              this.currentUrl = url;
              this.currentChapterId = chapterId;
              this.reconciledCheckpointSavedAt = null;
              this.endedPushed = false;
              this.resetPlaybackState();
              this.lastSeekRequest = seekRequest;
              this.lastKnownMs = seekMs;
              this.refreshSentences();

              if (url) {
                this.audio.src = url;
                this.audio.load();

                if (seekMs > 0) {
                  this.pendingSeekMs = seekMs;
                  try { this.audio.currentTime = seekMs / 1000; } catch (_e) {}
                } else {
                  this.pendingSeekMs = null;
                  try { this.audio.currentTime = 0; } catch (_e) {}
                }
              } else {
                this.pendingSeekMs = null;
                this.audio.pause();
                this.audio.removeAttribute("src");
                this.audio.load();
              }
            } else {
              this.refreshSentences();

              if (seekRequest !== this.lastSeekRequest) {
                this.lastSeekRequest = seekRequest;
                if (url) this.applySeek(seekMs, playing);
              }
            }

            this.updatePreloads();
            this.maybeReconcileCheckpoint();

            this.audio.playbackRate = speed;
            this.audio.defaultPlaybackRate = speed;

            if (this.shadowPaused) {
              const reason = this.shadowPauseReason || "english";
              const repeatEnabled = this.el.dataset.repeatSentence === "true";
              const shadowMode = this.el.dataset.shadowMode === "true";
              let shouldCancel = !effectivePlaying;
              if (reason === "english") shouldCancel = shouldCancel || !shadowEnabled;
              if (reason === "repeat_next") shouldCancel = shouldCancel || !repeatEnabled;
              if (reason === "shadow_next") shouldCancel = shouldCancel || !shadowMode;
              if (reason === "repeat_replay") {
                shouldCancel = shouldCancel || !repeatEnabled || !shadowMode;
              }
              if (shouldCancel) {
                const resumeRepeatReplay =
                  reason === "repeat_replay" &&
                  repeatEnabled &&
                  !shadowMode &&
                  effectivePlaying;
                const boundary =
                  this.sentences.find((s) => s.id === this.shadowPausedBoundaryId);
                this.cancelShadowPause(false);
                if (resumeRepeatReplay && boundary) this.startRepeatReplay(boundary);
              }
            }

            if (!shadowEnabled || !effectivePlaying) {
              if (this.shadowStage === "english") {
                this.cancelEnglishTranslation();
                this.resetShadowStage();
                this.hideShadowStatus();
              }
            }

            if (!shadowEnabled && !this.shadowPaused) {
              this.resetShadowStage();
            }

            const wasPlaying = this.lastPlaying === true;
            this.lastPlaying = effectivePlaying;

            if (effectivePlaying && !wasPlaying) {
              this.endedPushed = false;
              this.lastMs = null;
            }

            if (effectivePlaying && url) {
              if (!wasPlaying) {
                const duration = this.audio.duration;

                if (
                  this.audio.ended ||
                  (isFinite(duration) && duration > 0 && this.audio.currentTime >= duration - 0.05)
                ) {
                  try { this.audio.currentTime = 0; } catch (_e) {}
                  this.resetPlaybackState();
                }
              }

              if (this.shadowPaused) {
                this.rescheduleShadowPause();
                this.renderShadowStatus();
              } else if (this.shadowStage === "english") {
                this.showShadowStatusText("English");
              } else {
                if (this.audio.error) {
                  this.scheduleAudioReload(0);
                } else {
                  if (this.audio.paused) this.tryPlay();
                }
                this.scheduleBoundaryCheck();
              }
            } else {
              this.clearResumeRetry();
              this.resumeAttempts = 0;
              this.cancelShadowPause(false);
              if (this.shadowStage === "english") {
                this.cancelEnglishTranslation();
                this.resetShadowStage();
                this.hideShadowStatus();
              }
              this.audio.pause();
            }

            this.updatePlaybackUI(true);
            this.updateMediaPlaybackState();
            this.updateMediaPositionState();
          },

          applySeek(ms, playing) {
            if (!this.audio) return;
            this.cancelShadowPause(false);
            this.cancelEnglishTranslation();
            this.resetShadowStage();
            this.hideShadowStatus();
            this.clearBoundaryTimer();
            this.endedPushed = false;
            this.repeatedIds.clear();
            this.shadowCompletedIds.clear();
            this.handledPointIds.clear();
            this.shadowPausedPoint = null;
            this.lastMs = null;
            this.lastPushedSentenceId = "";
            this.activeSentenceId = "";
            const duration = this.audio.duration;
            const maxMs =
              Number.isFinite(duration) && duration > 0 ? Math.max(0, duration * 1000 - 50) : ms;
            const targetMs = Math.min(Math.max(0, ms), maxMs);
            this.lastKnownMs = targetMs;
            try { this.audio.currentTime = targetMs / 1000; } catch (_e) {}
            this.updateMediaPositionState();

            if (playing) {
              this.tryPlay();
              this.scheduleBoundaryCheck();
            }
          },

          resetPlaybackState() {
            this.cancelShadowPause(false);
            this.cancelEnglishTranslation();
            this.resetShadowStage();
            this.clearBoundaryTimer();
            this.repeatedIds.clear();
            this.shadowCompletedIds.clear();
            this.handledPointIds.clear();
            this.lastMs = null;
            this.ignoreBoundaryId = null;
            this.shadowPausedBoundaryId = null;
            this.shadowPausedPoint = null;
            this.shadowPauseReason = null;
            this.lastPushedSentenceId = "";
            this.activeSentenceId = "";
          },

          refreshSentences() {
            if (!this.el || !this.el.isConnected) {
              this.sentences = [];
              return;
            }

            const nodes = Array.from(this.el.querySelectorAll("[data-car-sentence-id]"));
            const sentences = [];

            nodes.forEach((el) => {
              const id = el.dataset.carSentenceId || "";
              const start = parseInt(el.dataset.startMs || "", 10);
              const end = parseInt(el.dataset.endMs || "", 10);
              const boundary = parseInt(el.dataset.boundaryMs || "", 10);
              if (!id || !Number.isFinite(start) || !Number.isFinite(end) || end <= start) return;
              const rawPoints = el.dataset.pausePoints || "";
              const parsedPoints = rawPoints
                .split(",")
                .map((value) => parseInt(value.trim(), 10))
                .filter((value) => Number.isFinite(value) && value > start && value <= end);
              const pointTimings = parsedPoints.length > 0
                ? parsedPoints
                : [Number.isFinite(boundary) && boundary > start ? Math.min(boundary, end) : end];
              pointTimings.sort((a, b) => a - b);
              const pausePoints = pointTimings.map((endMs, index) => ({
                id: `${id}:${endMs}`,
                sentenceId: id,
                endMs: endMs,
                isFinal: index === pointTimings.length - 1
              }));
              sentences.push({
                id: id,
                startMs: start,
                endMs: end,
                boundaryMs: pausePoints[pausePoints.length - 1].endMs,
                pausePoints: pausePoints,
                enText: el.dataset.enText || "",
                enAudioKey: el.dataset.enAudioKey || "",
                enAudioUrl: el.dataset.enAudioUrl || ""
              });
            });

            sentences.sort((a, b) => (a.startMs - b.startMs) || (a.endMs - b.endMs));
            this.sentences = sentences;
          },

          clearPreloads() {
            if (!this.preloadAudioNodes) return;
            for (const audio of this.preloadAudioNodes.values()) {
              try { audio.pause(); } catch (_e) {}
              try { audio.removeAttribute("src"); audio.load(); } catch (_e) {}
            }
            this.preloadAudioNodes.clear();
          },

          updatePreloads() {
            if (!this.el || !this.el.isConnected) return;
            if (!this.preloadAudioNodes) this.preloadAudioNodes = new Map();

            const desired = new Set();
            const targets = this.el.querySelectorAll("[data-car-preload-audio-url]");
            targets.forEach((node) => {
              const url = (node.dataset.carPreloadAudioUrl || "").trim();
              if (url && url !== this.currentUrl) desired.add(url);
            });

            let currentIndex = this.sentences.findIndex(
              (sentence) => sentence.id === this.activeSentenceId
            );
            if (currentIndex < 0) currentIndex = 0;
            const activeEnglishUrl =
              this.englishAudio && this.englishAudio.src
                ? String(this.englishAudio.src)
                : "";
            const isActiveEnglish = (url) => {
              if (activeEnglishUrl === "") return false;
              if (url === activeEnglishUrl) return true;
              try {
                return new URL(url, window.location.href).href === activeEnglishUrl;
              } catch (_e) {
                return false;
              }
            };
            if (this.el.dataset.shadowEnabled === "true") {
              for (let offset = 0; offset <= 2; offset++) {
                const sentence = this.sentences[currentIndex + offset];
                if (!sentence) continue;
                const url = sentence.enAudioUrl ? sentence.enAudioUrl.trim() : "";
                if (url && !isActiveEnglish(url)) desired.add(url);
              }
            }

            for (const [url, audio] of this.preloadAudioNodes.entries()) {
              if (!desired.has(url)) {
                try { audio.pause(); } catch (_e) {}
                try { audio.removeAttribute("src"); audio.load(); } catch (_e) {}
                this.preloadAudioNodes.delete(url);
              }
            }

            for (const url of desired) {
              if (this.preloadAudioNodes.has(url)) continue;
              try {
                const audio = new Audio();
                audio.preload = "auto";
                audio.muted = true;
                audio.addEventListener(
                  "error",
                  () => {
                    if (this.preloadAudioNodes && this.preloadAudioNodes.get(url) === audio) {
                      this.preloadAudioNodes.delete(url);
                    }
                  },
                  { once: true }
                );
                audio.src = url;
                audio.load();
                this.preloadAudioNodes.set(url, audio);
              } catch (_e) {}
            }
          },

          currentTimeMs() {
            return this.audio ? Math.max(0, this.audio.currentTime * 1000) : 0;
          },

          shadowPauseSeconds() {
            const seconds = parseFloat(this.el.dataset.shadowPauseSeconds || "3");
            return Number.isFinite(seconds) && seconds > 0 ? seconds : 3;
          },

          repeatPauseSeconds() {
            const seconds = parseFloat(this.el.dataset.repeatPauseSeconds || "3");
            return Number.isFinite(seconds) && seconds > 0 ? seconds : 3;
          },

          sentenceForTime(ms) {
            let current = null;
            for (const sentence of this.sentences) {
              if (sentence.startMs <= ms) {
                current = sentence;
              } else {
                break;
              }
            }
            return current || this.sentences[0] || null;
          },

          pausePointsFor(sentence) {
            if (Array.isArray(sentence.pausePoints) && sentence.pausePoints.length > 0) {
              return sentence.pausePoints;
            }
            const boundaryMs =
              Number.isFinite(sentence.boundaryMs) && sentence.boundaryMs > sentence.startMs
                ? sentence.boundaryMs
                : sentence.endMs;
            return [{
              id: `${sentence.id}:${boundaryMs}`,
              sentenceId: sentence.id,
              endMs: boundaryMs,
              isFinal: true
            }];
          },

          tryPlay() {
            if (!this.audio) return;
            if (this.audio.error) {
              this.scheduleAudioReload(100);
              return;
            }
            try {
              const promise = this.audio.play();
              if (promise && promise.catch) {
                promise.catch(() => this.handlePlayRejected());
              }
            } catch (_e) {
              this.handlePlayRejected();
            }
          },

          isRecoverablePlaybackStage() {
            return (
              this.shadowStage === null ||
              this.shadowStage === "replay" ||
              this.shadowStage === "repeat"
            );
          },

          handlePlayRejected() {
            if (this.destroyedHook) return;
            if (!this.el || !this.el.isConnected) return;
            if (this.el.dataset.playing !== "true") return;
            if (
              this.localPaused ||
              this.shadowPaused ||
              !this.isRecoverablePlaybackStage()
            ) return;
            if (this.audio && this.audio.error) {
              this.scheduleAudioReload();
              return;
            }

            const attempt = this.resumeAttempts || 0;
            if (attempt < 8) {
              this.scheduleResumeAttempt(Math.min(5000, 400 * Math.pow(2, attempt)));
            } else if (!this.blockedPushed) {
              this.blockedPushed = true;
              this.pushEvent("car_playback_blocked", {});
            }
          },

          clearResumeRetry() {
            if (this.resumeRetryTimer) {
              window.clearTimeout(this.resumeRetryTimer);
              this.resumeRetryTimer = null;
            }
          },

          handleUnexpectedPause() {
            if (this.destroyedHook) return;
            if (!this.el || !this.el.isConnected) return;
            if (this.el.dataset.playing !== "true") return;
            if (
              this.localPaused ||
              this.shadowPaused ||
              !this.isRecoverablePlaybackStage()
            ) return;
            if (this.audio && this.audio.ended) return;
            if (this.audio && this.audio.error) {
              this.scheduleAudioReload();
              return;
            }
            if (Date.now() < (this.ignorePauseUntil || 0)) return;

            // Android Auto / Bluetooth / OS audio-focus changes can pause the
            // element without our control. Recover instead of leaving the
            // session silently stopped while the UI still expects playback.
            this.scheduleResumeAttempt(300);
          },

          clearAudioReload() {
            if (this.audioReloadTimer) {
              window.clearTimeout(this.audioReloadTimer);
              this.audioReloadTimer = null;
            }
          },

          clearStallTimer() {
            if (this.stallTimer) {
              window.clearTimeout(this.stallTimer);
              this.stallTimer = null;
            }
          },

          shouldExpectPlayback() {
            if (this.destroyedHook) return false;
            if (!this.el || !this.el.isConnected) return false;
            if (this.el.dataset.playing !== "true") return false;
            if (this.localPaused || this.shadowPaused) return false;
            return this.isRecoverablePlaybackStage();
          },

          handleAudioError() {
            if (this.destroyedHook || !this.audio || !this.currentUrl) return;
            if (!this.el || !this.el.isConnected) return;
            this.clearStallTimer();
            this.scheduleAudioReload();
          },

          scheduleStallRecovery() {
            if (this.destroyedHook || !this.audio || !this.currentUrl) return;
            if (!this.shouldExpectPlayback()) return;
            if (this.stallTimer) return;
            const stalledAt = this.lastKnownMs || 0;
            const progressAt = this.lastMediaProgressAt || 0;
            this.stallTimer = window.setTimeout(() => {
              this.stallTimer = null;
              if (!this.shouldExpectPlayback()) return;
              if (!this.audio || !this.currentUrl) return;
              if (
                this.currentTimeMs() > stalledAt + 250 ||
                (this.lastMediaProgressAt || 0) > progressAt
              ) {
                this.scheduleStallRecovery();
                return;
              }
              this.scheduleAudioReload(0);
            }, 9000);
          },

          scheduleAudioReload(delay) {
            if (this.destroyedHook || !this.audio || !this.currentUrl) return;
            if (this.audioReloadTimer) return;
            const attempt = this.audioReloadAttempts || 0;
            this.audioReloadAttempts = attempt + 1;
            const wait =
              delay === undefined
                ? Math.min(12000, 500 * Math.pow(2, Math.min(attempt, 5)))
                : Math.max(0, delay);
            this.audioReloadTimer = window.setTimeout(() => {
              this.audioReloadTimer = null;
              if (this.destroyedHook || !this.audio || !this.currentUrl) return;
              if (!this.el || !this.el.isConnected) return;
              this.reloadAudioSource();
            }, wait);
          },

          reloadAudioSource() {
            if (!this.audio || !this.currentUrl) return;
            const resumeMs = Math.max(
              this.lastKnownMs || 0,
              this.pendingSeekMs === null ? 0 : this.pendingSeekMs,
              this.currentTimeMs() || 0
            );
            this.ignorePauseUntil = Date.now() + 1500;
            this.clearStallTimer();
            this.clearResumeRetry();
            this.resumeAttempts = 0;
            try {
              this.audio.src = this.currentUrl;
              this.audio.load();
              if (resumeMs > 0) {
                this.pendingSeekMs = resumeMs;
                try { this.audio.currentTime = resumeMs / 1000; } catch (_e) {}
              }
            } catch (_e) {}
            if (this.shouldExpectPlayback()) this.tryPlay();
            else this.scheduleBoundaryCheck();
          },

          scheduleResumeAttempt(delay) {
            if (this.resumeRetryTimer) return;
            if (this.destroyedHook) return;
            if ((this.resumeAttempts || 0) >= 8) return;

            this.resumeRetryTimer = window.setTimeout(() => {
              this.resumeRetryTimer = null;
              if (this.destroyedHook) return;
              if (!this.el || !this.el.isConnected) return;
              if (this.el.dataset.playing !== "true" || this.localPaused) return;
              if (this.shadowPaused || !this.isRecoverablePlaybackStage()) return;
              if (!this.audio || !this.audio.paused) return;
              if (this.audio.error) {
                this.scheduleAudioReload();
                return;
              }

              this.resumeAttempts = (this.resumeAttempts || 0) + 1;
              try {
                const promise = this.audio.play();
                if (promise && promise.catch) {
                  promise.catch(() => this.handlePlayRejected());
                }
              } catch (_e) {
                this.handlePlayRejected();
              }
            }, Math.max(0, delay));
          },

          updatePlaybackUI(force) {
            if (!this.audio) return;
            const ms = this.currentTimeMs();

            if (this.maybeHandleSentenceBoundary(ms)) return;

            const sentence = this.sentenceForTime(ms);
            if (sentence && (force || sentence.id !== this.activeSentenceId)) {
              this.activeSentenceId = sentence.id;
              this.pushSentence(sentence.id);
            }

            this.maybePushPosition(false);
          },

          maybeHandleSentenceBoundary(ms) {
            if (!this.audio || this.audio.paused) {
              if (!this.shadowPaused && this.shadowStage !== "english") this.lastMs = ms;
              return false;
            }
            if (
              this.shadowPaused ||
              this.shadowStage === "english" ||
              this.shadowStage === "pause"
            ) return false;

            const previous = this.lastMs;
            this.lastMs = ms;
            if (previous === null || previous === undefined) return false;
            if (ms < previous) return false;

            for (const sentence of this.sentences) {
              for (const point of this.pausePointsFor(sentence)) {
                const boundaryMs = point.endMs;
                if (boundaryMs > previous && boundaryMs <= ms) {
                  if (this.handleSentenceBoundary(sentence, point)) return true;
                }
              }
            }

            return false;
          },

          handleSentenceBoundary(sentence, point = null) {
            const pausePoint = point || this.pausePointsFor(sentence).slice(-1)[0];
            const repeatSentence = this.el.dataset.repeatSentence === "true";
            const englishMode = this.el.dataset.shadowEnabled === "true";
            const shadowMode = this.el.dataset.shadowMode === "true";
            this.clearBoundaryTimer();

            if (!englishMode) {
              if (!pausePoint.isFinal) return false;
              if (this.handledPointIds.has(pausePoint.id)) return false;

              if (repeatSentence && !this.repeatedIds.has(sentence.id)) {
                this.repeatedIds.add(sentence.id);
                const startMs = Math.max(0, sentence.startMs);

                try { this.audio.currentTime = startMs / 1000; } catch (_e) {}
                this.lastMs = startMs;
                this.activeSentenceId = sentence.id;
                this.pushSentence(sentence.id);
                this.tryPlay();
                this.scheduleBoundaryCheck();
                return true;
              }

              if (repeatSentence) {
                this.startShadowPause(
                  sentence,
                  pausePoint,
                  "repeat_next",
                  this.repeatPauseSeconds()
                );
                return true;
              }

              if (shadowMode) {
                this.startShadowPause(sentence, pausePoint, "shadow_next");
                return true;
              }

              return false;
            }

            const stage =
              this.shadowStageSentenceId === sentence.id ? this.shadowStage : null;

            if (stage === "english" || stage === "pause") return true;

            if (stage === "repeat") {
              if (!pausePoint.isFinal) return false;
              this.resetShadowStage();
              this.lastMs = this.currentTimeMs();
              this.startShadowPause(
                sentence,
                pausePoint,
                "repeat_next",
                this.repeatPauseSeconds()
              );
              return true;
            }

            if (stage === "replay") {
              if (!pausePoint.isFinal) return false;
              this.shadowCompletedIds.add(sentence.id);
              this.handledPointIds.add(pausePoint.id);
              this.resetShadowStage();
              this.lastMs = this.currentTimeMs();

              if (repeatSentence && !this.repeatedIds.has(sentence.id)) {
                this.repeatedIds.add(sentence.id);
                // Repeat sentence always adds one extra Chinese replay. With
                // Shadow mode on, keep the Shadow pause before that replay.
                if (shadowMode) {
                  this.startShadowPause(sentence, pausePoint, "repeat_replay");
                  return true;
                }
                this.startRepeatReplay(sentence);
                return true;
              }

              // Shadow mode owns the post-replay pause too: after the Chinese
              // replay, pause before moving on to the next sentence.
              if (shadowMode) {
                this.startShadowPause(sentence, pausePoint, "shadow_next");
                return true;
              }

              this.scheduleBoundaryCheck();
              return true;
            }

            if (this.handledPointIds.has(pausePoint.id)) return false;

            // Chinese -> pause -> English -> Chinese. Internal full stops pause
            // and then resume the Chinese sentence; the final full stop starts
            // the English/replay cycle for the stored sentence block.
            this.startShadowPause(sentence, pausePoint, "english");
            return true;
          },

          shouldSpeakEnglish(sentence) {
            if (!sentence) return false;
            const clipUrl = sentence.enAudioUrl ? sentence.enAudioUrl.trim() : "";
            if (clipUrl !== "") return true;

            // Browser speech synthesis is only a visible-foreground fallback.
            if (document.hidden || !this.speechSupported) return false;
            const text = sentence.enText ? sentence.enText.trim() : "";
            return text !== "";
          },

          resetShadowStage() {
            this.shadowStage = null;
            this.shadowStageSentenceId = null;
          },

          cancelEnglishTranslation() {
            this.englishToken += 1;
            if (this.englishTimer) {
              window.clearTimeout(this.englishTimer);
              this.englishTimer = null;
            }
            if (this.englishCleanup) {
              try { this.englishCleanup(); } catch (_e) {}
              this.englishCleanup = null;
            }
            if (this.englishAudio) {
              try { this.englishAudio.pause(); } catch (_e) {}
            }
            if (this.englishActive && this.speechSupported) {
              try { window.speechSynthesis.cancel(); } catch (_e) {}
            }
            this.englishActive = false;
            this.englishPlaybackType = null;
            this.englishPlaybackSentenceId = null;
            if (this.shadowStage === "english") this.shadowStage = null;
            this.updateMediaPlaybackState();
          },

          startEnglishTranslation(sentence) {
            if (!this.audio) return;
            this.clearBoundaryTimer();
            this.cancelEnglishTranslation();
            this.shadowStage = "english";
            this.shadowStageSentenceId = sentence.id;
            this.englishPlaybackSentenceId = sentence.id;
            this.stopFrame();

            // Keep the Chinese track parked where the sentence ended; seeking it
            // to the sentence tail during English leaves it poised to leak a
            // sliver of the next sentence if anything calls play().
            this.audio.pause();
            this.showShadowStatusText("English");
            this.updateMediaPlaybackState();

            const englishText = (sentence.enText || "").trim();
            const clipUrl = sentence.enAudioUrl ? sentence.enAudioUrl.trim() : "";
            let speechFallbackTried = false;

            const done = (ok) => {
              if (
                this.shadowStageSentenceId !== sentence.id ||
                this.shadowStage !== "english"
              ) {
                return;
              }
              if (
                !this.el ||
                !this.el.isConnected ||
                this.el.dataset.playing !== "true" ||
                this.el.dataset.shadowEnabled !== "true"
              ) {
                this.resetShadowStage();
                return;
              }

              // If the signed English clip failed (after a refresh retry),
              // try browser speech synthesis once while visible before
              // falling through to the Chinese replay.
              if (
                !ok &&
                !speechFallbackTried &&
                clipUrl !== "" &&
                englishText !== "" &&
                !document.hidden &&
                this.speechSupported
              ) {
                speechFallbackTried = true;
                this.englishPlaybackType = "speech";
                this.englishPlaybackSentenceId = sentence.id;
                this.showShadowStatusText("English");
                this.speakEnglish(englishText, done);
                return;
              }

              this.startChineseReplay(sentence);
            };

            if (clipUrl !== "" && this.englishAudio) {
              this.englishPlaybackType = "clip";
              this.playEnglishClip(clipUrl, sentence, done);
            } else {
              this.englishPlaybackType = "speech";
              this.speakEnglish(englishText, done);
            }
          },

          startChineseReplay(sentence) {
            if (!this.audio) return;
            this.hideShadowStatus();
            this.clearBoundaryTimer();
            this.cancelEnglishTranslation();
            this.shadowStage = "replay";
            this.shadowStageSentenceId = sentence.id;
            const startMs = Math.max(0, sentence.startMs);
            this.audio.pause();
            this.updateMediaPlaybackState();
            try { this.audio.currentTime = startMs / 1000; } catch (_e) {}
            this.lastMs = startMs;
            this.activeSentenceId = sentence.id;
            this.pushSentence(sentence.id);
            this.tryPlay();
            this.scheduleBoundaryCheck();
          },

          startRepeatReplay(sentence) {
            if (!this.audio || !sentence) return;
            this.hideShadowStatus();
            this.clearBoundaryTimer();
            this.cancelEnglishTranslation();
            this.resetShadowStage();
            this.shadowStage = "repeat";
            this.shadowStageSentenceId = sentence.id;
            const startMs = Math.max(0, sentence.startMs);
            this.audio.pause();
            this.updateMediaPlaybackState();
            try { this.audio.currentTime = startMs / 1000; } catch (_e) {}
            this.lastMs = startMs;
            this.activeSentenceId = sentence.id;
            this.pushSentence(sentence.id);
            this.tryPlay();
            this.scheduleBoundaryCheck();
          },

          clearEnglishClipListeners() {
            if (this.englishCleanup) {
              try { this.englishCleanup(); } catch (_e) {}
              this.englishCleanup = null;
            }
          },

          playEnglishClip(url, sentence, done) {
            const token = ++this.englishToken;
            let finished = false;
            let retried = false;
            let refreshing = false;
            let refreshTimer = null;

            const stopAttempt = () => {
              if (this.englishTimer) {
                window.clearTimeout(this.englishTimer);
                this.englishTimer = null;
              }
              this.clearEnglishClipListeners();
              this.englishPlaybackType = null;
              this.englishPlaybackSentenceId = null;
              if (this.englishAudio) {
                try { this.englishAudio.pause(); } catch (_e) {}
              }
            };

            const finish = (ok) => {
              if (finished || this.englishToken !== token) return;
              finished = true;
              if (refreshTimer) {
                window.clearTimeout(refreshTimer);
                refreshTimer = null;
              }
              stopAttempt();
              this.englishActive = false;
              this.englishPlaybackType = null;
              this.englishPlaybackSentenceId = null;
              done(ok);
            };

            const requestFreshUrl = () => {
              if (refreshing) return;
              refreshing = true;
              const key =
                sentence && sentence.enAudioKey ? String(sentence.enAudioKey).trim() : "";
              if (key === "" || !this.el || !this.el.isConnected) {
                finish(false);
                return;
              }

              let replied = false;
              const failRefresh = () => {
                if (replied) return;
                replied = true;
                finish(false);
              };
              refreshTimer = window.setTimeout(failRefresh, 5000);

              try {
                this.pushEvent(
                  "car_english_audio_url",
                  {
                    chapter_id: this.currentChapterId || null,
                    sentence_id: (sentence && sentence.id) || null,
                    key: key
                  },
                  (reply) => {
                    if (replied) return;
                    replied = true;
                    if (refreshTimer) {
                      window.clearTimeout(refreshTimer);
                      refreshTimer = null;
                    }
                    if (finished || this.englishToken !== token) return;
                    const freshUrl = reply && reply.url ? String(reply.url) : "";
                    if (freshUrl === "") {
                      finish(false);
                      return;
                    }
                    attempt(freshUrl);
                  }
                );
              } catch (_e) {
                failRefresh();
              }
            };

            const attempt = (clipUrl) => {
              if (finished || this.englishToken !== token) return;
              stopAttempt();

              if (!this.englishAudio || !clipUrl) {
                if (!retried) {
                  retried = true;
                  requestFreshUrl();
                } else {
                  finish(false);
                }
                return;
              }

              let attemptDone = false;
              const fail = () => {
                if (attemptDone || finished || this.englishToken !== token) return;
                attemptDone = true;
                stopAttempt();
                if (!retried) {
                  retried = true;
                  requestFreshUrl();
                } else {
                  finish(false);
                }
              };
              const succeed = () => {
                if (attemptDone || finished || this.englishToken !== token) return;
                attemptDone = true;
                finish(true);
              };

              try {
                this.englishAudio.src = clipUrl;
                this.englishAudio.currentTime = 0;
                const audioRate = (this.audio && this.audio.playbackRate) || 1;
                this.englishAudio.playbackRate = Math.max(0.5, Math.min(2, audioRate));
                this.englishAudio.defaultPlaybackRate = this.englishAudio.playbackRate;

                const onEnded = () => succeed();
                const onError = () => fail();
                this.englishCleanup = () => {
                  this.englishAudio.removeEventListener("ended", onEnded);
                  this.englishAudio.removeEventListener("error", onError);
                };
                this.englishAudio.addEventListener("ended", onEnded, { once: true });
                this.englishAudio.addEventListener("error", onError, { once: true });

                this.englishTimer = window.setTimeout(() => fail(), 20000);
                this.englishActive = true;
                this.englishPlaybackType = "clip";
                this.englishPlaybackSentenceId =
                  sentence && sentence.id ? sentence.id : null;
                const promise = this.englishAudio.play();
                if (promise && promise.catch) {
                  promise.catch(() => fail());
                }
              } catch (_e) {
                fail();
              }
            };

            attempt(url);
          },

          pickEnglishVoice() {
            if (!this.speechSupported || !window.speechSynthesis.getVoices) return null;

            let voices = [];
            try {
              voices = window.speechSynthesis.getVoices() || [];
            } catch (_e) {
              return null;
            }

            const novelty =
              /^(albert|bad news|bahh|bells|boing|bubbles|cellos|deranged|fred|good news|hysterical|jester|junior|kathy|organ|ralph|superstar|trinoids|whisper|wobble|zarvox)(\s|\(|$)/i;

            const english = voices.filter((voice) => {
              const lang = String(voice.lang || "").toLowerCase();
              const name = String(voice.name || "").trim();
              return /^en([-_]|$)/.test(lang) && !novelty.test(name);
            });

            if (english.length === 0) return null;

            const preferred = [
              /natural/i,
              /^google us english$/i,
              /^samantha$/i,
              /^ava\b/i,
              /^allison$/i,
              /^susan$/i,
              /^alex$/i,
              /^karen$/i,
              /^serena$/i,
              /^moira$/i,
              /^daniel$/i,
              /^google uk english female$/i,
              /^microsoft (aria|jenny|guy|zira|david|mark)/i
            ];

            for (const pattern of preferred) {
              const match = english.find((voice) => pattern.test(String(voice.name || "").trim()));
              if (match) return match;
            }

            const nonCompact = english.filter(
              (voice) => !/compact/i.test(String(voice.name || ""))
            );
            const pool = nonCompact.length > 0 ? nonCompact : english;
            return (
              pool.find((voice) => /^en[-_]us/i.test(String(voice.lang || ""))) || pool[0]
            );
          },

          speakEnglish(text, done) {
            const token = ++this.englishToken;
            let finished = false;

            const finish = (ok) => {
              if (finished || this.englishToken !== token) return;
              finished = true;
              if (this.englishTimer) {
                window.clearTimeout(this.englishTimer);
                this.englishTimer = null;
              }
              this.englishActive = false;
              done(ok);
            };

            if (!this.speechSupported || !text || document.hidden) {
              finish(false);
              return;
            }

            try {
              window.speechSynthesis.cancel();
              const utterance = new SpeechSynthesisUtterance(text);
              const enVoice = this.pickEnglishVoice();
              utterance.lang = (enVoice && enVoice.lang) || "en-US";
              if (enVoice) utterance.voice = enVoice;
              const audioRate = (this.audio && this.audio.playbackRate) || 1;
              const rate = Math.max(0.75, Math.min(1.5, audioRate));
              utterance.rate = rate;
              utterance.pitch = 1;
              const words = text.split(/\s+/).filter(Boolean).length || 1;
              const timeoutMs = Math.max(3000, Math.round((words * 500 + 2000) / rate));
              this.englishTimer = window.setTimeout(() => {
                if (finished || this.englishToken !== token) return;
                finished = true;
                if (this.englishTimer) {
                  window.clearTimeout(this.englishTimer);
                  this.englishTimer = null;
                }
                utterance.onend = null;
                utterance.onerror = null;
                try { window.speechSynthesis.cancel(); } catch (_e) {}
                this.englishActive = false;
                this.englishPlaybackType = null;
                this.englishPlaybackSentenceId = null;
                if (this.englishToken === token) this.englishToken += 1;
                done(false);
              }, timeoutMs);
              this.englishActive = true;
              utterance.onend = () => finish(true);
              utterance.onerror = () => finish(false);
              window.speechSynthesis.speak(utterance);
            } catch (_e) {
              finish(false);
            }
          },

          clearBoundaryTimer() {
            if (this.boundaryTimer) {
              window.clearTimeout(this.boundaryTimer);
              this.boundaryTimer = null;
            }
          },

          boundaryLeadMs() {
            const rate = (this.audio && this.audio.playbackRate) || 1;
            // The server-provided boundary already lands after the last spoken
            // token inside the clip's trailing silence. A small extra lead
            // absorbs timer/rAF jitter without clipping the final word.
            return Math.min(60, Math.max(20, Math.round(25 * rate)));
          },

          needsBoundaryAction(sentence) {
            const repeatSentence = this.el.dataset.repeatSentence === "true";
            const englishMode = this.el.dataset.shadowEnabled === "true";
            const shadowMode = this.el.dataset.shadowMode === "true";

            if (englishMode) {
              if (this.shadowStage === "repeat" && this.shadowStageSentenceId === sentence.id) {
                return true;
              }
              return !this.shadowCompletedIds.has(sentence.id);
            }
            if (repeatSentence && !this.repeatedIds.has(sentence.id)) return true;
            return repeatSentence || shadowMode;
          },

          nextScheduledBoundary(ms) {
            const englishMode = this.el.dataset.shadowEnabled === "true";

            for (const sentence of this.sentences) {
              if (!this.needsBoundaryAction(sentence)) continue;
              const stage =
                this.shadowStageSentenceId === sentence.id ? this.shadowStage : null;

              for (const point of this.pausePointsFor(sentence)) {
                if (point.endMs <= ms) continue;
                if (!englishMode && !point.isFinal) continue;
                if (!englishMode && this.handledPointIds.has(point.id)) continue;

                if (englishMode) {
                  if (stage === "replay" || stage === "repeat") {
                    if (!point.isFinal) continue;
                  } else if (stage !== null) {
                    continue;
                  } else if (this.handledPointIds.has(point.id)) {
                    continue;
                  }
                }

                return {sentence, point};
              }
            }

            return null;
          },

          scheduleBoundaryCheck() {
            this.clearBoundaryTimer();
            if (!this.audio || this.audio.paused || this.shadowPaused) return;
            if (this.shadowStage === "english" || this.shadowStage === "pause") return;
            if (!this.el || !this.el.isConnected) return;

            const rate = this.audio.playbackRate || 1;
            const ms = this.currentTimeMs();
            const next = this.nextScheduledBoundary(ms);
            if (!next) return;

            const boundaryMs = next.point.endMs;
            const targetMs = Math.max(0, boundaryMs - this.boundaryLeadMs());
            const delay = Math.max(0, (targetMs - ms) / rate);

            this.boundaryTimer = window.setTimeout(() => {
              this.boundaryTimer = null;
              this.handleApproachingBoundary(next.sentence, next.point);
            }, delay);
          },

          handleApproachingBoundary(sentence, point) {
            if (!this.audio || this.audio.paused || this.shadowPaused) return;
            if (this.shadowStage === "english" || this.shadowStage === "pause") return;
            if (!this.el || !this.el.isConnected) return;

            const pending = this.nextScheduledBoundary(this.currentTimeMs());
            if (
              !pending ||
              pending.sentence.id !== sentence.id ||
              pending.point.id !== point.id
            ) {
              this.scheduleBoundaryCheck();
              return;
            }

            const ms = this.currentTimeMs();
            const boundaryMs = point.endMs;

            if (ms >= boundaryMs) {
              // Timer ran late; let the regular boundary path handle it.
              if (!this.maybeHandleSentenceBoundary(ms)) {
                this.scheduleBoundaryCheck();
              }
              return;
            }

            const targetMs = Math.max(
              sentence.startMs || 0,
              boundaryMs - this.boundaryLeadMs()
            );
            if (ms < targetMs) {
              // Playback stalled or rate changed; rearm the boundary timer.
              this.scheduleBoundaryCheck();
              return;
            }

            if (!this.handleSentenceBoundary(sentence, point)) {
              this.scheduleBoundaryCheck();
            }
          },

          startShadowPause(sentence, point = null, reason = "english", durationSeconds = null) {
            if (!this.audio) return;
            const pausePoint = point || this.pausePointsFor(sentence).slice(-1)[0];
            this.clearBoundaryTimer();
            this.shadowStage = "pause";
            this.shadowStageSentenceId = sentence.id;
            this.shadowPaused = true;
            this.shadowPausedBoundaryId = sentence.id;
            this.shadowPausedPoint = pausePoint;
            this.shadowPauseReason = reason;
            this.handledPointIds.add(pausePoint.id);
            this.stopFrame();

            const endMs = Math.max(sentence.startMs || 0, pausePoint.endMs - 1);
            this.audio.pause();
            this.updateMediaPlaybackState();
            try { this.audio.currentTime = endMs / 1000; } catch (_e) {}

            const seconds =
              durationSeconds === null ? this.shadowPauseSeconds() : durationSeconds;
            const durationMs = Math.max(500, Math.round(seconds * 1000));
            this.shadowDurationMs = durationMs;
            this.shadowPauseEndsAt = Date.now() + durationMs;
            this.armShadowResumeTimer(durationMs);
            this.startShadowCountdown();
            this.updatePlaybackUI(true);
          },

          armShadowResumeTimer(delayMs) {
            if (this.shadowResumeTimer) {
              window.clearTimeout(this.shadowResumeTimer);
              this.shadowResumeTimer = null;
            }
            this.shadowResumeTimer = window.setTimeout(
              () => this.onShadowResumeTimer(),
              Math.max(0, delayMs)
            );
          },

          onShadowResumeTimer() {
            this.shadowResumeTimer = null;
            if (!this.shadowPaused) return;
            const remaining = Math.max(0, this.shadowPauseEndsAt - Date.now());
            if (remaining <= 0) {
              this.finishShadowPause();
              return;
            }
            this.armShadowResumeTimer(remaining);
            this.renderShadowStatus();
          },

          syncShadowPause() {
            if (!this.shadowPaused) return;
            const remaining = Math.max(0, this.shadowPauseEndsAt - Date.now());
            if (remaining <= 0) {
              this.finishShadowPause();
              return;
            }
            this.armShadowResumeTimer(remaining);
            this.renderShadowStatus();
          },

          finishShadowPause() {
            this.clearBoundaryTimer();
            if (this.shadowResumeTimer) {
              window.clearTimeout(this.shadowResumeTimer);
              this.shadowResumeTimer = null;
            }
            if (this.shadowCountdownTimer) {
              window.clearInterval(this.shadowCountdownTimer);
              this.shadowCountdownTimer = null;
            }

            this.hideShadowStatus();
            this.shadowPaused = false;
            const reason = this.shadowPauseReason || "english";
            const boundary = this.sentences.find((s) => s.id === this.shadowPausedBoundaryId);
            const point = this.shadowPausedPoint;
            this.shadowPausedBoundaryId = null;
            this.shadowPausedPoint = null;
            this.shadowPauseReason = null;
            this.resetShadowStage();
            this.updateMediaPlaybackState();

            if (!this.audio) return;
            if (this.el.dataset.playing === "true" && !this.localPaused && boundary) {
              if (reason === "repeat_replay") {
                this.startRepeatReplay(boundary);
                return;
              }
              if (reason === "shadow_next" || reason === "repeat_next") {
                this.lastMs = this.currentTimeMs();
                this.tryPlay();
                this.scheduleBoundaryCheck();
                return;
              }
              if (point && !point.isFinal) {
                this.lastMs = this.currentTimeMs();
                this.tryPlay();
                this.scheduleBoundaryCheck();
                return;
              }
              if (this.shouldSpeakEnglish(boundary)) {
                this.startEnglishTranslation(boundary);
              } else {
                this.startChineseReplay(boundary);
              }
            }
          },

          cancelShadowPause(resume) {
            this.clearBoundaryTimer();
            if (this.shadowResumeTimer) {
              window.clearTimeout(this.shadowResumeTimer);
              this.shadowResumeTimer = null;
            }
            if (this.shadowCountdownTimer) {
              window.clearInterval(this.shadowCountdownTimer);
              this.shadowCountdownTimer = null;
            }

            this.hideShadowStatus();
            this.shadowPaused = false;
            this.shadowPausedPoint = null;
            this.shadowPauseReason = null;
            this.resetShadowStage();
            this.updateMediaPlaybackState();

            if (resume && this.audio && this.el.dataset.playing === "true") {
              this.lastMs = this.currentTimeMs();
              this.tryPlay();
              this.scheduleBoundaryCheck();
            }
          },

          rescheduleShadowPause() {
            if (!this.shadowPaused) return;
            const seconds =
              this.shadowPauseReason === "repeat_next"
                ? this.repeatPauseSeconds()
                : this.shadowPauseSeconds();
            const durationMs = Math.max(500, Math.round(seconds * 1000));
            if (durationMs === this.shadowDurationMs) return;

            const now = Date.now();
            const elapsed = Math.max(
              0,
              this.shadowDurationMs - Math.max(0, this.shadowPauseEndsAt - now)
            );
            const remaining = Math.max(0, durationMs - elapsed);

            if (this.shadowResumeTimer) {
              window.clearTimeout(this.shadowResumeTimer);
              this.shadowResumeTimer = null;
            }

            this.shadowDurationMs = durationMs;
            this.shadowPauseEndsAt = now + remaining;

            if (remaining <= 0) {
              this.finishShadowPause();
              return;
            }

            this.armShadowResumeTimer(remaining);
            this.startShadowCountdown();
          },

          startShadowCountdown() {
            if (this.shadowCountdownTimer) {
              window.clearInterval(this.shadowCountdownTimer);
              this.shadowCountdownTimer = null;
            }
            this.renderShadowStatus();
            this.shadowCountdownTimer = window.setInterval(() => {
              if (!this.shadowPaused) return;
              this.renderShadowStatus();
            }, 200);
          },

          renderShadowStatus() {
            const el = this.el.querySelector("#car-shadow-status");
            if (!el) return;
            if (!this.shadowPaused) {
              el.classList.add("hidden");
              el.textContent = "";
              return;
            }

            const remainingMs = Math.max(0, this.shadowPauseEndsAt - Date.now());
            const seconds = Math.max(1, Math.ceil(remainingMs / 1000));
            el.textContent = `Pause · ${seconds}s`;
            el.classList.remove("hidden");
          },

          showShadowStatusText(text) {
            const el = this.el.querySelector("#car-shadow-status");
            if (!el) return;
            el.textContent = text;
            el.classList.remove("hidden");
          },

          hideShadowStatus() {
            const el = this.el.querySelector("#car-shadow-status");
            if (!el) return;
            el.classList.add("hidden");
            el.textContent = "";
          },

          pushSentence(sentenceId) {
            if (!sentenceId || sentenceId === this.lastPushedSentenceId) return;
            this.lastPushedSentenceId = sentenceId;
            this.updatePreloads();
            this.pushEvent("car_sentence_changed", {
              chapter_id: this.currentChapterId || null,
              sentence_id: sentenceId,
              time_ms: Math.round(this.currentTimeMs())
            });
          },

          maybePushPosition(force) {
            if (!this.audio || this.destroyedHook) return;
            if (!this.el || !this.el.isConnected) return;
            if (!this.currentChapterId) return;
            if (
              (this.shadowPaused ||
                this.shadowStage === "english" ||
                this.shadowStage === "pause") &&
              !force
            ) return;
            if (!force && this.audio.paused) return;

            const now = Date.now();
            if (!force && now - (this.lastPositionPushAt || 0) < 3000) return;

            this.lastPositionPushAt = now;
            this.writeCheckpoint();
            this.pushEvent("car_playback_position", {
              chapter_id: this.currentChapterId || null,
              seek_request: this.lastSeekRequest,
              time_ms: Math.round(this.currentTimeMs())
            });
          },

          pendingTerminalBoundary() {
            if (!this.sentences || this.sentences.length === 0) return null;
            const repeatSentence = this.el.dataset.repeatSentence === "true";
            const englishMode = this.el.dataset.shadowEnabled === "true";
            if (!repeatSentence && !englishMode) return null;

            if (this.shadowStage === "repeat") {
              const activeRepeat = this.sentences.find(
                (sentence) => sentence.id === this.shadowStageSentenceId
              );
              if (activeRepeat) return activeRepeat;
            }

            for (const sentence of this.sentences) {
              if (englishMode) {
                if (!this.shadowCompletedIds.has(sentence.id)) {
                  return sentence;
                }
              } else if (repeatSentence && !this.repeatedIds.has(sentence.id)) {
                return sentence;
              }
            }

            return null;
          },

          endChapter() {
            if (this.endedPushed) return;

            // Backgrounded timers can let `ended` beat the final boundary
            // timer. Finish any pending repeat/shadow cycle before advancing
            // the chapter so the last sentence is not silently skipped.
            const pendingBoundary = this.pendingTerminalBoundary();
            if (pendingBoundary) {
              this.endedPushed = false;
              const points = this.pausePointsFor(pendingBoundary);
              this.handleSentenceBoundary(pendingBoundary, points[points.length - 1]);

              if (
                this.pendingTerminalBoundary() === null &&
                !this.shadowPaused &&
                this.shadowStage === null
              ) {
                this.endChapter();
              }
              return;
            }

            this.endedPushed = true;
            this.stopFrame();
            this.clearBoundaryTimer();
            this.clearResumeRetry();
            this.cancelEnglishTranslation();
            this.cancelShadowPause(false);
            this.pushEvent("car_chapter_ended", {
              chapter_id: this.currentChapterId || null
            });
          },

          scheduleFrame() {
            if (this.raf) return;
            const tick = () => {
              if (document.hidden || !this.audio || this.audio.paused) {
                this.raf = null;
                return;
              }
              this.updatePlaybackUI();
              this.raf = window.requestAnimationFrame(tick);
            };
            this.raf = window.requestAnimationFrame(tick);
          },

          stopFrame() {
            if (this.raf) {
              window.cancelAnimationFrame(this.raf);
              this.raf = null;
            }
          }
        };
      </script>
    </Layouts.app>
    """
  end

  defp car_pause_id(2.0), do: "2"
  defp car_pause_id(3.0), do: "3"
  defp car_pause_id(5.0), do: "5"
  defp car_pause_id(8.0), do: "8"

  defp speed_close?(a, b) when is_number(a) and is_number(b), do: abs(a - b) < 0.001
  defp speed_close?(_, _), do: false

  defp car_pill_class(true) do
    "min-h-11 rounded-xl border border-primary bg-primary px-3 py-2 text-xs font-semibold text-primary-content transition-colors"
  end

  defp car_pill_class(false) do
    "min-h-11 rounded-xl border border-base-300/70 bg-base-200/50 px-3 py-2 text-xs font-medium text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
  end
end
