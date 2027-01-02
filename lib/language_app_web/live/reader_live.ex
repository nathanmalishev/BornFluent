defmodule LanguageAppWeb.ReaderLive do
  @moduledoc """
  Story reader (`/stories/:id`).

  Loads a published story with its ordered chapters/sentences/tokens through
  `LanguageApp.Library.get_published_story_with_content/1`, renders tokenized
  sentences (grapheme offsets into `sentence.zh_text`), and provides:

    * display settings (pinyin mode, English, tone colors, font size, theme,
      playback speed, shadow reading) persisted through `LanguageApp.Settings` when signed in
    * a word bottom sheet with definitions and `Vocabulary.mark_word/3`
    * reading-progress persistence via
      `Library.update_user_story_progress/3`
    * chapter navigation via swipe gestures, previous/next buttons, and tabs
  * a sticky whole-chapter audio player with colocated `.ReaderAudio` JS hook,
    word-by-word stepping/timer, and automatic next-chapter playback

  Audio contract: the chapter `audio_url` storage key is resolved once per
  chapter load via `Storage.signed_get_url/1` and played as a single MP3.
  Sentence `audio_start_ms`/`audio_end_ms` are offsets within that chapter
  audio; token `start_ms`/`end_ms` are relative to the sentence clip and are
  converted to chapter-absolute offsets for markup and the chapter word
  timeline.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{
    Accounts,
    CustomStories,
    Languages,
    Library,
    Settings,
    Storage,
    Terms,
    Vocabulary
  }

  alias LanguageApp.Content.{WordBreakdown, WordLookup}
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker
  alias LanguageApp.Settings.UserSettings
  alias LanguageAppWeb.{ReaderComponents, ReaderHelpers}

  @mark_statuses ["learning", "known", "needs_practice"]
  @toggle_fields %{
    "tone_colors" => :tone_colors,
    "show_english" => :show_english,
    "auto_scroll" => :auto_scroll,
    "continuous_reading" => :continuous_reading,
    "shadow_reading" => :shadow_reading,
    "repeat_sentence" => :repeat_sentence
  }

  ## Mount

  @impl true
  def mount(%{"id" => id} = params, session, socket) do
    case parse_integer(id) do
      nil ->
        redirect_missing(socket)

      story_id ->
        if socket.assigns[:language_route_prefixed?] do
          case Library.get_published_story_with_content(story_id,
                 language: socket.assigns.language_code
               ) do
            nil -> redirect_missing(socket)
            story -> mount_story(story, socket, session)
          end
        else
          case Library.get_published_story_with_content(story_id) do
            nil ->
              redirect_missing(socket)

            story ->
              if story.language_code == socket.assigns.language_code do
                mount_story(story, socket, session)
              else
                {:ok,
                 redirect(socket,
                   to: language_redirect_path(story.language_code, story.id, params["word"])
                 )}
              end
          end
        end
    end
  end

  defp language_redirect_path(language_code, story_id, word) do
    base = language_path(language_code, "/stories/#{story_id}")

    if is_binary(word) and String.trim(word) != "" do
      base <> "?" <> URI.encode_query(%{"word" => word})
    else
      base
    end
  end

  defp story_page_title(story) do
    base =
      [story.title_en, story.title_zh]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" · ")

    base = if base == "", do: gettext("Reader"), else: base
    "#{base} · #{Languages.level_label(story.language_code, story.hsk_level)}"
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
      title = story.title_en || story.title_zh || gettext("Graded story")
      language = Languages.get!(story.language_code)

      "Read #{title} — #{language.name()} graded story at #{Languages.level_label(language, story.hsk_level)} with synchronized audio and tap-to-lookup vocabulary."
    end
  end

  defp story_json_ld(story, canonical_url, description) do
    data = %{
      "@context" => "https://schema.org",
      "@type" => "LearningResource",
      "name" => story.title_en || story.title_zh,
      "description" => description,
      "inLanguage" => Languages.get!(story.language_code).locale(),
      "learningResourceType" => "Graded reader",
      "educationalLevel" => Languages.level_label(story.language_code, story.hsk_level),
      "url" => canonical_url,
      "mainEntityOfPage" => canonical_url,
      "image" => url(~p"/images/og-image.png"),
      "isPartOf" => %{
        "@type" => "WebSite",
        "name" => "BornFluent",
        "url" => absolute_language_url(story.language_code, "/")
      },
      "publisher" => %{
        "@type" => "Organization",
        "name" => "BornFluent",
        "url" => absolute_language_url(story.language_code, "/")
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
      |> redirect(to: language_home_path(socket.assigns.language))

    {:ok, socket}
  end

  defp mount_story(story, socket, session) do
    user = socket.assigns.current_user
    custom_story? = story.source == "custom"
    terms_accepted? = not custom_story? or Terms.accepted?(user, session)
    upvotes_count = if custom_story?, do: CustomStories.upvotes_count(story.id), else: 0
    upvoted? = custom_story? and CustomStories.upvoted?(story.id, user && user.id)
    chapters = story.chapters || []
    settings = settings_for(user)
    word_statuses = word_statuses_for(user)
    progress = if user, do: Library.get_user_story_progress(user.id, story.id)

    chapter_sections = build_chapter_sections(chapters)

    dictionary_cards =
      if terms_accepted?,
        do: build_dictionary_cards(chapter_sections, story.language_code),
        else: %{}

    {chapter, chapter_index} = initial_chapter(chapters, progress)
    chapter_data = Enum.at(chapter_sections, chapter_index) || build_chapter_data(nil)
    sentence_index = initial_sentence_index(chapter_data.sentences, progress)

    canonical_url = absolute_language_url(socket.assigns.language, "/stories/#{story.id}")
    description = story_page_description(story)

    socket =
      socket
      |> assign(:page_title, story_page_title(story))
      |> assign(:page_description, description)
      |> assign(:canonical_url, canonical_url)
      |> assign(:og_type, "article")
      |> assign(:json_ld, story_json_ld(story, canonical_url, description))
      |> assign(:story, story)
      |> assign(:custom_story?, custom_story?)
      |> assign(:terms_accepted?, terms_accepted?)
      |> assign(:upvotes_count, upvotes_count)
      |> assign(:upvoted?, upvoted?)
      |> assign(:terms_return_to, language_path(socket.assigns.language, "/stories/#{story.id}"))
      |> assign(:chapters, chapters)
      |> assign(:chapter_sections, chapter_sections)
      |> assign(:chapter, chapter)
      |> assign(:chapter_index, chapter_index)
      |> assign(:chapter_count, length(chapters))
      |> assign(:settings, settings)
      |> assign(
        :shadow_pause_custom?,
        not ReaderHelpers.pause_preset?(settings.shadow_pause_seconds)
      )
      |> assign(
        :repeat_pause_custom?,
        not ReaderHelpers.pause_preset?(settings.repeat_pause_seconds)
      )
      |> assign(:settings_open?, false)
      |> assign(:dictionary_cards, dictionary_cards)
      |> assign(:word_sheet, nil)
      |> assign(:word_param, nil)
      |> assign(:word_statuses, word_statuses)
      |> assign(:signed_in?, not is_nil(user))
      |> assign(:seek_ms, 0)
      |> assign(:seek_request, 0)
      |> assign_chapter_data(chapter_data, playing?: false, sentence_index: sentence_index)

    socket =
      if connected?(socket) do
        _ = WordLookup.subscribe()

        socket =
          if user, do: push_event(socket, "set-theme", %{theme: settings.theme}), else: socket

        persist_progress(socket)
      else
        socket
      end

    {:ok, socket}
  end

  ## Routing / URL state

  @impl true
  def handle_params(params, uri, socket) do
    socket = assign(socket, :current_path, URI.parse(uri).path || "/")

    if socket.assigns.terms_accepted? do
      case Map.get(params, "word") do
        nil ->
          {:noreply,
           socket
           |> assign(:word_param, nil)
           |> assign(:word_sheet, nil)}

        raw ->
          case parse_integer(raw) do
            nil ->
              {:noreply, push_patch(socket, to: reader_path(socket), replace: true)}

            id ->
              case find_token(rendered_sentences(socket), id) do
                {sentence, token} ->
                  {:noreply, open_word_sheet(socket, id, sentence, token)}

                nil ->
                  # Deep links can point at a token in a chapter that is not
                  # rendered when continuous reading is off; switch to it.
                  case find_token_in_sections(socket.assigns.chapter_sections, id) do
                    {section, section_index, sentence, token} ->
                      socket =
                        activate_section_for_token(socket, section, section_index, sentence)

                      {:noreply, open_word_sheet(socket, id, sentence, token)}

                    nil ->
                      {:noreply, push_patch(socket, to: reader_path(socket), replace: true)}
                  end
              end
          end
      end
    else
      if Map.has_key?(params, "word") do
        {:noreply, push_patch(socket, to: reader_path(socket), replace: true)}
      else
        {:noreply, assign(socket, word_param: nil, word_sheet: nil)}
      end
    end
  end

  ## Events

  @impl true
  def handle_event("accept_terms", params, socket) when is_map(params) do
    case {socket.assigns.current_user, to_string(params["terms_accepted"])} do
      {%{} = user, value} when value in ["true", "on", "1"] ->
        case Accounts.accept_terms(user) do
          {:ok, updated_user} ->
            socket =
              socket
              |> assign(:current_user, updated_user)
              |> assign(:terms_accepted?, true)
              |> ensure_dictionary_cards()
              |> put_flash(:info, gettext("Terms of Service accepted."))

            {:noreply, socket}

          {:error, _changeset} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               gettext("Could not save your Terms of Service acceptance. Please try again.")
             )}
        end

      {nil, _value} ->
        {:noreply,
         put_flash(socket, :error, gettext("Please sign in to accept the Terms of Service."))}

      _ ->
        {:noreply,
         put_flash(socket, :error, gettext("You must agree to the Terms of Service to continue."))}
    end
  end

  def handle_event("toggle_upvote", _params, socket) do
    cond do
      not socket.assigns.custom_story? or not socket.assigns.terms_accepted? ->
        {:noreply, socket}

      is_nil(socket.assigns.current_user) ->
        {:noreply, put_flash(socket, :error, gettext("Sign in to upvote community stories."))}

      true ->
        case CustomStories.toggle_upvote(socket.assigns.story.id, socket.assigns.current_user.id) do
          {:ok, %{upvoted?: upvoted?, upvotes_count: upvotes_count}} ->
            {:noreply,
             socket
             |> assign(:upvoted?, upvoted?)
             |> assign(:upvotes_count, upvotes_count)}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, gettext("Could not update that upvote."))}
        end
    end
  end

  def handle_event("open_settings", _params, socket) do
    {:noreply, assign(socket, :settings_open?, true)}
  end

  def handle_event("close_settings", _params, socket) do
    {:noreply, assign(socket, :settings_open?, false)}
  end

  def handle_event("update_setting", %{"field" => field, "setting" => "toggle"}, socket) do
    case Map.fetch(@toggle_fields, field) do
      {:ok, :tone_colors} ->
        if Languages.tones?(socket.assigns[:language_code] || "zh") do
          value = not Map.fetch!(socket.assigns.settings, :tone_colors)
          {:noreply, apply_setting(socket, {:tone_colors, value})}
        else
          {:noreply, socket}
        end

      {:ok, key} ->
        value = not Map.fetch!(socket.assigns.settings, key)
        {:noreply, apply_setting(socket, {key, value})}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("update_setting", %{"field" => field, "setting" => value}, socket) do
    if field == "pinyin_mode" and
         not Languages.feature?(socket.assigns[:language_code] || "zh", :reading_aid) do
      {:noreply, socket}
    else
      case coerce_setting(field, value) do
        {:ok, {:tone_colors, _}} ->
          if Languages.tones?(socket.assigns[:language_code] || "zh") do
            case coerce_setting(field, value) do
              {:ok, setting} -> {:noreply, apply_setting(socket, setting)}
              :error -> {:noreply, socket}
            end
          else
            {:noreply, socket}
          end

        {:ok, setting} ->
          {:noreply, apply_setting(socket, setting)}

        :error ->
          {:noreply, socket}
      end
    end
  end

  def handle_event("set_speed", %{"speed" => speed}, socket) do
    case ReaderHelpers.parse_speed(speed) do
      nil -> {:noreply, socket}
      speed -> {:noreply, apply_setting(socket, {:playback_speed, speed})}
    end
  end

  def handle_event("set_shadow_pause", %{"custom" => "true"}, socket) do
    {:noreply, assign(socket, :shadow_pause_custom?, true)}
  end

  def handle_event("set_repeat_pause", %{"custom" => "true"}, socket) do
    {:noreply, assign(socket, :repeat_pause_custom?, true)}
  end

  def handle_event("set_shadow_pause", params, socket) when is_map(params) do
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

        socket =
          socket
          |> assign(:shadow_pause_custom?, custom?)
          |> apply_setting({:shadow_pause_seconds, seconds})

        {:noreply, socket}
    end
  end

  def handle_event("set_repeat_pause", params, socket) when is_map(params) do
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

        socket =
          socket
          |> assign(:repeat_pause_custom?, custom?)
          |> apply_setting({:repeat_pause_seconds, seconds})

        {:noreply, socket}
    end
  end

  def handle_event("select_token", %{"token-id" => token_id}, socket) do
    with id when is_integer(id) <- parse_integer(token_id),
         {_sentence, _token} <- find_token(rendered_sentences(socket), id) do
      {:noreply, push_patch(socket, to: reader_path(socket, word: id))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close_word_sheet", _params, socket) do
    socket = assign(socket, :word_sheet, nil)

    if is_integer(socket.assigns[:word_param]) do
      {:noreply, push_patch(socket, to: reader_path(socket))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("mark_word", %{"status" => status}, socket) when status in @mark_statuses do
    case {socket.assigns.current_user, socket.assigns.word_sheet} do
      {%{id: user_id}, %{entry_id: entry_id, surface: surface} = sheet}
      when is_integer(entry_id) ->
        mark_opts =
          case Map.get(sheet, :sentence_id) do
            sentence_id when is_integer(sentence_id) -> [reference_sentence_id: sentence_id]
            _ -> []
          end

        case Vocabulary.mark_word(user_id, entry_id, status, mark_opts) do
          {:ok, _progress} ->
            _ = maybe_enqueue_word_audio(entry_id)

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
    if not socket.assigns.terms_accepted? do
      {:noreply, socket}
    else
      with id when is_integer(id) <- parse_integer(sentence_id),
           %{} = sentence <- find_rendered_sentence(socket, id) do
        socket = select_play_sentence(socket, sentence)
        sentence = socket.assigns.current_sentence

        socket =
          socket
          |> assign(:playing?, socket.assigns.has_audio?)
          |> assign(:seek_ms, sentence.start_ms || 0)
          |> bump_seek_request()
          |> assign_word_for_sentence(sentence)
          |> persist_progress()

        {:noreply, socket}
      else
        _ -> {:noreply, socket}
      end
    end
  end

  def handle_event("toggle_play", _params, socket) do
    cond do
      not socket.assigns.terms_accepted? ->
        {:noreply, socket}

      socket.assigns.has_audio? ->
        playing? = not socket.assigns.playing?
        socket = assign(socket, :playing?, playing?)
        socket = if playing?, do: persist_progress(socket), else: socket
        {:noreply, socket}

      true ->
        {:noreply, socket}
    end
  end

  def handle_event("prev_sentence", _params, socket), do: {:noreply, move_sentence(socket, -1)}
  def handle_event("next_sentence", _params, socket), do: {:noreply, move_sentence(socket, 1)}

  def handle_event("step_words_across_chapters", params, socket) when is_map(params) do
    with true <- socket.assigns.settings.continuous_reading,
         %{} = chapter <- socket.assigns.chapter,
         false <- stale_chapter?(params["chapter_id"], chapter),
         delta when is_integer(delta) <- parse_integer(params["delta"]),
         true <- delta != 0,
         index when is_integer(index) and index >= 0 <- parse_integer(params["index"]) do
      {:noreply, step_words_across_chapters(socket, index, delta)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("step_lines_across_chapters", params, socket) when is_map(params) do
    with true <- socket.assigns.settings.continuous_reading,
         %{} = chapter <- socket.assigns.chapter,
         false <- stale_chapter?(params["chapter_id"], chapter),
         direction when direction in [-1, 1] <- parse_integer(params["direction"]) do
      {:noreply, step_lines_across_chapters(socket, direction)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("audio_ended", params, socket) do
    reported_id = params["chapter_id"] || params["chapter-id"]

    if stale_chapter?(reported_id, socket.assigns.chapter) do
      {:noreply, socket}
    else
      next_index = socket.assigns.chapter_index + 1

      if next_index < socket.assigns.chapter_count do
        {:noreply, switch_chapter(socket, next_index, true)}
      else
        last_index = max(length(socket.assigns.sentences) - 1, 0)

        socket =
          socket
          |> assign_sentence(last_index)
          |> assign(:playing?, false)
          |> assign_word_position(socket.assigns.word_count)
          |> persist_progress()

        {:noreply, socket}
      end
    end
  end

  def handle_event("sentence_changed", params, socket) do
    reported_id = params["chapter_id"] || params["chapter-id"]
    sentence_id = parse_integer(params["sentence_id"] || params["sentence-id"])
    word_index = parse_integer(params["word_index"])

    with false <- stale_chapter?(reported_id, socket.assigns.chapter),
         true <- is_integer(sentence_id),
         index when is_integer(index) <- sentence_index(socket.assigns.sentences, sentence_id) do
      sentence = Enum.at(socket.assigns.sentences, index)
      changed? = index != socket.assigns.sentence_index

      socket =
        if changed? do
          socket
          |> assign_sentence(index)
          |> persist_progress()
        else
          socket
        end

      socket =
        cond do
          is_integer(word_index) and
              Enum.any?(socket.assigns.word_timeline, &(&1.word_index == word_index)) ->
            assign_word_position(socket, word_index)

          changed? ->
            assign_word_for_sentence(socket, sentence)

          true ->
            socket
        end

      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("prev_chapter", _params, socket) do
    {:noreply, switch_chapter(socket, socket.assigns.chapter_index - 1, false)}
  end

  def handle_event("next_chapter", _params, socket) do
    {:noreply, switch_chapter(socket, socket.assigns.chapter_index + 1, false)}
  end

  def handle_event("select_chapter", %{"chapter-id" => chapter_id}, socket) do
    with id when is_integer(id) <- parse_integer(chapter_id),
         index when is_integer(index) <-
           Enum.find_index(socket.assigns.chapters, &(&1.id == id)) do
      {:noreply, switch_chapter(socket, index, false)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("select_chapter", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:word_definitions_updated, entry_ids}, socket) do
    updates =
      entry_ids
      |> Vocabulary.get_dictionary_entries()
      |> index_entry_updates()

    socket = assign_updated_entries(socket, updates)

    case socket.assigns[:word_sheet] do
      %{token_id: token_id} when is_integer(token_id) ->
        sheet_token =
          find_token(rendered_sentences(socket), token_id) ||
            find_any_token(socket.assigns.chapter_sections, token_id)

        case sheet_token do
          {sentence, token} ->
            {:noreply, assign(socket, :word_sheet, build_word_sheet(socket, sentence, token))}

          _ ->
            {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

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

  defp coerce_setting("auto_scroll", value) do
    case ReaderHelpers.parse_boolean(value) do
      true -> {:ok, {:auto_scroll, true}}
      false -> {:ok, {:auto_scroll, false}}
      nil -> :error
    end
  end

  defp coerce_setting("continuous_reading", value) do
    case ReaderHelpers.parse_boolean(value) do
      true -> {:ok, {:continuous_reading, true}}
      false -> {:ok, {:continuous_reading, false}}
      nil -> :error
    end
  end

  defp coerce_setting("repeat_sentence", value) do
    case ReaderHelpers.parse_boolean(value) do
      true -> {:ok, {:repeat_sentence, true}}
      false -> {:ok, {:repeat_sentence, false}}
      nil -> :error
    end
  end

  defp coerce_setting("playback_speed", value) do
    case ReaderHelpers.parse_speed(value) do
      nil -> :error
      speed -> {:ok, {:playback_speed, speed}}
    end
  end

  defp coerce_setting("shadow_pause_seconds", value) do
    case ReaderHelpers.parse_pause_seconds(value) do
      nil -> :error
      seconds -> {:ok, {:shadow_pause_seconds, seconds}}
    end
  end

  defp coerce_setting("repeat_pause_seconds", value) do
    case ReaderHelpers.parse_pause_seconds(value) do
      nil -> :error
      seconds -> {:ok, {:repeat_pause_seconds, seconds}}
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
        socket =
          socket
          |> assign(:settings, settings)
          |> assign_visible_dictionary_cards()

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
      |> maybe_clear_word_url()
    else
      socket
    end
  end

  defp switch_chapter(socket, index, playing?) do
    sections = socket.assigns.chapter_sections

    if index >= 0 and index < length(sections) do
      section = Enum.at(sections, index)

      socket
      |> assign(:chapter, section.chapter)
      |> assign(:chapter_index, index)
      |> assign(:chapter_count, length(sections))
      |> assign_chapter_data(section, playing?: playing?, sentence_index: 0)
      |> persist_progress()
      |> maybe_clear_word_url()
    else
      socket
    end
  end

  defp step_words_across_chapters(socket, index, delta) do
    sections = socket.assigns.chapter_sections

    with %{word_timeline: timeline} <- Enum.at(sections, socket.assigns.chapter_index),
         true <- timeline != [] do
      entries =
        sections
        |> Enum.with_index()
        |> Enum.filter(fn {section, _index} -> steppable_section?(section) end)
        |> Enum.flat_map(fn {section, section_index} ->
          Enum.map(section.word_timeline, fn word ->
            %{section: section, section_index: section_index, word: word}
          end)
        end)

      current_word_index = index |> max(0) |> min(length(timeline) - 1)

      current_global =
        Enum.find_index(entries, fn entry ->
          entry.section_index == socket.assigns.chapter_index and
            entry.word.word_index == current_word_index + 1
        end)

      if entries != [] and is_integer(current_global) do
        target_global = (current_global + delta) |> max(0) |> min(length(entries) - 1)
        target = Enum.at(entries, target_global)
        jump_to_section_word(socket, target.section, target.section_index, target.word)
      else
        socket
      end
    else
      _ -> socket
    end
  end

  defp jump_to_section_word(socket, section, section_index, word) do
    sentence_index = Enum.find_index(section.sentences, &(&1.id == word.sentence_id)) || 0

    jump_to_section_position(
      socket,
      section,
      section_index,
      sentence_index,
      word.start_ms,
      word.word_index
    )
  end

  defp jump_to_section_sentence(socket, section, section_index, sentence_index) do
    sentence = Enum.at(section.sentences, sentence_index)

    word_index =
      case sentence && Enum.find(section.word_timeline, &(&1.sentence_id == sentence.id)) do
        %{word_index: word_index} -> word_index
        _ -> initial_word_index(section.word_timeline)
      end

    jump_to_section_position(
      socket,
      section,
      section_index,
      sentence_index,
      (sentence && sentence.start_ms) || 0,
      word_index
    )
  end

  defp jump_to_section_position(
         socket,
         section,
         section_index,
         sentence_index,
         seek_ms,
         word_index
       ) do
    socket
    |> assign(:chapter, section.chapter)
    |> assign(:chapter_index, section_index)
    |> assign(:chapter_count, length(socket.assigns.chapter_sections))
    |> assign_chapter_data(section,
      playing?: socket.assigns.playing?,
      sentence_index: sentence_index
    )
    |> assign(:seek_ms, seek_ms)
    |> bump_seek_request()
    |> assign_sentence(sentence_index)
    |> assign_word_position(word_index)
    |> persist_progress()
    |> maybe_clear_word_url()
  end

  defp step_lines_across_chapters(socket, direction) do
    sections = socket.assigns.chapter_sections
    current_index = socket.assigns.chapter_index

    target =
      case direction do
        1 ->
          sections
          |> Enum.with_index()
          |> Enum.drop(current_index + 1)
          |> Enum.find(fn {section, _index} -> steppable_section?(section) end)

        -1 ->
          sections
          |> Enum.with_index()
          |> Enum.take(current_index)
          |> Enum.reverse()
          |> Enum.find(fn {section, _index} -> steppable_section?(section) end)
      end

    case target do
      {section, section_index} ->
        sentence_index =
          if direction > 0, do: 0, else: max(length(section.sentences) - 1, 0)

        jump_to_section_sentence(socket, section, section_index, sentence_index)

      nil ->
        socket
    end
  end

  defp steppable_section?(section), do: section.has_audio? and section.word_timeline != []

  defp steppable_words_before?(sections, chapter_index) do
    sections
    |> Enum.take(max(chapter_index, 0))
    |> Enum.any?(&steppable_section?/1)
  end

  defp steppable_words_after?(sections, chapter_index) do
    sections
    |> Enum.drop(chapter_index + 1)
    |> Enum.any?(&steppable_section?/1)
  end

  defp select_play_sentence(socket, sentence) do
    socket =
      if socket.assigns.settings.continuous_reading and
           sentence.chapter_id != socket.assigns.chapter.id do
        case Enum.find_index(socket.assigns.chapter_sections, &(&1.id == sentence.chapter_id)) do
          nil ->
            socket

          chapter_index ->
            section = Enum.at(socket.assigns.chapter_sections, chapter_index)
            sentence_index = Enum.find_index(section.sentences, &(&1.id == sentence.id)) || 0

            socket
            |> assign(:chapter, section.chapter)
            |> assign(:chapter_index, chapter_index)
            |> assign(:chapter_count, length(socket.assigns.chapter_sections))
            |> assign_chapter_data(section, playing?: false, sentence_index: sentence_index)
        end
      else
        case sentence_index(socket.assigns.sentences, sentence.id) do
          nil -> socket
          index -> assign_sentence(socket, index, %{word_sheet: nil})
        end
      end

    maybe_clear_word_url(socket)
  end

  defp assign_chapter_data(socket, data, opts) do
    playing? = Keyword.get(opts, :playing?, false)
    sentence_index = Keyword.get(opts, :sentence_index, 0)

    socket
    |> assign(:sentences, data.sentences)
    |> assign(:audio_url, data.audio_url)
    |> assign(:has_audio?, data.has_audio?)
    |> assign(:duration_ms, data.duration_ms)
    |> assign(:word_timeline, data.word_timeline)
    |> assign(:word_count, length(data.word_timeline))
    |> assign(:seek_ms, 0)
    |> assign(:playing?, playing? && data.has_audio?)
    |> assign(:word_sheet, nil)
    |> assign_sentence(sentence_index)
    |> assign_word_position(initial_word_index(data.word_timeline))
    |> assign_visible_dictionary_cards()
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

    Enum.reduce(extra, socket, fn {key, value}, socket -> assign(socket, key, value) end)
  end

  defp bump_seek_request(socket) do
    assign(socket, :seek_request, socket.assigns.seek_request + 1)
  end

  defp assign_word_for_sentence(socket, sentence) do
    case Enum.find(socket.assigns.word_timeline, &(&1.sentence_id == sentence.id)) do
      %{word_index: word_index} -> assign_word_position(socket, word_index)
      _ -> socket
    end
  end

  defp assign_word_position(socket, word_index) do
    timeline = socket.assigns.word_timeline
    count = length(timeline)
    index = if count == 0, do: 0, else: word_index |> max(1) |> min(count)

    surface =
      if index > 0 do
        case Enum.at(timeline, index - 1) do
          %{surface: surface} when is_binary(surface) and surface != "" -> surface
          _ -> "—"
        end
      else
        "—"
      end

    socket
    |> assign(:current_word_index, index)
    |> assign(:current_word_surface, surface)
  end

  defp initial_word_index([]), do: 0
  defp initial_word_index(_timeline), do: 1

  defp stale_chapter?(nil, _current), do: false
  defp stale_chapter?("", _current), do: false
  defp stale_chapter?(_reported, nil), do: true
  defp stale_chapter?(reported, current), do: to_string(current.id) != to_string(reported)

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

  defp build_chapter_sections(chapters) do
    chapters
    |> Enum.with_index()
    |> Enum.map(fn {chapter, index} ->
      chapter
      |> build_chapter_data()
      |> Map.merge(%{id: chapter.id, chapter: chapter, index: index})
    end)
  end

  defp visible_dictionary_cards(cards, settings, sentences, chapter_sections) do
    rendered =
      if settings.continuous_reading do
        Enum.flat_map(chapter_sections, & &1.sentences)
      else
        sentences
      end

    keys =
      rendered
      |> Enum.flat_map(& &1.tokens)
      |> Enum.map(&Map.get(&1, :card_key))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    Map.take(cards, keys)
  end

  defp assign_visible_dictionary_cards(socket) do
    cards = socket.assigns[:dictionary_cards] || %{}
    settings = socket.assigns[:settings] || %UserSettings{}
    sentences = socket.assigns[:sentences] || []
    sections = socket.assigns[:chapter_sections] || []

    assign(
      socket,
      :visible_dictionary_cards,
      visible_dictionary_cards(cards, settings, sentences, sections)
    )
  end

  defp ensure_dictionary_cards(socket) do
    if map_size(socket.assigns[:dictionary_cards] || %{}) == 0 do
      cards =
        build_dictionary_cards(
          socket.assigns.chapter_sections,
          socket.assigns.story.language_code
        )

      socket
      |> assign(:dictionary_cards, cards)
      |> assign_visible_dictionary_cards()
    else
      socket
    end
  end

  defp find_token_in_sections(sections, token_id) do
    sections
    |> Enum.with_index()
    |> Enum.find_value(fn {section, section_index} ->
      case find_token(section.sentences, token_id) do
        {sentence, token} -> {section, section_index, sentence, token}
        nil -> nil
      end
    end)
  end

  defp find_any_token(sections, token_id) do
    case find_token_in_sections(sections, token_id) do
      {_section, _section_index, sentence, token} -> {sentence, token}
      nil -> nil
    end
  end

  defp activate_section_for_token(socket, section, section_index, sentence) do
    sentence_index = Enum.find_index(section.sentences, &(&1.id == sentence.id)) || 0

    socket
    |> assign(:chapter, section.chapter)
    |> assign(:chapter_index, section_index)
    |> assign(:chapter_count, length(socket.assigns.chapter_sections))
    |> assign_chapter_data(section, playing?: false, sentence_index: sentence_index)
  end

  defp open_word_sheet(socket, id, sentence, token) do
    maybe_enqueue_definition_lookup(token)

    socket
    |> assign(:word_param, id)
    |> assign(:word_sheet, build_word_sheet(socket, sentence, token))
  end

  defp build_dictionary_cards(chapter_sections, language_code) do
    words =
      chapter_sections
      |> Enum.flat_map(& &1.sentences)
      |> Enum.flat_map(& &1.tokens)
      |> Enum.map(fn token ->
        %{
          surface: token.surface,
          pinyin: token.pinyin,
          definitions: token.definitions,
          hsk_level: token.hsk_level,
          entry_id: token.entry_id
        }
      end)

    WordBreakdown.build_cards(words, language_code)
  end

  defp build_chapter_data(nil) do
    %{
      sentences: [],
      audio_url: nil,
      has_audio?: false,
      duration_ms: 0,
      word_timeline: []
    }
  end

  defp build_chapter_data(chapter) do
    audio_url = resolve_audio_url(Map.get(chapter, :audio_url))
    sentences = Map.get(chapter, :sentences) || []

    raw_sentences =
      sentences
      |> Enum.with_index()
      |> Enum.map(fn {sentence, sentence_index} ->
        build_sentence_view(sentence, sentence_index)
      end)

    timeline =
      raw_sentences
      |> Enum.flat_map(fn sentence_view ->
        sentence_view.tokens
        |> Enum.filter(& &1.timed?)
        |> Enum.map(fn token ->
          %{
            sentence_id: sentence_view.id,
            token_id: token.id,
            sentence_index: sentence_view.sentence_index,
            token_index: token.position || 0,
            start_ms: token.start_ms,
            end_ms: token.end_ms,
            surface: token.surface
          }
        end)
      end)
      |> Enum.sort_by(fn word ->
        {word.start_ms, word.sentence_index, word.token_index}
      end)
      |> Enum.with_index(1)
      |> Enum.map(fn {word, word_index} -> Map.put(word, :word_index, word_index) end)

    word_index_by_token = Map.new(timeline, fn word -> {word.token_id, word.word_index} end)

    sentence_views =
      Enum.map(raw_sentences, fn sentence_view ->
        tokens =
          Enum.map(sentence_view.tokens, fn token ->
            Map.put(token, :word_index, Map.get(word_index_by_token, token.id))
          end)

        segments = ReaderHelpers.build_segments(sentence_view.zh_text, tokens)

        sentence_view
        |> Map.put(:tokens, tokens)
        |> Map.put(:segments, segments)
        |> Map.put(:has_tokens?, tokens != [])
      end)

    %{
      sentences: sentence_views,
      audio_url: audio_url,
      has_audio?: not is_nil(audio_url),
      duration_ms: chapter_duration_ms(chapter, sentence_views),
      word_timeline: timeline
    }
  end

  defp build_sentence_view(sentence, sentence_index) do
    raw_tokens = sentence.tokens || []
    sentence_start_ms = sentence.audio_start_ms || 0
    max_token_end_ms = raw_tokens |> Enum.map(&(&1.end_ms || 0)) |> Enum.max(fn -> 0 end)
    sentence_end_ms = sentence.audio_end_ms || sentence_start_ms + max_token_end_ms

    pause_segments =
      ReaderHelpers.sentence_pause_segments(
        sentence.zh_text,
        raw_tokens,
        sentence_start_ms,
        sentence_end_ms
      )

    pause_points = Enum.map(pause_segments, & &1.end_ms)

    token_views = Enum.map(raw_tokens, &token_view(&1, sentence, sentence_start_ms))

    %{
      id: sentence.id,
      chapter_id: sentence.chapter_id,
      position: sentence.position,
      sentence_index: sentence_index,
      speaker: sentence.speaker || "narrator",
      zh_text: sentence.zh_text,
      pinyin: sentence.pinyin,
      en_text: sentence.en_text,
      tokens: token_views,
      segments: [],
      has_tokens?: token_views != [],
      start_ms: sentence_start_ms,
      end_ms: sentence_end_ms,
      pause_points: pause_points,
      pause_segments: pause_segments
    }
  end

  defp token_view(token, sentence, sentence_start_ms) do
    entry = token.dictionary_entry
    pinyin = ReaderHelpers.token_pinyin(token)
    timed? = is_integer(token.start_ms) or is_integer(token.end_ms)

    {start_ms, end_ms} =
      if timed? do
        start_rel = token.start_ms || 0

        end_rel =
          case token.end_ms do
            end_ms when is_integer(end_ms) and end_ms >= start_rel ->
              end_ms

            _ ->
              start_rel + token_fallback_duration(token)
          end

        {sentence_start_ms + start_rel, sentence_start_ms + end_rel}
      else
        {nil, nil}
      end

    %{
      id: token.id,
      position: token.position,
      sentence_id: sentence.id,
      surface: token.surface,
      pinyin: pinyin,
      tone: ReaderHelpers.tone_of(pinyin),
      hsk_level: token.hsk_level || (entry && entry.hsk_level),
      char_start: token.char_start,
      char_end: token.char_end,
      start_ms: start_ms,
      end_ms: end_ms,
      timed?: timed?,
      word_index: nil,
      entry_id: entry && entry.id,
      card_key: WordBreakdown.card_key(entry && entry.id, token.surface, pinyin),
      definitions: ReaderHelpers.normalize_definitions(entry && entry.definitions)
    }
  end

  defp token_fallback_duration(token) do
    grapheme_count =
      token.surface
      |> to_string()
      |> String.graphemes()
      |> length()

    max(grapheme_count, 1) * 200
  end

  defp chapter_duration_ms(chapter, sentence_views) do
    chapter_duration = Map.get(chapter, :audio_duration_ms)

    if is_integer(chapter_duration) and chapter_duration > 0 do
      chapter_duration
    else
      sentence_views
      |> Enum.map(&(&1.end_ms || 0))
      |> Enum.max(fn -> 0 end)
    end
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

  defp rendered_sentences(socket) do
    if socket.assigns.settings.continuous_reading do
      Enum.flat_map(socket.assigns.chapter_sections, & &1.sentences)
    else
      socket.assigns.sentences
    end
  end

  defp find_rendered_sentence(socket, sentence_id) do
    Enum.find(rendered_sentences(socket), &(&1.id == sentence_id))
  end

  defp find_token(sentences, token_id) do
    Enum.find_value(sentences, fn sentence ->
      case Enum.find(sentence.tokens, fn token -> token.id == token_id end) do
        nil -> nil
        token -> {sentence, token}
      end
    end)
  end

  defp build_word_sheet(socket, sentence, token) do
    card = Map.get(socket.assigns[:dictionary_cards] || %{}, token.card_key)
    status = Map.get(socket.assigns.word_statuses, token.entry_id, "new")

    %{
      token_id: token.id,
      sentence_id: sentence.id,
      surface: token.surface,
      pinyin: non_blank_or(token.pinyin, (card && card.pinyin) || ""),
      hsk_level: token.hsk_level || (card && card.hsk_level),
      definitions: (card && card.definitions) || token.definitions,
      entry_id: token.entry_id,
      status: status,
      traditional: card && card.traditional,
      chars: (card && card.chars) || []
    }
  end

  defp maybe_enqueue_definition_lookup(token) do
    if is_integer(token.entry_id) and token.definitions == [] do
      _ = WordLookup.enqueue_if_missing(token.entry_id)
    end
  end

  defp reader_path(socket, opts \\ []) do
    prefix = route_prefix(socket.assigns[:current_path])
    base = prefix <> "/stories/#{socket.assigns.story.id}"

    case Keyword.get(opts, :word) do
      id when is_integer(id) -> base <> "?word=#{id}"
      _ -> base
    end
  end

  defp maybe_clear_word_url(socket) do
    if is_integer(socket.assigns[:word_param]) do
      push_patch(socket, to: reader_path(socket))
    else
      socket
    end
  end

  defp index_entry_updates(entries) do
    Map.new(entries, fn entry ->
      {entry.id,
       %{
         definitions: ReaderHelpers.normalize_definitions(entry.definitions),
         pinyin: entry.pinyin,
         hsk_level: entry.hsk_level
       }}
    end)
  end

  defp assign_updated_entries(socket, updates) when map_size(updates) == 0, do: socket

  defp assign_updated_entries(socket, updates) do
    relevant_ids =
      socket.assigns.chapter_sections
      |> Enum.flat_map(fn section ->
        Enum.flat_map(section.sentences, fn sentence ->
          Enum.map(sentence.tokens, & &1.entry_id)
        end)
      end)
      |> MapSet.new()
      |> MapSet.union(card_dependency_ids(socket.assigns[:dictionary_cards] || %{}))

    relevant? = Enum.any?(Map.keys(updates), &MapSet.member?(relevant_ids, &1))

    if relevant? do
      do_assign_updated_entries(socket, updates)
    else
      socket
    end
  end

  defp card_dependency_ids(cards) do
    Enum.reduce(cards, MapSet.new(), fn {_key, card}, acc ->
      acc =
        acc
        |> put_entry_id(Map.get(card, :entry_id))
        |> put_entry_ids(Map.get(card, :dependency_ids, []))

      Enum.reduce(Map.get(card, :chars, []), acc, fn char, acc ->
        acc =
          acc
          |> put_entry_id(Map.get(char, :entry_id))
          |> put_entry_ids(Map.get(char, :dependency_ids, []))

        Enum.reduce(Map.get(char, :components, []), acc, fn component, acc ->
          acc
          |> put_entry_id(Map.get(component, :entry_id))
          |> put_entry_ids(Map.get(component, :dependency_ids, []))
        end)
      end)
    end)
  end

  defp put_entry_id(set, id) when is_integer(id), do: MapSet.put(set, id)
  defp put_entry_id(set, _id), do: set

  defp put_entry_ids(set, ids) when is_list(ids) do
    Enum.reduce(ids, set, fn id, acc -> put_entry_id(acc, id) end)
  end

  defp put_entry_ids(set, _ids), do: set

  defp do_assign_updated_entries(socket, updates) do
    update_sentences = fn sentences ->
      Enum.map(sentences, fn sentence ->
        if Enum.any?(sentence.tokens, &Map.has_key?(updates, &1.entry_id)) do
          tokens = Enum.map(sentence.tokens, &update_token(&1, updates))
          segments = ReaderHelpers.build_segments(sentence.zh_text, tokens)
          %{sentence | tokens: tokens, segments: segments}
        else
          sentence
        end
      end)
    end

    chapter_sections =
      Enum.map(socket.assigns.chapter_sections, fn section ->
        %{section | sentences: update_sentences.(section.sentences)}
      end)

    sentences = update_sentences.(socket.assigns.sentences)

    current_sentence =
      case socket.assigns[:current_sentence] do
        %{id: id} -> Enum.find(sentences, &(&1.id == id)) || socket.assigns.current_sentence
        _ -> nil
      end

    dictionary_cards =
      if socket.assigns.terms_accepted? do
        build_dictionary_cards(chapter_sections, socket.assigns.story.language_code)
      else
        %{}
      end

    socket
    |> assign(:chapter_sections, chapter_sections)
    |> assign(:sentences, sentences)
    |> assign(:current_sentence, current_sentence)
    |> assign(:dictionary_cards, dictionary_cards)
    |> assign_visible_dictionary_cards()
  end

  defp update_token(token, updates) do
    case Map.get(updates, token.entry_id) do
      nil ->
        token

      update ->
        pinyin = non_blank_or(token.pinyin, update.pinyin)

        %{
          token
          | definitions: update.definitions,
            pinyin: pinyin,
            tone: ReaderHelpers.tone_of(pinyin),
            hsk_level: update.hsk_level || token.hsk_level,
            card_key: WordBreakdown.card_key(token.entry_id, token.surface, pinyin)
        }
    end
  end

  defp non_blank_or(value, fallback) when is_binary(value) do
    case String.trim(value) do
      "" -> fallback
      trimmed -> trimmed
    end
  end

  defp non_blank_or(_value, fallback), do: fallback

  defp maybe_enqueue_word_audio(entry_id) do
    case Vocabulary.get_dictionary_entry(entry_id) do
      %{audio_url: url} when is_binary(url) and url != "" -> :ok
      %{} -> GenerateWordAudioWorker.enqueue(entry_id)
      _ -> :ok
    end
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
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:library}
      hide_nav
      hide_footer
      main_class="mx-auto w-full max-w-2xl flex-1 px-3 pb-44 pt-2 sm:px-5"
    >
      <div
        id="reader-page"
        phx-hook="HoverDictionary"
        class="flex min-h-[60dvh] flex-col gap-2"
        data-pinyin-mode={if @language_features[:reading_aid], do: @settings.pinyin_mode, else: "off"}
        data-show-english={to_string(@settings.show_english)}
        data-tone-colors={to_string(@settings.tone_colors)}
        data-font-size={@settings.font_size}
        data-playback-speed={@settings.playback_speed}
        data-auto-scroll={to_string(@settings.auto_scroll)}
        data-continuous-reading={to_string(@settings.continuous_reading)}
        data-shadow-reading={to_string(@settings.shadow_reading)}
        data-shadow-pause-seconds={@settings.shadow_pause_seconds}
        data-repeat-sentence={to_string(@settings.repeat_sentence)}
        data-repeat-pause-seconds={@settings.repeat_pause_seconds}
        data-chapter-id={@chapter && @chapter.id}
        data-sentence-id={@current_sentence && @current_sentence.id}
      >
        <ReaderComponents.reader_top_bar
          language={@language}
          chapter_index={@chapter_index}
          chapter_count={@chapter_count}
          show_chapter_nav={not @settings.continuous_reading}
        />

        <div :if={@terms_accepted? && @custom_story?} class="flex justify-end px-1">
          <button
            type="button"
            id="reader-upvote-button"
            phx-click="toggle_upvote"
            aria-pressed={to_string(@upvoted?)}
            aria-label={gettext("Upvote story")}
            class={[
              "inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border px-3.5 py-2 text-xs font-semibold transition-all duration-150 active:scale-95",
              if(@upvoted?,
                do: "border-primary/40 bg-primary/15 text-primary",
                else:
                  "border-base-300/70 bg-base-200/60 text-base-content/65 hover:border-primary/35 hover:text-primary"
              )
            ]}
          >
            <.icon
              name={if(@upvoted?, do: "hero-arrow-up-solid", else: "hero-arrow-up")}
              class="size-4"
            />
            <span id="reader-upvote-count" class="tabular-nums">{@upvotes_count}</span>
          </button>
        </div>

        <%= if @terms_accepted? do %>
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
                  navigate={language_path(@language, "/")}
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
              <%= if @settings.continuous_reading do %>
                <%= if Enum.all?(@chapter_sections, &(&1.sentences == [])) do %>
                  <div
                    id="reader-content"
                    class="rounded-2xl border border-base-300/60 bg-base-100/40 px-3 py-1.5 sm:px-4"
                  >
                    <div id="reader-empty-chapter-body" class="py-8 text-center">
                      <p class="text-sm text-base-content/60">
                        {gettext("This chapter has no sentences yet.")}
                      </p>
                    </div>
                  </div>
                <% else %>
                  <div id="reader-content" class="space-y-4">
                    <section
                      :for={section <- @chapter_sections}
                      id={"reader-chapter-#{section.id}"}
                      data-chapter-id={section.id}
                      class="space-y-1.5"
                    >
                      <header class="flex items-center gap-1.5 px-1">
                        <h2
                          id={"reader-chapter-title-#{section.id}"}
                          class="truncate font-cjk text-sm font-semibold text-base-content/85"
                        >
                          {chapter_title(section.chapter, section.index)}
                        </h2>
                        <span
                          :if={section.chapter.title_en not in [nil, ""]}
                          class="truncate text-xs text-base-content/45"
                        >
                          {section.chapter.title_en}
                        </span>
                      </header>

                      <div class="rounded-2xl border border-base-300/60 bg-base-100/40 px-3 py-1.5 sm:px-4">
                        <%= if section.sentences == [] do %>
                          <div class="py-8 text-center">
                            <p class="text-sm text-base-content/60">
                              {gettext("This chapter has no sentences yet.")}
                            </p>
                          </div>
                        <% else %>
                          <ReaderComponents.sentence_list
                            id={"reader-sentences-#{section.id}"}
                            sentences={section.sentences}
                            current_sentence_id={@current_sentence && @current_sentence.id}
                            settings={@settings}
                            word_statuses={@word_statuses}
                            language={@language}
                            language_features={@language_features}
                          />
                        <% end %>
                      </div>
                    </section>
                  </div>
                <% end %>
              <% else %>
                <ReaderComponents.chapter_tabs
                  chapters={@chapters}
                  chapter_index={@chapter_index}
                  chapter_count={@chapter_count}
                />

                <div class="flex items-center gap-1.5 px-1">
                  <h2
                    id="reader-chapter-title"
                    class="truncate font-cjk text-sm font-semibold text-base-content/85"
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
                  phx-hook=".ChapterSwipe"
                  class="touch-pan-y rounded-2xl border border-base-300/60 bg-base-100/40 px-3 py-1.5 sm:px-4"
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
                      language={@language}
                      language_features={@language_features}
                    />
                  <% end %>
                </div>
              <% end %>
          <% end %>
        <% else %>
          <section
            id="reader-terms-gate"
            class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/10 via-base-200/60 to-base-200/40 p-4 shadow-sm sm:p-5"
          >
            <div class="flex items-start gap-3">
              <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/15 text-primary">
                <.icon name="hero-document-text" class="size-5" />
              </span>
              <div class="min-w-0 space-y-1">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                  {gettext("Community story")}
                </p>
                <h1 class="text-lg font-semibold tracking-tight">
                  {gettext("Agree to the Terms of Service to read and listen")}
                </h1>
                <p class="text-sm leading-relaxed text-base-content/70">
                  {gettext(
                    "This is an AI-generated community story. Please review and accept the custom-story Terms of Service before reading or listening."
                  )}
                </p>
              </div>
            </div>

            <.form
              :if={@signed_in?}
              for={%{}}
              id="reader-terms-form"
              phx-submit="accept_terms"
              class="mt-4 space-y-3 border-t border-base-300/60 pt-4"
            >
              <label class="flex cursor-pointer items-start gap-2.5 text-sm leading-relaxed text-base-content/80">
                <input
                  type="checkbox"
                  id="reader-terms-checkbox"
                  name="terms_accepted"
                  value="true"
                  required
                  class="mt-0.5 size-4 shrink-0 accent-primary"
                />
                <span>
                  {gettext("I have read and agree to the")}
                  <.link
                    id="reader-terms-link"
                    href={~p"/terms#custom-stories"}
                    target="_blank"
                    rel="noopener"
                    class="font-semibold text-primary underline underline-offset-2 hover:text-primary/80"
                  >
                    {gettext("Terms of Service, including the custom and community-generated story terms")}
                  </.link>.
                </span>
              </label>

              <button
                type="submit"
                id="reader-terms-accept"
                class="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-primary px-4 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95 sm:w-auto"
              >
                <.icon name="hero-check" class="size-4" />
                {gettext("Agree and continue")}
              </button>
            </.form>

            <.form
              :if={!@signed_in?}
              for={%{}}
              id="reader-terms-form"
              action={~p"/terms/accept"}
              method="post"
              class="mt-4 space-y-3 border-t border-base-300/60 pt-4"
            >
              <input type="hidden" name="return_to" value={@terms_return_to} />

              <label class="flex cursor-pointer items-start gap-2.5 text-sm leading-relaxed text-base-content/80">
                <input
                  type="checkbox"
                  id="reader-terms-checkbox"
                  name="terms_accepted"
                  value="true"
                  required
                  class="mt-0.5 size-4 shrink-0 accent-primary"
                />
                <span>
                  {gettext("I have read and agree to the")}
                  <.link
                    id="reader-terms-link"
                    href={~p"/terms#custom-stories"}
                    target="_blank"
                    rel="noopener"
                    class="font-semibold text-primary underline underline-offset-2 hover:text-primary/80"
                  >
                    {gettext("Terms of Service, including the custom and community-generated story terms")}
                  </.link>.
                </span>
              </label>

              <button
                type="submit"
                id="reader-terms-accept"
                class="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-primary px-4 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95 sm:w-auto"
              >
                <.icon name="hero-check" class="size-4" />
                {gettext("Agree and continue")}
              </button>
            </.form>
          </section>
        <% end %>

        <ReaderComponents.dictionary_card_store
          :if={@terms_accepted?}
          cards={@visible_dictionary_cards}
          word_statuses={@word_statuses}
          language={@language}
          language_features={@language_features}
        />
      </div>

      <ReaderComponents.audio_player
        :if={
          @terms_accepted? && @chapter &&
            (@sentences != [] or
               (@settings.continuous_reading && Enum.any?(@chapter_sections, &(&1.sentences != []))))
        }
        audio_url={@audio_url}
        has_audio?={@has_audio?}
        playing?={@playing?}
        chapter_id={@chapter.id}
        chapter_index={@chapter_index}
        chapter_count={@chapter_count}
        word_count={@word_count}
        current_word_index={@current_word_index}
        current_word_surface={@current_word_surface}
        seek_ms={@seek_ms}
        seek_request={@seek_request}
        duration_ms={@duration_ms}
        can_step_prev?={
          @settings.continuous_reading &&
            steppable_words_before?(@chapter_sections, @chapter_index)
        }
        can_step_next?={
          @settings.continuous_reading &&
            steppable_words_after?(@chapter_sections, @chapter_index)
        }
        settings={@settings}
      />

      <ReaderComponents.word_sheet
        :if={@word_sheet}
        language={@language}
        language_features={@language_features}
        word_sheet={@word_sheet}
        signed_in?={@signed_in?}
      />

      <ReaderComponents.settings_sheet
        :if={@settings_open?}
        language={@language}
        language_features={@language_features}
        settings={@settings}
        signed_in?={@signed_in?}
        shadow_pause_custom?={@shadow_pause_custom?}
        repeat_pause_custom?={@repeat_pause_custom?}
      />

      <script :type={Phoenix.LiveView.ColocatedHook} name=".ChapterSwipe">
        export default {
          mounted() {
            this.startX = null;
            this.startY = null;
            this.startId = null;
            this.tracking = false;
            this.lastSwipeAt = 0;

            this.recordStart = (x, y, id) => {
              this.startX = x;
              this.startY = y;
              this.startId = id;
              this.tracking = true;
            };

            this.finish = (x, y, id) => {
              if (!this.tracking) return;
              if (id !== null && this.startId !== null && id !== this.startId) return;

              this.tracking = false;
              const dx = x - (this.startX || 0);
              const dy = y - (this.startY || 0);
              this.startX = null;
              this.startY = null;
              this.startId = null;

              if (Math.abs(dx) < 60 || Math.abs(dx) <= 1.5 * Math.abs(dy)) return;

              const now = Date.now();
              if (now - this.lastSwipeAt < 400) return;
              this.lastSwipeAt = now;

              if (dx < 0) {
                this.pushEvent("next_chapter", {});
              } else {
                this.pushEvent("prev_chapter", {});
              }
            };

            this.cancel = () => {
              this.tracking = false;
              this.startX = null;
              this.startY = null;
              this.startId = null;
            };

            this.onPointerDown = (e) => {
              if (e.pointerType === "mouse" && e.button !== 0) return;
              this.recordStart(e.clientX, e.clientY, e.pointerId);
            };

            this.onPointerUp = (e) => {
              this.finish(e.clientX, e.clientY, e.pointerId);
            };

            this.onTouchStart = (e) => {
              const touch = e.changedTouches && e.changedTouches[0];
              if (!touch) return;
              this.recordStart(touch.clientX, touch.clientY, touch.identifier);
            };

            this.onTouchEnd = (e) => {
              const touch = e.changedTouches && e.changedTouches[0];
              if (!touch) return;
              this.finish(touch.clientX, touch.clientY, touch.identifier);
            };

            if ("ontouchstart" in window) {
              this.el.addEventListener("touchstart", this.onTouchStart, {passive: true});
              this.el.addEventListener("touchend", this.onTouchEnd, {passive: true});
              this.el.addEventListener("touchcancel", this.cancel, {passive: true});
            } else {
              this.el.addEventListener("pointerdown", this.onPointerDown);
              this.el.addEventListener("pointerup", this.onPointerUp);
              this.el.addEventListener("pointercancel", this.cancel);
            }
          },

          destroyed() {
            if ("ontouchstart" in window) {
              this.el.removeEventListener("touchstart", this.onTouchStart);
              this.el.removeEventListener("touchend", this.onTouchEnd);
              this.el.removeEventListener("touchcancel", this.cancel);
            } else {
              this.el.removeEventListener("pointerdown", this.onPointerDown);
              this.el.removeEventListener("pointerup", this.onPointerUp);
              this.el.removeEventListener("pointercancel", this.cancel);
            }
          }
        };
      </script>
    </Layouts.app>
    """
  end

  defp chapter_title(%{title_zh: title_zh}, _index) when is_binary(title_zh) and title_zh != "",
    do: title_zh

  defp chapter_title(_chapter, index), do: "Chapter #{index + 1}"
end
