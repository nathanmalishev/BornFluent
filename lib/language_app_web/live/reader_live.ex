defmodule LanguageAppWeb.ReaderLive do
  @moduledoc """
  Story reader (`/stories/:id`).

  Loads a published story with its ordered chapters/sentences/tokens through
  `LanguageApp.Library.get_published_story_with_content/1`, renders tokenized
  sentences (grapheme offsets into `sentence.zh_text`), and provides:

    * display settings (pinyin mode, English, tone colors, font size, theme,
      playback speed) persisted through `LanguageApp.Settings` when signed in
    * a word bottom sheet with definitions and `Vocabulary.mark_word/3`
    * reading-progress persistence via
      `Library.update_user_story_progress/3`
    * a sticky sentence audio player with colocated `.ReaderAudio` JS hook

  Audio contract: sentence `audio_url` (or, when absent, the chapter
  `audio_url`) holds a storage object key resolved to a signed URL once per
  chapter load. Token `start_ms`/`end_ms` are relative to the active sentence
  clip; for chapter-audio fallback the sentence `audio_start_ms` offset is
  applied in the player hook.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{Library, Settings, Storage, Vocabulary}
  alias LanguageApp.Settings.UserSettings
  alias LanguageAppWeb.{ReaderComponents, ReaderHelpers}

  @speeds [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
  @mark_statuses ["learning", "known", "needs_practice"]

  ## Mount

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case parse_integer(id) do
      nil ->
        redirect_missing(socket)

      story_id ->
        case Library.get_published_story_with_content(story_id) do
          nil -> redirect_missing(socket)
          story -> mount_story(story, socket)
        end
    end
  end

  defp story_page_title(story) do
    base =
      [story.title_en, story.title_zh]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" · ")

    base = if base == "", do: gettext("Reader"), else: base
    "#{base} · HSK #{story.hsk_level}"
  end

  defp story_page_description(story) do
    description =
      case story.description do
        text when is_binary(text) -> String.trim(text)
        _ -> ""
      end

    if description != "" do
      String.slice(description, 0, 160)
    else
      title = story.title_en || story.title_zh || gettext("Mandarin story")

      "Read #{title} — a graded Mandarin story at HSK level #{story.hsk_level} with synchronized audio, pinyin, and tap-to-look-up vocabulary."
    end
  end

  defp story_json_ld(story, canonical_url, description) do
    data = %{
      "@context" => "https://schema.org",
      "@type" => "LearningResource",
      "name" => story.title_en || story.title_zh,
      "description" => description,
      "inLanguage" => "zh-CN",
      "learningResourceType" => "Graded reader",
      "educationalLevel" => "HSK #{story.hsk_level}",
      "url" => canonical_url,
      "mainEntityOfPage" => canonical_url,
      "image" => url(~p"/images/og-image.png"),
      "isPartOf" => %{"@type" => "WebSite", "name" => "BornFluent", "url" => url(~p"/")},
      "publisher" => %{
        "@type" => "Organization",
        "name" => "BornFluent",
        "url" => url(~p"/")
      }
    }

    data =
      if story.title_zh in [nil, ""] do
        data
      else
        Map.put(data, "alternateName", story.title_zh)
      end

    case story.published_at do
      %DateTime{} = published_at ->
        Map.put(data, "datePublished", DateTime.to_iso8601(published_at))

      _ ->
        data
    end
  end

  defp redirect_missing(socket) do
    socket =
      socket
      |> put_flash(:error, gettext("Story not found."))
      |> redirect(to: ~p"/")

    {:ok, socket}
  end

  defp mount_story(story, socket) do
    user = socket.assigns.current_user
    chapters = story.chapters || []
    settings = settings_for(user)
    word_statuses = word_statuses_for(user)
    progress = if user, do: Library.get_user_story_progress(user.id, story.id)

    {chapter, chapter_index} = initial_chapter(chapters, progress)
    sentences = if chapter, do: build_sentence_views(chapter), else: []
    sentence_index = initial_sentence_index(sentences, progress)

    canonical_url = url(~p"/stories/#{story.id}")
    description = story_page_description(story)

    socket =
      socket
      |> assign(:page_title, story_page_title(story))
      |> assign(:page_description, description)
      |> assign(:canonical_url, canonical_url)
      |> assign(:og_type, "article")
      |> assign(:json_ld, story_json_ld(story, canonical_url, description))
      |> assign(:story, story)
      |> assign(:chapters, chapters)
      |> assign(:chapter, chapter)
      |> assign(:chapter_index, chapter_index)
      |> assign(:chapter_count, length(chapters))
      |> assign(:sentences, sentences)
      |> assign(:settings, settings)
      |> assign(:settings_open?, false)
      |> assign(:word_sheet, nil)
      |> assign(:word_statuses, word_statuses)
      |> assign(:signed_in?, not is_nil(user))
      |> assign(:playing?, false)
      |> assign_sentence(sentence_index)

    socket =
      if connected?(socket) do
        socket =
          if user, do: push_event(socket, "set-theme", %{theme: settings.theme}), else: socket

        persist_progress(socket)
      else
        socket
      end

    {:ok, socket}
  end

  ## Events

  @impl true
  def handle_event("open_settings", _params, socket) do
    {:noreply, assign(socket, :settings_open?, true)}
  end

  def handle_event("close_settings", _params, socket) do
    {:noreply, assign(socket, :settings_open?, false)}
  end

  def handle_event("update_setting", %{"field" => field, "value" => value}, socket) do
    case coerce_setting(field, value) do
      {:ok, setting} -> {:noreply, apply_setting(socket, setting)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("set_speed", %{"speed" => speed}, socket) do
    case ReaderHelpers.parse_speed(speed) do
      nil -> {:noreply, socket}
      speed -> {:noreply, apply_setting(socket, {:playback_speed, speed})}
    end
  end

  def handle_event("cycle_speed", _params, socket) do
    current = socket.assigns.settings.playback_speed
    next = Enum.find(@speeds, fn speed -> speed > current + 0.001 end) || hd(@speeds)
    {:noreply, apply_setting(socket, {:playback_speed, next})}
  end

  def handle_event("select_token", %{"token-id" => token_id}, socket) do
    with id when is_integer(id) <- parse_integer(token_id),
         %{} = token <- find_token(socket.assigns.sentences, id) do
      status = Map.get(socket.assigns.word_statuses, token.entry_id, "new")

      word_sheet = %{
        token_id: token.id,
        surface: token.surface,
        pinyin: token.pinyin,
        hsk_level: token.hsk_level,
        definitions: token.definitions,
        entry_id: token.entry_id,
        status: status
      }

      {:noreply, assign(socket, :word_sheet, word_sheet)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close_word_sheet", _params, socket) do
    {:noreply, assign(socket, :word_sheet, nil)}
  end

  def handle_event("mark_word", %{"status" => status}, socket) when status in @mark_statuses do
    case {socket.assigns.current_user, socket.assigns.word_sheet} do
      {%{id: user_id}, %{entry_id: entry_id, surface: surface} = sheet}
      when is_integer(entry_id) ->
        case Vocabulary.mark_word(user_id, entry_id, status) do
          {:ok, _progress} ->
            socket =
              socket
              |> assign(
                :word_statuses,
                Map.put(socket.assigns.word_statuses, entry_id, status)
              )
              |> assign(:word_sheet, Map.put(sheet, :status, status))
              |> put_flash(:info, mark_confirmation(surface, status))

            {:noreply, socket}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, gettext("Could not save this word."))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("mark_word", _params, socket), do: {:noreply, socket}

  def handle_event("play_sentence", %{"sentence-id" => sentence_id}, socket) do
    with id when is_integer(id) <- parse_integer(sentence_id),
         index when is_integer(index) <- sentence_index(socket.assigns.sentences, id) do
      socket = assign_sentence(socket, index, %{word_sheet: nil})
      socket = assign(socket, :playing?, socket.assigns.has_audio?)
      {:noreply, persist_progress(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_play", _params, socket) do
    if socket.assigns.has_audio? do
      playing? = not socket.assigns.playing?
      socket = assign(socket, :playing?, playing?)
      socket = if playing?, do: persist_progress(socket), else: socket
      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_event("prev_sentence", _params, socket), do: {:noreply, move_sentence(socket, -1)}
  def handle_event("next_sentence", _params, socket), do: {:noreply, move_sentence(socket, 1)}

  def handle_event("audio_ended", params, socket) do
    current = socket.assigns.current_sentence
    reported_id = params["sentence_id"]

    if (is_binary(reported_id) and current) && to_string(current.id) != reported_id do
      {:noreply, socket}
    else
      next_index = socket.assigns.sentence_index + 1

      if next_index < socket.assigns.sentence_count do
        socket =
          socket
          |> assign_sentence(next_index, %{word_sheet: nil})
          |> assign(:playing?, socket.assigns.has_audio?)
          |> persist_progress()

        {:noreply, socket}
      else
        {:noreply, assign(socket, :playing?, false)}
      end
    end
  end

  def handle_event("select_chapter", %{"chapter-id" => chapter_id}, socket) do
    with id when is_integer(id) <- parse_integer(chapter_id),
         index when is_integer(index) <-
           Enum.find_index(socket.assigns.chapters, &(&1.id == id)) do
      chapter = Enum.at(socket.assigns.chapters, index)
      sentences = build_sentence_views(chapter)

      socket =
        socket
        |> assign(:chapter, chapter)
        |> assign(:chapter_index, index)
        |> assign(:sentences, sentences)
        |> assign(:playing?, false)
        |> assign(:word_sheet, nil)
        |> assign_sentence(0)
        |> persist_progress()

      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("select_chapter", _params, socket), do: {:noreply, socket}

  ## Settings handling

  defp coerce_setting("pinyin_mode", value) when value in ["off", "smart", "full"],
    do: {:ok, {:pinyin_mode, value}}

  defp coerce_setting("font_size", value)
       when value in ["small", "medium", "large", "xlarge"],
       do: {:ok, {:font_size, value}}

  defp coerce_setting("theme", value) when value in ["dark", "light", "warm"],
    do: {:ok, {:theme, value}}

  defp coerce_setting("show_english", value) do
    case ReaderHelpers.parse_boolean(value) do
      true -> {:ok, {:show_english, true}}
      false -> {:ok, {:show_english, false}}
      nil -> :error
    end
  end

  defp coerce_setting("tone_colors", value) do
    case ReaderHelpers.parse_boolean(value) do
      true -> {:ok, {:tone_colors, true}}
      false -> {:ok, {:tone_colors, false}}
      nil -> :error
    end
  end

  defp coerce_setting("playback_speed", value) do
    case ReaderHelpers.parse_speed(value) do
      nil -> :error
      speed -> {:ok, {:playback_speed, speed}}
    end
  end

  defp coerce_setting(_field, _value), do: :error

  defp apply_setting(socket, {key, value}) do
    user = socket.assigns.current_user
    attrs = %{key => value}

    result =
      if user do
        case Settings.update_user_settings(user.id, attrs) do
          {:ok, settings} -> {:ok, settings}
          {:error, _changeset} -> {:error, :invalid}
        end
      else
        {:ok, Map.put(socket.assigns.settings, key, value)}
      end

    case result do
      {:ok, settings} ->
        socket = assign(socket, :settings, settings)

        if key == :theme do
          push_event(socket, "set-theme", %{theme: settings.theme})
        else
          socket
        end

      {:error, :invalid} ->
        put_flash(socket, :error, gettext("Could not update that setting."))
    end
  end

  ## Sentence navigation

  defp move_sentence(socket, delta) do
    sentences = socket.assigns.sentences
    new_index = socket.assigns.sentence_index + delta

    if sentences != [] and new_index >= 0 and new_index < length(sentences) do
      socket
      |> assign_sentence(new_index, %{word_sheet: nil})
      |> persist_progress()
    else
      socket
    end
  end

  defp assign_sentence(socket, index, extra \\ %{}) do
    sentences = socket.assigns.sentences
    count = length(sentences)
    index = if count == 0, do: 0, else: index |> max(0) |> min(count - 1)
    sentence = if count == 0, do: nil, else: Enum.at(sentences, index)

    socket =
      socket
      |> assign(:sentence_index, index)
      |> assign(:sentence_count, count)
      |> assign(:current_sentence, sentence)
      |> assign(:audio_url, sentence && sentence.audio_url)
      |> assign(:audio_offset_ms, (sentence && sentence.audio_offset_ms) || 0)
      |> assign(:duration_ms, (sentence && sentence.duration_ms) || 0)
      |> assign(:has_audio?, not is_nil(sentence && sentence.audio_url))

    Enum.reduce(extra, socket, fn {key, value}, socket -> assign(socket, key, value) end)
  end

  ## Progress

  defp persist_progress(socket) do
    case {socket.assigns[:current_user], socket.assigns[:chapter], socket.assigns[:story]} do
      {%{id: user_id}, %{id: chapter_id}, %{id: story_id}} ->
        sentence = socket.assigns[:current_sentence]
        sentence_id = if sentence, do: sentence.id
        percent = ReaderHelpers.percent_complete(socket.assigns.chapters, chapter_id, sentence_id)
        now = DateTime.utc_now()

        attrs = %{
          chapter_id: chapter_id,
          sentence_id: sentence_id,
          percent_complete: percent,
          last_read_at: now
        }

        attrs =
          if percent >= 100.0 do
            Map.put(attrs, :completed_at, now)
          else
            attrs
          end

        _ = Library.update_user_story_progress(user_id, story_id, attrs)
        socket

      _ ->
        socket
    end
  end

  ## Content loading / view models

  defp settings_for(nil), do: %UserSettings{}
  defp settings_for(%{id: user_id}), do: Settings.get_user_settings(user_id)

  defp word_statuses_for(nil), do: %{}

  defp word_statuses_for(%{id: user_id}) do
    user_id
    |> Vocabulary.get_user_progress()
    |> Map.new(fn progress -> {progress.dictionary_entry_id, progress.status} end)
  end

  defp initial_chapter([], _progress), do: {nil, 0}

  defp initial_chapter(chapters, progress) do
    index =
      if progress && progress.chapter_id do
        Enum.find_index(chapters, &(&1.id == progress.chapter_id)) || 0
      else
        0
      end

    {Enum.at(chapters, index), index}
  end

  defp initial_sentence_index([], _progress), do: 0

  defp initial_sentence_index(sentences, progress) do
    if progress && progress.sentence_id do
      Enum.find_index(sentences, &(&1.id == progress.sentence_id)) || 0
    else
      0
    end
  end

  defp build_sentence_views(%{sentences: sentences} = chapter) do
    chapter_audio_url = resolve_audio_url(Map.get(chapter, :audio_url))

    (sentences || [])
    |> Enum.map(fn sentence -> build_sentence_view(sentence, chapter_audio_url) end)
  end

  defp build_sentence_views(_chapter), do: []

  defp build_sentence_view(sentence, chapter_audio_url) do
    token_views = Enum.map(sentence.tokens || [], &token_view/1)
    resolved_sentence_audio = resolve_audio_url(sentence.audio_url)
    audio_url = resolved_sentence_audio || chapter_audio_url

    offset_ms =
      cond do
        resolved_sentence_audio -> 0
        audio_url -> sentence.audio_start_ms || 0
        true -> 0
      end

    %{
      id: sentence.id,
      position: sentence.position,
      zh_text: sentence.zh_text,
      pinyin: sentence.pinyin,
      en_text: sentence.en_text,
      tokens: token_views,
      segments: ReaderHelpers.build_segments(sentence.zh_text, token_views),
      has_tokens?: token_views != [],
      audio_url: audio_url,
      audio_offset_ms: offset_ms,
      duration_ms: sentence_duration_ms(sentence, token_views)
    }
  end

  defp token_view(token) do
    entry = token.dictionary_entry
    pinyin = ReaderHelpers.token_pinyin(token)

    %{
      id: token.id,
      position: token.position,
      surface: token.surface,
      pinyin: pinyin,
      tone: ReaderHelpers.tone_of(pinyin),
      hsk_level: token.hsk_level || (entry && entry.hsk_level),
      char_start: token.char_start,
      char_end: token.char_end,
      start_ms: token.start_ms,
      end_ms: token.end_ms,
      entry_id: entry && entry.id,
      definitions: ReaderHelpers.normalize_definitions(entry && entry.definitions)
    }
  end

  defp sentence_duration_ms(sentence, token_views) do
    max_token =
      token_views
      |> Enum.map(fn token -> token.end_ms || 0 end)
      |> Enum.max(fn -> 0 end)

    range =
      case {sentence.audio_start_ms, sentence.audio_end_ms} do
        {start_ms, end_ms}
        when is_integer(start_ms) and is_integer(end_ms) and end_ms > start_ms ->
          end_ms - start_ms

        _ ->
          0
      end

    if range > 0, do: range, else: max_token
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

  defp find_token(sentences, token_id) do
    Enum.find_value(sentences, fn sentence ->
      Enum.find(sentence.tokens, fn token -> token.id == token_id end)
    end)
  end

  defp sentence_index(sentences, sentence_id) do
    Enum.find_index(sentences, &(&1.id == sentence_id))
  end

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp mark_confirmation(surface, "known"), do: "Marked “#{surface}” as known."
  defp mark_confirmation(surface, "learning"), do: "Marked “#{surface}” as learning."
  defp mark_confirmation(surface, "needs_practice"), do: "Marked “#{surface}” as needs practice."

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:library}>
      <div
        id="reader-page"
        class="flex min-h-[60dvh] flex-col gap-4 pb-40"
        data-pinyin-mode={@settings.pinyin_mode}
        data-show-english={to_string(@settings.show_english)}
        data-tone-colors={to_string(@settings.tone_colors)}
        data-theme={@settings.theme}
        data-font-size={@settings.font_size}
        data-playback-speed={@settings.playback_speed}
        data-chapter-id={@chapter && @chapter.id}
        data-sentence-id={@current_sentence && @current_sentence.id}
      >
        <ReaderComponents.reader_top_bar
          chapter_index={@chapter_index}
          chapter_count={@chapter_count}
        />

        <%= cond do %>
          <% @chapters == [] -> %>
            <div
              id="reader-empty-story"
              class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
            >
              <.icon name="hero-book-open" class="mx-auto size-8 text-base-content/35" />
              <p class="mt-3 text-sm text-base-content/65">
                {gettext("This story doesn't have any chapters yet.")}
              </p>
              <.link
                id="reader-empty-back-link"
                navigate={~p"/"}
                class="mt-4 inline-flex min-h-11 items-center rounded-xl bg-primary px-4 py-2 text-sm font-semibold text-primary-content"
              >
                {gettext("Back to Library")}
              </.link>
            </div>
          <% is_nil(@chapter) -> %>
            <div
              id="reader-empty-chapter"
              class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 px-5 py-10 text-center"
            >
              <p class="text-sm text-base-content/65">{gettext("No chapters available.")}</p>
            </div>
          <% true -> %>
            <header class="space-y-1 px-1">
              <h1 id="reader-story-title" class="font-cjk text-2xl font-semibold tracking-tight">
                {@story.title_zh}
              </h1>
              <p
                :if={@story.title_en not in [nil, ""]}
                id="reader-story-title-en"
                class="text-sm text-base-content/55"
              >
                {@story.title_en}
              </p>
            </header>

            <ReaderComponents.chapter_tabs
              chapters={@chapters}
              chapter_index={@chapter_index}
              chapter_count={@chapter_count}
            />

            <div class="flex items-center gap-2 px-1">
              <h2
                id="reader-chapter-title"
                class="font-cjk text-base font-semibold text-base-content/85"
              >
                {chapter_title(@chapter, @chapter_index)}
              </h2>
              <span
                :if={@chapter.title_en not in [nil, ""]}
                class="truncate text-xs text-base-content/45"
              >
                {@chapter.title_en}
              </span>
            </div>

            <div
              id="reader-content"
              class="rounded-3xl border border-base-300/60 bg-base-100/40 px-4 py-3 sm:px-5"
            >
              <%= if @sentences == [] do %>
                <div id="reader-empty-chapter-body" class="py-8 text-center">
                  <p class="text-sm text-base-content/60">
                    {gettext("This chapter has no sentences yet.")}
                  </p>
                </div>
              <% else %>
                <ReaderComponents.sentence_list
                  sentences={@sentences}
                  current_sentence_id={@current_sentence && @current_sentence.id}
                  settings={@settings}
                  word_statuses={@word_statuses}
                />
              <% end %>
            </div>
        <% end %>
      </div>

      <ReaderComponents.audio_player
        :if={@chapter && @sentences != []}
        audio_url={@audio_url}
        has_audio?={@has_audio?}
        playing?={@playing?}
        current_sentence={@current_sentence}
        sentence_index={@sentence_index}
        sentence_count={@sentence_count}
        chapter_index={@chapter_index}
        chapter_count={@chapter_count}
        audio_offset_ms={@audio_offset_ms}
        duration_ms={@duration_ms}
        settings={@settings}
      />

      <ReaderComponents.word_sheet
        :if={@word_sheet}
        word_sheet={@word_sheet}
        signed_in?={@signed_in?}
      />

      <ReaderComponents.settings_sheet
        :if={@settings_open?}
        settings={@settings}
        signed_in?={@signed_in?}
      />
    </Layouts.app>
    """
  end

  defp chapter_title(%{title_zh: title_zh}, _index) when is_binary(title_zh) and title_zh != "",
    do: title_zh

  defp chapter_title(_chapter, index), do: "Chapter #{index + 1}"
end
