defmodule LanguageAppWeb.PracticeLive do
  @moduledoc """
  Word and sentence pronunciation practice (`/practice`), authenticated.

  The mobile screen is intentionally compact so the current item, recording
  control, tone chart, and compact result summary fit in one viewport without
  scrolling. Set selection (words/sentences, HSK level, item picker) and
  microphone setup live on `/practice/setup`.

  Item selection, attempt result, and expanded detail state are URL driven
  (`mode`, `level`, `id`, `attempt`, `details`) and restored through
  `handle_params/3`, so reloading or reconnecting restores the exact screen.

  The external `.PitchRecorder` hook (`#practice-recorder`) uploads recordings
  to `POST /practice/assess`; when it pushes `assessment_ready` the attempt is
  rebuilt with `Practice.result_for_attempt/1`, rendered with
  `PracticeComponents.result/1`, and its chart payload is pushed to
  `.PitchChart` with `"pitch_chart"`.
  """

  use LanguageAppWeb, :live_view

  import LanguageAppWeb.PracticeComponents

  alias LanguageApp.Library.Sentence
  alias LanguageApp.Practice
  alias LanguageApp.Practice.Attempt
  alias LanguageApp.Settings
  alias LanguageAppWeb.ReaderHelpers

  @levels 1..9
  @url_param_keys ~w(mode level id attempt details)

  @impl true
  def mount(_params, _session, %{assigns: %{language_features: %{assessment: false}}} = socket) do
    {:ok,
     socket
     |> put_flash(
       :error,
       gettext("Pronunciation practice is not available for this language yet.")
     )
     |> redirect(to: language_home_path(socket.assigns.language))}
  end

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    settings = Settings.get_user_settings(user.id)

    socket =
      socket
      |> assign(:page_title, "Practice")
      |> assign(:noindex, true)
      |> assign(:settings, settings)
      |> assign(:levels, Enum.to_list(@levels))
      |> assign(:assessment_enabled?, Practice.assessment_enabled?())
      |> assign(:mode, "words")
      |> assign(:level, 1)
      |> assign(:details_open?, false)
      |> assign(:attempt_id, nil)
      |> assign(:items, [])
      |> assign(:current_item, nil)
      |> assign(:current_index, 0)
      |> assign(:item_count, 0)
      |> assign(:has_prev?, false)
      |> assign(:has_next?, false)
      |> assign(:model_audio_url, nil)
      |> assign(:word_audio_status, :unavailable)
      |> assign(:result, nil)
      |> assign(:status, :idle)
      |> assign(:chart_payload, nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    user = socket.assigns.current_user
    mode = parse_mode(params["mode"])
    level = parse_level(params["level"]) || 1
    items = load_items(mode, level)
    index = resolve_index(items, parse_int(params["id"]))
    current_item = if is_integer(index), do: Enum.at(items, index), else: nil
    valid_attempt = load_matching_attempt(user.id, params["attempt"], mode, current_item)
    details_open? = params["details"] == "true" and not is_nil(valid_attempt)

    expected =
      %{"mode" => mode, "level" => to_string(level)}
      |> maybe_put("id", current_item && to_string(current_item.id))
      |> maybe_put("attempt", valid_attempt && to_string(valid_attempt.id))
      |> maybe_put("details", if(details_open?, do: "true"))

    previous_item_id = current_item_id(socket.assigns[:current_item])
    previous_attempt_id = socket.assigns[:attempt_id]

    item_changed? =
      socket.assigns[:mode] != mode or socket.assigns[:level] != level or
        previous_item_id != current_item_id(current_item)

    new_attempt_id = valid_attempt && valid_attempt.id
    attempt_changed? = previous_attempt_id != new_attempt_id

    socket =
      socket
      |> assign(:mode, mode)
      |> assign(:level, level)
      |> assign(:items, items)
      |> assign(:current_item, current_item)
      |> assign(:current_index, index || 0)
      |> assign(:item_count, length(items))
      |> assign(:has_prev?, is_integer(index) and index > 0)
      |> assign(:has_next?, is_integer(index) and index < length(items) - 1)
      |> assign(:details_open?, details_open?)

    socket =
      cond do
        item_changed? ->
          url = model_audio_url(current_item, mode)
          status = word_audio_status(current_item, url, mode)

          socket
          |> assign(:model_audio_url, url)
          |> assign(:word_audio_status, status)
          |> assign_result_for_attempt(valid_attempt)
          |> maybe_start_word_audio(current_item, mode, status)

        attempt_changed? ->
          assign_result_for_attempt(socket, valid_attempt)

        true ->
          socket
      end

    if canonical_params_match?(params, expected) or not connected?(socket) do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to:
           practice_path(mode, level, current_item_id(current_item),
             attempt: new_attempt_id,
             details: details_open?
           ),
         replace: true
       )}
    end
  end

  @impl true
  def handle_event("select_mode", %{"mode" => mode}, socket)
      when mode in ["words", "sentences"] do
    {:noreply, push_patch(socket, to: practice_path(mode, socket.assigns.level, nil))}
  end

  def handle_event("select_mode", _params, socket), do: {:noreply, socket}

  def handle_event("select_level", %{"level" => level}, socket) do
    case parse_level(level) do
      nil ->
        {:noreply, socket}

      parsed ->
        {:noreply, push_patch(socket, to: practice_path(socket.assigns.mode, parsed, nil))}
    end
  end

  def handle_event("select_level", _params, socket), do: {:noreply, socket}

  def handle_event("select_item", %{"id" => id}, socket) do
    case parse_int(id) do
      nil ->
        {:noreply, socket}

      item_id ->
        if Enum.any?(socket.assigns.items, &(&1.id == item_id)) do
          {:noreply,
           push_patch(socket,
             to: practice_path(socket.assigns.mode, socket.assigns.level, item_id)
           )}
        else
          {:noreply, socket}
        end
    end
  end

  def handle_event("select_item", _params, socket), do: {:noreply, socket}

  def handle_event("prev_item", _params, socket) do
    move_item(socket, -1)
  end

  def handle_event("next_item", _params, socket) do
    move_item(socket, 1)
  end

  def handle_event("toggle_details", _params, socket) do
    if is_nil(socket.assigns.attempt_id) do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to:
           practice_path(
             socket.assigns.mode,
             socket.assigns.level,
             current_item_id(socket.assigns.current_item),
             attempt: socket.assigns.attempt_id,
             details: !socket.assigns.details_open?
           )
       )}
    end
  end

  def handle_event("assessment_ready", %{"attempt_id" => attempt_id}, socket) do
    user = socket.assigns.current_user

    with id when is_integer(id) <- parse_int(attempt_id),
         %Attempt{} = attempt <- Practice.get_attempt(user.id, id),
         true <- attempt_matches_item?(attempt, socket.assigns.mode, socket.assigns.current_item) do
      result =
        Practice.result_for_attempt(attempt,
          tone_colors: socket.assigns.settings.tone_colors == true
        )

      chart_payload = chart_payload_for(result, attempt)

      socket =
        socket
        |> assign(:result, result)
        |> assign(:status, :done)
        |> assign(:attempt_id, attempt.id)
        |> assign(:chart_payload, chart_payload)
        |> assign(:details_open?, false)
        |> push_event("pitch_chart", chart_payload)

      {:noreply,
       push_patch(socket,
         to:
           practice_path(
             socket.assigns.mode,
             socket.assigns.level,
             current_item_id(socket.assigns.current_item),
             attempt: attempt.id
           )
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("assessment_ready", _params, socket), do: {:noreply, socket}

  def handle_event("retry", _params, socket), do: clear_attempt(socket)

  def handle_event("clear_recording", _params, socket), do: clear_attempt(socket)

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp clear_attempt(socket) do
    empty_chart = %{duration_ms: 0, spans: []}

    {:noreply,
     socket
     |> assign(:result, nil)
     |> assign(:status, :idle)
     |> assign(:chart_payload, nil)
     |> assign(:attempt_id, nil)
     |> assign(:details_open?, false)
     |> push_event("pitch_chart", empty_chart)
     |> push_patch(
       to:
         practice_path(
           socket.assigns.mode,
           socket.assigns.level,
           current_item_id(socket.assigns.current_item)
         )
     )}
  end

  ## Data loading

  defp move_item(socket, delta) do
    items = socket.assigns.items
    index = socket.assigns.current_index
    target = index + delta

    with true <- target >= 0,
         %{} = item <- Enum.at(items, target) do
      {:noreply,
       push_patch(socket,
         to: practice_path(socket.assigns.mode, socket.assigns.level, item.id)
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  defp load_items("words", level), do: Practice.list_practice_words(level)
  defp load_items("sentences", level), do: Practice.list_practice_sentences(level)
  defp load_items(_, _level), do: []

  defp resolve_index([], _id), do: nil

  defp resolve_index(items, id) when is_integer(id) do
    case Enum.find_index(items, &(&1.id == id)) do
      nil -> 0
      index -> index
    end
  end

  defp resolve_index(_items, _id), do: 0

  defp assign_result_for_attempt(socket, nil) do
    socket
    |> assign(:result, nil)
    |> assign(:status, :idle)
    |> assign(:chart_payload, nil)
    |> assign(:attempt_id, nil)
    |> push_event("pitch_chart", %{duration_ms: 0, spans: []})
  end

  defp assign_result_for_attempt(socket, %Attempt{} = attempt) do
    result =
      Practice.result_for_attempt(attempt,
        tone_colors: socket.assigns.settings.tone_colors == true
      )

    chart_payload = chart_payload_for(result, attempt)

    socket
    |> assign(:result, result)
    |> assign(:status, :done)
    |> assign(:chart_payload, chart_payload)
    |> assign(:attempt_id, attempt.id)
    |> push_event("pitch_chart", chart_payload)
  end

  defp chart_payload_for(result, attempt) do
    (Map.get(result, :chart) || %{})
    |> Map.put(:attempt_id, attempt.id)
  end

  defp load_matching_attempt(_user_id, nil, _mode, _current_item), do: nil

  defp load_matching_attempt(user_id, attempt_param, mode, current_item) do
    with id when is_integer(id) <- parse_int(attempt_param),
         %Attempt{} = attempt <- Practice.get_attempt(user_id, id),
         true <- attempt_matches_item?(attempt, mode, current_item) do
      attempt
    else
      _ -> nil
    end
  end

  defp attempt_matches_item?(%Attempt{kind: "word", dictionary_entry_id: id}, "words", %{id: id}),
    do: true

  defp attempt_matches_item?(%Attempt{kind: "sentence", sentence_id: id}, "sentences", %{id: id}),
    do: true

  defp attempt_matches_item?(_attempt, _mode, _item), do: false

  defp word_audio_status(nil, _url, _mode), do: :unavailable

  defp word_audio_status(_item, url, _mode) when is_binary(url) and url != "", do: :ready

  defp word_audio_status(_item, _url, "words") do
    if Practice.word_audio_auto_enabled?(), do: :loading, else: :unavailable
  end

  defp word_audio_status(_item, _url, _mode), do: :unavailable

  defp maybe_start_word_audio(socket, %{} = item, "words", :loading) do
    if connected?(socket) do
      start_async(socket, :word_audio, fn ->
        {item.id, Practice.ensure_word_audio(item)}
      end)
    else
      assign(socket, :word_audio_status, :unavailable)
    end
  end

  defp maybe_start_word_audio(socket, _current_item, _mode, _status), do: socket

  defp model_audio_url(nil, _mode), do: nil

  defp model_audio_url(item, "words") do
    try do
      Practice.resolve_item_audio("word", item)
    rescue
      _ -> nil
    end
  end

  defp model_audio_url(%Sentence{} = sentence, "sentences") do
    try do
      Practice.resolve_item_audio("sentence", sentence)
    rescue
      _ -> nil
    end
  end

  defp model_audio_url(_item, _mode), do: nil

  ## Helpers

  defp parse_mode("sentences"), do: "sentences"
  defp parse_mode(_), do: "words"

  defp parse_level(level) when is_integer(level) and level in @levels, do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {parsed, ""} when parsed in @levels -> parsed
      _ -> nil
    end
  end

  defp parse_level(_), do: nil

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp current_item_id(%{id: id}), do: id
  defp current_item_id(_), do: nil

  defp practice_path(mode, level, item_id, opts \\ []) do
    query = [
      mode: mode,
      level: level,
      id: item_id,
      attempt: opts[:attempt],
      details: if(opts[:details], do: "true")
    ]

    query =
      query
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    if query == "", do: scoped_path("/practice"), else: scoped_path("/practice?" <> query)
  end

  defp setup_path(mode, level, item_id) do
    query =
      [mode: mode, level: level, id: item_id]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    if query == "",
      do: scoped_path("/practice/setup"),
      else: scoped_path("/practice/setup?" <> query)
  end

  defp canonical_params_match?(params, expected) do
    normalized =
      params
      |> Map.take(@url_param_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    normalized == expected
  end

  defp maybe_put(map, _key, value) when value in [nil, ""], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp definitions_text(definitions) when is_list(definitions) do
    definitions
    |> Enum.map(&definition_label/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" · ")
  end

  defp definitions_text(%{} = definitions), do: definitions_text(Map.values(definitions))
  defp definitions_text(_), do: ""

  defp definition_label(definition) when is_binary(definition), do: String.trim(definition)
  defp definition_label(definition) when is_map(definition), do: definitions_text(definition)
  defp definition_label(_), do: ""

  defp word_pinyin_class(pinyin, %{tone_colors: true}) when is_binary(pinyin) do
    ReaderHelpers.tone_class(ReaderHelpers.tone_of(pinyin))
  end

  defp word_pinyin_class(_, _), do: nil

  defp sentence_story(%Sentence{chapter: %{story: story}}), do: story
  defp sentence_story(_), do: nil

  defp sentence_story_title(%Sentence{} = sentence) do
    case sentence_story(sentence) do
      nil -> gettext("Story")
      story -> story.title_en || story.title_zh || gettext("Story")
    end
  end

  defp sentence_hsk_level(%Sentence{} = sentence) do
    case sentence_story(sentence) do
      %{hsk_level: level} when is_integer(level) -> level
      _ -> nil
    end
  end

  defp sentence_chapter_position(%Sentence{chapter: %{position: position}})
       when is_integer(position) do
    position + 1
  end

  defp sentence_chapter_position(_), do: 1

  defp sentence_pinyin_visible?(%Sentence{} = sentence, settings) do
    pinyin = sentence.pinyin
    mode = Map.get(settings || %{}, :pinyin_mode, "smart")
    mode in ["smart", "full"] and is_binary(pinyin) and String.trim(pinyin) != ""
  end

  defp sentence_pinyin_visible?(_, _), do: false

  defp set_summary("sentences", level), do: gettext("HSK %{level} · Sentences", level: level)
  defp set_summary("words", level), do: gettext("HSK %{level} · Words", level: level)

  @impl true
  def handle_async(:word_audio, {:ok, {entry_id, result}}, socket) do
    current_id = socket.assigns.current_item && socket.assigns.current_item.id

    if socket.assigns.mode == "words" and current_id == entry_id do
      case result do
        {:ok, %{url: url}} when is_binary(url) ->
          {:noreply,
           socket
           |> assign(:model_audio_url, url)
           |> assign(:word_audio_status, :ready)}

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:model_audio_url, nil)
           |> assign(:word_audio_status, :unavailable)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async(:word_audio, {:exit, _reason}, socket) do
    if socket.assigns.word_audio_status == :loading do
      {:noreply,
       socket
       |> assign(:model_audio_url, nil)
       |> assign(:word_audio_status, :unavailable)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:practice}
      hide_footer
      main_class="mx-auto w-full max-w-2xl flex-1 px-3 pt-1.5 sm:px-6 sm:pb-28 sm:pt-4"
    >
      <div
        id="practice-page"
        data-mode={@mode}
        data-level={@level}
        data-details={to_string(@details_open?)}
        data-assessment-enabled={to_string(@assessment_enabled?)}
        class="flex h-[calc(100dvh_-_5rem_-_env(safe-area-inset-bottom))] min-h-0 flex-col gap-1.5 overflow-hidden sm:h-auto sm:gap-4 sm:overflow-visible"
      >
        <header class="flex shrink-0 items-center justify-between gap-2">
          <div class="min-w-0">
            <h1 class="flex items-baseline gap-1.5 text-lg font-semibold tracking-tight sm:text-2xl">
              <span>{gettext("Practice")}</span>
              <span
                id="practice-set-summary"
                class="truncate text-xs font-medium text-base-content/55 sm:text-sm"
              >
                {set_summary(@mode, @level)}{if @item_count > 0,
                  do: " · #{@current_index + 1}/#{@item_count}",
                  else: ""}
              </span>
            </h1>
          </div>
          <.link
            id="practice-setup-link"
            navigate={setup_path(@mode, @level, current_item_id(@current_item))}
            class="inline-flex min-h-9 shrink-0 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3 text-xs font-semibold text-base-content/75 transition-colors hover:bg-base-200"
          >
            <.icon name="hero-adjustments-horizontal" class="size-4" />
            {gettext("Setup")}
          </.link>
        </header>

        <div
          :if={!@assessment_enabled?}
          id="practice-disabled-notice"
          class="shrink-0 rounded-lg border border-amber-500/35 bg-amber-500/10 px-2.5 py-1.5 text-xs text-amber-800 dark:text-amber-200"
        >
          {gettext(
            "Practice is not configured right now. You can browse items, but recording is disabled."
          )}
        </div>

        <%= if @current_item do %>
          <%= if @mode == "words" do %>
            <article
              id="practice-word-card"
              class="shrink-0 rounded-2xl border border-base-300/70 bg-base-200/50 p-3 shadow-sm sm:p-5"
            >
              <div class="flex items-start justify-between gap-2">
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-baseline gap-x-2 gap-y-0.5">
                    <h2
                      id="practice-word-hanzi"
                      class="font-cjk text-3xl font-semibold leading-tight tracking-tight sm:text-4xl"
                    >
                      {@current_item.simplified}
                    </h2>
                    <span
                      id="practice-word-pinyin"
                      class={[
                        "text-base font-medium sm:text-lg",
                        word_pinyin_class(@current_item.pinyin, @settings)
                      ]}
                    >
                      {@current_item.pinyin}
                    </span>
                  </div>

                  <div
                    :if={@settings.show_english and definitions_text(@current_item.definitions) != ""}
                    id="practice-word-definitions"
                    class="mt-1 line-clamp-2 text-xs leading-relaxed text-base-content/75 sm:text-sm"
                  >
                    {definitions_text(@current_item.definitions)}
                  </div>
                </div>

                <div class="flex shrink-0 flex-col items-end gap-0.5 text-right">
                  <span
                    id="practice-word-hsk"
                    class="inline-flex items-center rounded-full bg-primary/10 px-2 py-0.5 text-[0.62rem] font-semibold uppercase tracking-wide text-primary"
                  >
                    HSK {@current_item.hsk_level}
                  </span>
                  <span
                    id="practice-word-position"
                    class="text-[0.7rem] tabular-nums text-base-content/50"
                  >
                    {@current_index + 1} / {@item_count}
                  </span>
                </div>
              </div>
            </article>
          <% else %>
            <article
              id="practice-sentence-card"
              class="shrink-0 rounded-2xl border border-base-300/70 bg-base-200/50 p-3 shadow-sm sm:p-5"
            >
              <div class="flex items-start justify-between gap-2">
                <div class="min-w-0 flex-1 space-y-1">
                  <p
                    id="practice-sentence-story"
                    class="text-[0.65rem] font-medium uppercase tracking-[0.14em] text-base-content/55"
                  >
                    {sentence_story_title(@current_item)}
                  </p>
                  <p
                    id="practice-sentence-hanzi"
                    class="font-cjk text-lg font-semibold leading-snug tracking-tight sm:text-2xl"
                  >
                    {@current_item.zh_text}
                  </p>
                  <p
                    :if={sentence_pinyin_visible?(@current_item, @settings)}
                    id="practice-sentence-pinyin"
                    class="line-clamp-2 text-xs font-medium text-base-content/70 sm:text-sm"
                  >
                    {@current_item.pinyin}
                  </p>
                  <p
                    :if={@settings.show_english and @current_item.en_text not in [nil, ""]}
                    id="practice-sentence-english"
                    class="line-clamp-2 text-xs leading-relaxed text-base-content/75 sm:text-sm"
                  >
                    {@current_item.en_text}
                  </p>
                </div>

                <div class="flex shrink-0 flex-col items-end gap-0.5 text-right">
                  <span
                    id="practice-sentence-hsk"
                    class="inline-flex items-center rounded-full bg-primary/10 px-2 py-0.5 text-[0.62rem] font-semibold uppercase tracking-wide text-primary"
                  >
                    HSK {sentence_hsk_level(@current_item) || @level}
                  </span>
                  <span
                    id="practice-sentence-chapter"
                    class="text-[0.65rem] text-base-content/50"
                  >
                    Ch. {sentence_chapter_position(@current_item)}
                  </span>
                  <span
                    id="practice-sentence-position"
                    class="text-[0.7rem] tabular-nums text-base-content/50"
                  >
                    {@current_index + 1} / {@item_count}
                  </span>
                </div>
              </div>
            </article>
          <% end %>

          <div class="flex shrink-0 items-center gap-1.5">
            <%= if @mode == "words" do %>
              <audio
                id="practice-model-audio"
                preload="none"
                src={@model_audio_url}
                data-playback-speed={@settings.playback_speed}
                class="hidden"
              ></audio>
              <button
                :if={@word_audio_status in [:ready, :loading]}
                id="practice-listen-button"
                type="button"
                disabled={@word_audio_status != :ready}
                phx-click={JS.dispatch("practice:play-model")}
                class="inline-flex min-h-11 flex-1 items-center justify-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-3 py-2 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                <.icon
                  name={if @word_audio_status == :loading, do: "hero-arrow-path", else: "hero-play"}
                  class={["size-4", @word_audio_status == :loading && "animate-spin"]}
                />
                {if @word_audio_status == :loading,
                  do: gettext("Loading audio…"),
                  else: gettext("Listen")}
              </button>
            <% else %>
              <audio
                id="practice-model-audio-sentence"
                preload="none"
                src={@model_audio_url}
                data-playback-speed={@settings.playback_speed}
                class="hidden"
              ></audio>
              <button
                id="practice-listen-button-sentence"
                type="button"
                disabled={is_nil(@model_audio_url)}
                phx-click={JS.dispatch("practice:play-model")}
                class="inline-flex min-h-11 flex-1 items-center justify-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-3 py-2 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                <.icon name="hero-play" class="size-4" />
                {gettext("Listen")}
              </button>
            <% end %>

            <button
              id="practice-prev-button"
              type="button"
              phx-click="prev_item"
              disabled={!@has_prev?}
              aria-label={gettext("Previous item")}
              class="inline-flex min-h-11 w-11 shrink-0 items-center justify-center rounded-full border border-base-300 bg-base-100 text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
            >
              <.icon name="hero-arrow-left" class="size-4" />
            </button>
            <button
              id="practice-next-button"
              type="button"
              phx-click="next_item"
              disabled={!@has_next?}
              aria-label={gettext("Next item")}
              class="inline-flex min-h-11 w-11 shrink-0 items-center justify-center rounded-full border border-base-300 bg-base-100 text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
            >
              <.icon name="hero-arrow-right" class="size-4" />
            </button>
          </div>

          <.recorder
            kind={if @mode == "words", do: "word", else: "sentence"}
            target_id={@current_item.id}
            max_duration_ms={if @mode == "words", do: 15_000, else: 30_000}
            assessment_enabled?={@assessment_enabled?}
          />

          <div
            id="practice-feedback-region"
            class="flex min-h-0 flex-1 flex-col gap-2 overflow-y-auto overscroll-contain"
          >
            <div
              id="practice-chart"
              phx-hook="PitchChart"
              phx-update="ignore"
              data-chart={Jason.encode!(@chart_payload || %{})}
              aria-label={gettext("Tone chart: expected tone targets and your recording curve")}
              class={[
                "shrink-0 rounded-2xl border border-base-300/70 bg-base-100 p-2 sm:p-3",
                if(@result, do: "min-h-[120px]", else: "min-h-[44px]")
              ]}
            >
              <p id="practice-chart-placeholder" class="text-xs text-base-content/50">
                {gettext("Tone chart and scores appear after you record.")}
              </p>
            </div>

            <.result
              :if={@result}
              result={@result}
              has_next?={@has_next?}
              settings={@settings}
              details_open?={@details_open?}
            />
          </div>
        <% else %>
          <div
            id={if @mode == "words", do: "practice-empty", else: "practice-empty-sentences"}
            class="rounded-2xl border border-dashed border-base-300/80 bg-base-200/30 px-4 py-8 text-center text-sm text-base-content/60"
          >
            {if @mode == "words",
              do: gettext("No practice words for HSK %{level} yet.", level: @level),
              else: gettext("No practice sentences for HSK %{level} yet.", level: @level)}
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
