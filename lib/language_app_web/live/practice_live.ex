defmodule LanguageAppWeb.PracticeLive do
  @moduledoc """
  Word pronunciation practice (`/practice`), authenticated.

  Loads practice words by HSK level through `LanguageApp.Practice`, shows the
  word card with model audio, and hosts the external `.PitchRecorder` hook
  (`#practice-recorder`) that uploads the recording to `POST /practice/assess`.
  When the hook pushes `assessment_ready`, the attempt and syllable results are
  loaded through `Practice.get_attempt/2`, rebuilt via
  `Practice.result_for_attempt/1`, rendered with `PracticeComponents.result/1`,
  and the chart payload is pushed to the `.PitchChart` hook with `"pitch_chart"`.
  """

  use LanguageAppWeb, :live_view

  import LanguageAppWeb.PracticeComponents

  alias LanguageApp.Library.Sentence
  alias LanguageApp.Practice
  alias LanguageApp.Practice.Attempt
  alias LanguageApp.Settings
  alias LanguageAppWeb.ReaderHelpers

  @levels 1..9

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_user
    level = parse_level(params["level"]) || 1
    settings = Settings.get_user_settings(user.id)
    mode = if params["mode"] == "sentences", do: "sentences", else: "words"

    socket =
      socket
      |> assign(:page_title, "Practice")
      |> assign(:noindex, true)
      |> assign(:settings, settings)
      |> assign(:mode, mode)
      |> assign(:level, level)
      |> assign(:levels, Enum.to_list(@levels))
      |> assign(:assessment_enabled?, Practice.assessment_enabled?())
      |> assign(:result, nil)
      |> assign(:status, :idle)
      |> assign(:chart_payload, nil)
      |> load_items()

    {:ok, socket}
  end

  @impl true
  def handle_event("select_mode", %{"mode" => mode}, socket)
      when mode in ["words", "sentences"] do
    socket =
      socket
      |> assign(:mode, mode)
      |> load_items()

    {:noreply, socket}
  end

  def handle_event("select_mode", _params, socket), do: {:noreply, socket}

  def handle_event("select_level", %{"level" => level}, socket) do
    case parse_level(level) do
      nil ->
        {:noreply, socket}

      parsed ->
        socket =
          socket
          |> assign(:level, parsed)
          |> load_items()

        {:noreply, socket}
    end
  end

  def handle_event("select_level", _params, socket), do: {:noreply, socket}

  def handle_event("select_item", %{"id" => id}, socket) do
    case parse_int(id) do
      nil ->
        {:noreply, socket}

      item_id ->
        items = socket.assigns.items

        case Enum.find_index(items, &(&1.id == item_id)) do
          nil -> {:noreply, socket}
          index -> {:noreply, set_item_at(socket, items, index)}
        end
    end
  end

  def handle_event("select_item", _params, socket), do: {:noreply, socket}

  def handle_event("prev_item", _params, socket) do
    items = socket.assigns.items
    index = socket.assigns.current_index

    if index > 0 do
      {:noreply, set_item_at(socket, items, index - 1)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("next_item", _params, socket) do
    items = socket.assigns.items
    index = socket.assigns.current_index

    if index + 1 < length(items) do
      {:noreply, set_item_at(socket, items, index + 1)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("assessment_ready", %{"attempt_id" => attempt_id}, socket) do
    user = socket.assigns.current_user

    with id when is_integer(id) <- parse_int(attempt_id),
         %Attempt{} = attempt <- Practice.get_attempt(user.id, id) do
      result =
        Practice.result_for_attempt(attempt,
          tone_colors: socket.assigns.settings.tone_colors == true
        )

      chart_payload = Map.get(result, :chart) || %{}

      socket =
        socket
        |> assign(:result, result)
        |> assign(:status, :done)
        |> assign(:chart_payload, chart_payload)
        |> push_event("pitch_chart", chart_payload)

      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("assessment_ready", _params, socket), do: {:noreply, socket}

  def handle_event("retry", _params, socket) do
    empty_chart = %{duration_ms: 0, spans: []}

    {:noreply,
     socket
     |> assign(:result, nil)
     |> assign(:status, :idle)
     |> assign(:chart_payload, nil)
     |> push_event("pitch_chart", empty_chart)}
  end

  def handle_event("clear_recording", _params, socket) do
    empty_chart = %{duration_ms: 0, spans: []}

    {:noreply,
     socket
     |> assign(:result, nil)
     |> assign(:status, :idle)
     |> assign(:chart_payload, nil)
     |> push_event("pitch_chart", empty_chart)}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  ## Data loading

  defp load_items(socket) do
    items =
      case socket.assigns.mode do
        "words" -> Practice.list_practice_words(socket.assigns.level)
        "sentences" -> Practice.list_practice_sentences(socket.assigns.level)
        _ -> []
      end

    set_item_at(socket, items, 0)
  end

  defp set_item_at(socket, items, index) do
    count = length(items)

    index =
      cond do
        count == 0 -> nil
        index < 0 -> 0
        index >= count -> count - 1
        true -> index
      end

    current_item = if is_integer(index), do: Enum.at(items, index), else: nil

    mode = socket.assigns.mode
    url = model_audio_url(current_item, mode)

    status =
      cond do
        is_nil(current_item) -> :unavailable
        is_binary(url) and url != "" -> :ready
        mode == "words" and Practice.word_audio_auto_enabled?() -> :loading
        true -> :unavailable
      end

    socket =
      socket
      |> assign(:items, items)
      |> assign(:current_item, current_item)
      |> assign(:current_index, index || 0)
      |> assign(:item_count, count)
      |> assign(:has_prev?, is_integer(index) and index > 0)
      |> assign(:has_next?, is_integer(index) and index < count - 1)
      |> assign(:model_audio_url, url)
      |> assign(:word_audio_status, status)
      |> assign(:result, nil)
      |> assign(:status, :idle)
      |> assign(:chart_payload, nil)
      |> push_event("pitch_chart", %{duration_ms: 0, spans: []})

    maybe_start_word_audio(socket, current_item, mode, status)
  end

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

  defp level_button_class(true),
    do:
      "min-h-8 shrink-0 whitespace-nowrap rounded-full bg-primary px-3 py-1 text-xs font-semibold text-primary-content transition-colors"

  defp level_button_class(false),
    do:
      "min-h-8 shrink-0 whitespace-nowrap rounded-full border border-base-300/70 bg-base-100 px-3 py-1 text-xs font-medium text-base-content/70 transition-colors hover:bg-base-200"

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

  defp mode_button_class(true),
    do:
      "min-h-9 flex-1 rounded-full bg-base-100 px-3 py-1.5 text-sm font-semibold text-base-content shadow-sm"

  defp mode_button_class(false),
    do:
      "min-h-9 flex-1 rounded-full px-3 py-1.5 text-sm font-medium text-base-content/60 transition-colors hover:text-base-content"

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
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:practice}>
      <div
        id="practice-page"
        data-mode={@mode}
        data-level={@level}
        data-assessment-enabled={to_string(@assessment_enabled?)}
        class="space-y-4 py-1 sm:space-y-5 sm:py-2"
      >
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Speaking")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Practice")}</h1>
          <p class="text-sm text-base-content/70">
            {if @mode == "sentences",
              do: gettext("Record a sentence and get tone-by-tone feedback on your pronunciation."),
              else: gettext("Record a word and get tone-by-tone feedback on your pronunciation.")}
          </p>
        </header>

        <div
          id="practice-mode-tabs"
          role="tablist"
          aria-label={gettext("Practice mode")}
          class="flex gap-1 rounded-full border border-base-300/70 bg-base-200/60 p-1"
        >
          <button
            id="practice-mode-words"
            type="button"
            role="tab"
            aria-selected={to_string(@mode == "words")}
            phx-click="select_mode"
            phx-value-mode="words"
            class={mode_button_class(@mode == "words")}
          >
            {gettext("Words")}
          </button>
          <button
            id="practice-mode-sentences"
            type="button"
            role="tab"
            aria-selected={to_string(@mode == "sentences")}
            phx-click="select_mode"
            phx-value-mode="sentences"
            class={mode_button_class(@mode == "sentences")}
          >
            {gettext("Sentences")}
          </button>
        </div>

        <div
          :if={!@assessment_enabled?}
          id="practice-disabled-notice"
          class="rounded-xl border border-amber-500/35 bg-amber-500/10 px-3 py-2.5 text-sm text-amber-800 dark:text-amber-200"
        >
          {gettext(
            "Practice is not configured right now. You can browse items, but recording is disabled."
          )}
        </div>

        <div
          id="practice-level-filters"
          class="flex items-center gap-1.5 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
          role="group"
          aria-label={gettext("HSK level")}
        >
          <button
            :for={level <- @levels}
            id={"practice-level-#{level}"}
            type="button"
            aria-pressed={to_string(@level == level)}
            phx-click="select_level"
            phx-value-level={level}
            class={level_button_class(@level == level)}
          >
            HSK {level}
          </button>
        </div>

        <%= if @mode == "words" do %>
          <section :if={@current_item} id="practice-word-section" class="space-y-4">
            <article
              id="practice-word-card"
              class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm sm:p-5"
            >
              <div class="flex items-start justify-between gap-3">
                <div class="min-w-0 flex-1 space-y-1">
                  <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
                    <h2
                      id="practice-word-hanzi"
                      class="font-cjk text-4xl font-semibold leading-tight tracking-tight"
                    >
                      {@current_item.simplified}
                    </h2>
                    <span
                      id="practice-word-pinyin"
                      class={[
                        "text-lg font-medium",
                        word_pinyin_class(@current_item.pinyin, @settings)
                      ]}
                    >
                      {@current_item.pinyin}
                    </span>
                  </div>

                  <div
                    :if={@settings.show_english and definitions_text(@current_item.definitions) != ""}
                    id="practice-word-definitions"
                    class="text-sm leading-relaxed text-base-content/75"
                  >
                    {definitions_text(@current_item.definitions)}
                  </div>
                </div>

                <div class="flex shrink-0 flex-col items-end gap-1.5">
                  <span
                    id="practice-word-hsk"
                    class="inline-flex items-center rounded-full bg-primary/10 px-2.5 py-0.5 text-[0.68rem] font-semibold uppercase tracking-wide text-primary"
                  >
                    HSK {@current_item.hsk_level}
                  </span>
                  <span id="practice-word-position" class="text-xs tabular-nums text-base-content/50">
                    {@current_index + 1} / {@item_count}
                  </span>
                </div>
              </div>

              <div class="mt-4 flex flex-wrap items-center gap-2">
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
                  class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-4 py-2 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon
                    name={if @word_audio_status == :loading, do: "hero-arrow-path", else: "hero-play"}
                    class={["size-4", @word_audio_status == :loading && "animate-spin"]}
                  />
                  {if @word_audio_status == :loading,
                    do: gettext("Loading audio…"),
                    else: gettext("Listen")}
                </button>
                <button
                  id="practice-prev-button"
                  type="button"
                  phx-click="prev_item"
                  disabled={!@has_prev?}
                  class="inline-flex min-h-11 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3.5 py-2 text-sm font-medium text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  <.icon name="hero-arrow-left" class="size-4" />
                  {gettext("Previous")}
                </button>
                <button
                  id="practice-next-button"
                  type="button"
                  phx-click="next_item"
                  disabled={!@has_next?}
                  class="inline-flex min-h-11 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3.5 py-2 text-sm font-medium text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  {gettext("Next")}
                  <.icon name="hero-arrow-right" class="size-4" />
                </button>
              </div>

              <details
                :if={@item_count > 1}
                id="practice-item-list"
                class="group mt-4 border-t border-base-300/50 pt-3"
              >
                <summary class="flex min-h-9 cursor-pointer list-none items-center justify-between gap-2 rounded-lg px-1 text-sm font-medium text-base-content/70 transition-colors hover:text-base-content [&::-webkit-details-marker]:hidden">
                  <span>
                    {gettext("Browse all words")}
                    <span class="text-base-content/45">({@item_count})</span>
                  </span>
                  <.icon
                    name="hero-chevron-down"
                    class="size-4 shrink-0 transition-transform group-open:rotate-180"
                  />
                </summary>
                <div class="mt-2 flex max-h-48 flex-wrap gap-1.5 overflow-y-auto pr-1">
                  <button
                    :for={{item, index} <- Enum.with_index(@items)}
                    id={"practice-item-#{item.id}"}
                    type="button"
                    phx-click="select_item"
                    phx-value-id={item.id}
                    aria-current={if(index == @current_index, do: "true", else: "false")}
                    class={[
                      "min-h-8 rounded-lg px-2.5 py-1 font-cjk text-sm transition-colors",
                      if(index == @current_index,
                        do: "bg-primary/15 font-semibold text-primary",
                        else: "text-base-content/60 hover:bg-base-200"
                      )
                    ]}
                  >
                    {item.simplified}
                  </button>
                </div>
              </details>
            </article>

            <.recorder
              kind="word"
              target_id={@current_item.id}
              max_duration_ms={15_000}
              assessment_enabled?={@assessment_enabled?}
            />

            <section class="space-y-2">
              <div
                id="practice-chart"
                phx-hook="PitchChart"
                phx-update="ignore"
                data-chart={Jason.encode!(@chart_payload || %{})}
                aria-label={gettext("Tone chart: expected tone targets and your recording curve")}
                class="min-h-[140px] rounded-2xl border border-base-300/70 bg-base-100 p-3"
              >
                <p id="practice-chart-placeholder" class="text-sm text-base-content/50">
                  {gettext("Your tone chart will appear here after scoring.")}
                </p>
              </div>
            </section>

            <.result
              :if={@result}
              result={@result}
              has_next?={@has_next?}
              settings={@settings}
            />
          </section>

          <div
            :if={is_nil(@current_item)}
            id="practice-empty"
            class="rounded-2xl border border-dashed border-base-300/80 bg-base-200/30 px-4 py-8 text-center text-sm text-base-content/60"
          >
            {gettext("No practice words for HSK %{level} yet.", level: @level)}
          </div>
        <% else %>
          <section :if={@current_item} id="practice-sentence-section" class="space-y-4">
            <article
              id="practice-sentence-card"
              class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm sm:p-5"
            >
              <div class="flex items-start justify-between gap-3">
                <div class="min-w-0 flex-1 space-y-1.5">
                  <p
                    id="practice-sentence-story"
                    class="text-xs font-medium uppercase tracking-[0.14em] text-base-content/55"
                  >
                    {sentence_story_title(@current_item)}
                  </p>
                  <p
                    id="practice-sentence-hanzi"
                    class="font-cjk text-2xl font-semibold leading-relaxed tracking-tight"
                  >
                    {@current_item.zh_text}
                  </p>
                  <p
                    :if={sentence_pinyin_visible?(@current_item, @settings)}
                    id="practice-sentence-pinyin"
                    class="text-sm font-medium text-base-content/70"
                  >
                    {@current_item.pinyin}
                  </p>
                  <p
                    :if={@settings.show_english and @current_item.en_text not in [nil, ""]}
                    id="practice-sentence-english"
                    class="text-sm leading-relaxed text-base-content/75"
                  >
                    {@current_item.en_text}
                  </p>
                </div>

                <div class="flex shrink-0 flex-col items-end gap-1.5">
                  <span
                    id="practice-sentence-hsk"
                    class="inline-flex items-center rounded-full bg-primary/10 px-2.5 py-0.5 text-[0.68rem] font-semibold uppercase tracking-wide text-primary"
                  >
                    HSK {sentence_hsk_level(@current_item) || @level}
                  </span>
                  <span
                    id="practice-sentence-chapter"
                    class="text-[0.68rem] text-base-content/50"
                  >
                    Ch. {sentence_chapter_position(@current_item)}
                  </span>
                  <span
                    id="practice-sentence-position"
                    class="text-xs tabular-nums text-base-content/50"
                  >
                    {@current_index + 1} / {@item_count}
                  </span>
                </div>
              </div>

              <div class="mt-4 flex flex-wrap items-center gap-2">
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
                  class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-4 py-2 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-play" class="size-4" />
                  {gettext("Listen")}
                </button>
                <button
                  id="practice-prev-button"
                  type="button"
                  phx-click="prev_item"
                  disabled={!@has_prev?}
                  class="inline-flex min-h-11 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3.5 py-2 text-sm font-medium text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  <.icon name="hero-arrow-left" class="size-4" />
                  {gettext("Previous")}
                </button>
                <button
                  id="practice-next-button"
                  type="button"
                  phx-click="next_item"
                  disabled={!@has_next?}
                  class="inline-flex min-h-11 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3.5 py-2 text-sm font-medium text-base-content/75 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40"
                >
                  {gettext("Next")}
                  <.icon name="hero-arrow-right" class="size-4" />
                </button>
              </div>

              <details
                :if={@item_count > 1}
                id="practice-sentence-item-list"
                class="group mt-4 border-t border-base-300/50 pt-3"
              >
                <summary class="flex min-h-9 cursor-pointer list-none items-center justify-between gap-2 rounded-lg px-1 text-sm font-medium text-base-content/70 transition-colors hover:text-base-content [&::-webkit-details-marker]:hidden">
                  <span>
                    {gettext("Browse all sentences")}
                    <span class="text-base-content/45">({@item_count})</span>
                  </span>
                  <.icon
                    name="hero-chevron-down"
                    class="size-4 shrink-0 transition-transform group-open:rotate-180"
                  />
                </summary>
                <div class="mt-2 grid max-h-48 gap-1 overflow-y-auto pr-1">
                  <button
                    :for={{item, index} <- Enum.with_index(@items)}
                    id={"practice-item-#{item.id}"}
                    type="button"
                    phx-click="select_item"
                    phx-value-id={item.id}
                    aria-current={if(index == @current_index, do: "true", else: "false")}
                    class={[
                      "min-h-9 w-full truncate rounded-lg px-2.5 py-1.5 text-left font-cjk text-sm transition-colors",
                      if(index == @current_index,
                        do: "bg-primary/15 font-semibold text-primary",
                        else: "text-base-content/60 hover:bg-base-200"
                      )
                    ]}
                  >
                    {item.zh_text}
                  </button>
                </div>
              </details>
            </article>

            <.recorder
              kind="sentence"
              target_id={@current_item.id}
              max_duration_ms={30_000}
              assessment_enabled?={@assessment_enabled?}
            />

            <section class="space-y-2">
              <div
                id="practice-chart"
                phx-hook="PitchChart"
                phx-update="ignore"
                data-chart={Jason.encode!(@chart_payload || %{})}
                aria-label={gettext("Tone chart: expected tone targets and your recording curve")}
                class="min-h-[140px] rounded-2xl border border-base-300/70 bg-base-100 p-3"
              >
                <p id="practice-chart-placeholder" class="text-sm text-base-content/50">
                  {gettext("Your tone chart will appear here after scoring.")}
                </p>
              </div>
            </section>

            <.result
              :if={@result}
              result={@result}
              has_next?={@has_next?}
              settings={@settings}
            />
          </section>

          <div
            :if={is_nil(@current_item)}
            id="practice-empty-sentences"
            class="rounded-2xl border border-dashed border-base-300/80 bg-base-200/30 px-4 py-8 text-center text-sm text-base-content/60"
          >
            {gettext("No practice sentences for HSK %{level} yet.", level: @level)}
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
