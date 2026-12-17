defmodule LanguageAppWeb.ReaderComponents do
  @moduledoc """
  Presentational components for the story reader and audio player.

  The audio player owns the colocated `.ReaderAudio` hook. Server-rendered
  markup exposes all controls and timing attributes so the hook can highlight
  tokens in sync with the audio without re-rendering the sentence tree.
  """
  use LanguageAppWeb, :html

  alias LanguageAppWeb.ReaderHelpers

  @doc "Top reader bar with back link, chapter position, and settings button."
  attr :chapter_index, :integer, default: 0
  attr :chapter_count, :integer, default: 0

  def reader_top_bar(assigns) do
    ~H"""
    <header id="reader-top-bar" class="flex items-center justify-between gap-3">
      <.link
        id="reader-back-link"
        navigate={~p"/"}
        class="flex min-h-11 items-center gap-1 rounded-full px-2 -ml-2 text-sm font-medium text-base-content/70 transition-colors hover:bg-base-200/70 hover:text-base-content"
      >
        <.icon name="hero-chevron-left" class="size-5" />
        <span>{gettext("Library")}</span>
      </.link>

      <div class="flex items-center gap-2">
        <span
          id="reader-progress-label"
          class="rounded-full border border-base-300/70 bg-base-200/50 px-2.5 py-1 text-xs font-semibold tabular-nums text-base-content/70"
        >
          {if @chapter_count > 0, do: "#{@chapter_index + 1}/#{@chapter_count}", else: "0/0"}
        </span>
        <button
          type="button"
          id="reader-settings-button"
          phx-click="open_settings"
          aria-label={gettext("Reading settings")}
          class="flex size-11 items-center justify-center rounded-full border border-base-300/70 bg-base-200/60 text-sm font-semibold text-base-content/80 transition-colors hover:bg-base-300 hover:text-base-content"
        >
          Aa
        </button>
      </div>
    </header>
    """
  end

  @doc "Horizontal chapter tabs."
  attr :chapters, :list, required: true
  attr :chapter_index, :integer, required: true
  attr :chapter_count, :integer, required: true

  def chapter_tabs(assigns) do
    assigns =
      assign(assigns, :tabs, Enum.with_index(assigns.chapters))

    ~H"""
    <div class="space-y-1.5">
      <div
        id="chapter-tabs"
        role="tablist"
        aria-label={gettext("Chapters")}
        class="flex gap-2 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
      >
        <button
          :for={{chapter, index} <- @tabs}
          type="button"
          id={"chapter-tab-#{chapter.id}"}
          role="tab"
          phx-click="select_chapter"
          phx-value-chapter-id={chapter.id}
          aria-selected={to_string(index == @chapter_index)}
          aria-current={if index == @chapter_index, do: "page", else: nil}
          class={[
            "flex min-h-11 shrink-0 items-center gap-2 rounded-full border px-4 py-2 text-sm font-medium transition-all duration-200",
            if(index == @chapter_index,
              do: "border-primary/50 bg-primary/15 text-primary shadow-sm",
              else:
                "border-base-300/70 bg-base-200/40 text-base-content/65 hover:border-base-300 hover:bg-base-200 hover:text-base-content"
            )
          ]}
        >
          <span class="tabular-nums opacity-60">{index + 1}</span>
          <span>{chapter_label(chapter, index)}</span>
        </button>
      </div>
      <p
        id="reader-chapter-position"
        class="px-1 text-xs font-medium uppercase tracking-[0.16em] text-base-content/45"
      >
        {gettext("Chapter")} {@chapter_index + 1} / {@chapter_count}
      </p>
    </div>
    """
  end

  @doc "Renders the ordered sentences of the current chapter."
  attr :sentences, :list, required: true
  attr :current_sentence_id, :any, default: nil
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}

  def sentence_list(assigns) do
    ~H"""
    <div id="reader-sentences" class="space-y-2">
      <.sentence_block
        :for={sentence <- @sentences}
        sentence={sentence}
        current?={sentence.id == @current_sentence_id}
        settings={@settings}
        word_statuses={@word_statuses}
      />
    </div>
    """
  end

  attr :sentence, :map, required: true
  attr :current?, :boolean, default: false
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}

  def sentence_block(assigns) do
    ~H"""
    <div
      id={"sentence-#{@sentence.id}"}
      phx-click="play_sentence"
      phx-value-sentence-id={@sentence.id}
      data-sentence-id={@sentence.id}
      data-position={@sentence.position}
      data-current={to_string(@current?)}
      class={[
        "-mx-3 cursor-pointer rounded-2xl px-3 py-3 transition-colors duration-200",
        if(@current?,
          do: "bg-base-200/55 ring-1 ring-primary/20",
          else: "hover:bg-base-200/35"
        )
      ]}
    >
      <%= if @sentence.has_tokens? do %>
        <div class={[
          "flex flex-wrap items-end gap-x-0.5 gap-y-2",
          ReaderHelpers.font_size_class(@settings.font_size)
        ]}>
          <.sentence_segment
            :for={segment <- @sentence.segments}
            segment={segment}
            settings={@settings}
            word_statuses={@word_statuses}
          />
        </div>
      <% else %>
        <p class={[
          "font-cjk leading-[1.6] tracking-tight",
          ReaderHelpers.font_size_class(@settings.font_size)
        ]}>
          {@sentence.zh_text}
        </p>
      <% end %>

      <p
        :if={@settings.show_english && @sentence.en_text not in [nil, ""]}
        id={"sentence-#{@sentence.id}-en"}
        class="mt-2 text-sm leading-relaxed text-base-content/60"
      >
        {@sentence.en_text}
      </p>
    </div>
    """
  end

  attr :segment, :map, required: true
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}

  def sentence_segment(%{segment: %{type: :token, token: token, surface: surface}} = assigns) do
    assigns =
      assigns
      |> assign(:token, token)
      |> assign(:surface, surface)

    ~H"""
    <.token_span
      token={@token}
      surface={@surface}
      settings={@settings}
      word_statuses={@word_statuses}
    />
    """
  end

  def sentence_segment(%{segment: %{type: :text, text: text}} = assigns) do
    assigns = assign(assigns, :text, text)

    ~H"""
    <span class="whitespace-pre font-cjk leading-[1.35]">{@text}</span>
    """
  end

  attr :token, :map, required: true
  attr :surface, :string, required: true
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}

  def token_span(assigns) do
    token = assigns.token
    status = Map.get(assigns.word_statuses || %{}, token.entry_id, "new")
    show_pinyin = ReaderHelpers.show_pinyin?(assigns.settings.pinyin_mode, status, token.pinyin)

    tone_class =
      if assigns.settings.tone_colors do
        ReaderHelpers.tone_class(token.tone)
      else
        nil
      end

    assigns =
      assigns
      |> assign(:status, status)
      |> assign(:show_pinyin, show_pinyin)
      |> assign(:tone_class, tone_class)

    ~H"""
    <button
      type="button"
      id={"token-#{@token.id}"}
      phx-click="select_token"
      phx-value-token-id={@token.id}
      data-token-id={@token.id}
      data-start-ms={@token.start_ms}
      data-end-ms={@token.end_ms}
      data-tone={@token.tone}
      data-status={@status}
      aria-label={@token.surface}
      class={[
        "group relative inline-flex flex-col items-center rounded-lg px-0.5 align-baseline transition-colors duration-150",
        "hover:bg-base-200/80 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/60",
        "data-[active=true]:bg-primary/20 data-[active=true]:ring-1 data-[active=true]:ring-primary/40",
        @status == "known" && "bg-success/10",
        @status == "learning" && "bg-primary/10",
        @status == "needs_practice" && "bg-warning/15"
      ]}
    >
      <span
        id={"token-#{@token.id}-pinyin"}
        class={[
          "pointer-events-none block h-[1.15em] w-full overflow-hidden whitespace-nowrap text-center text-[0.4em] font-medium leading-none text-base-content/55 transition-opacity duration-150",
          if(@show_pinyin, do: "opacity-100", else: "select-none opacity-0")
        ]}
        aria-hidden={if @show_pinyin, do: "false", else: "true"}
      >
        {if @show_pinyin, do: @token.pinyin, else: ""}
      </span>
      <span class={["font-cjk block whitespace-nowrap leading-[1.35]", @tone_class]}>
        {@surface}
      </span>
    </button>
    """
  end

  @doc "Bottom sheet with a word's pinyin, HSK level, definitions, and mark actions."
  attr :word_sheet, :map, required: true
  attr :signed_in?, :boolean, default: false

  def word_sheet(assigns) do
    ~H"""
    <div
      id="word-sheet"
      role="dialog"
      aria-modal="true"
      aria-labelledby="word-sheet-surface"
      class="fixed inset-0 z-40 flex items-end justify-center"
    >
      <button
        type="button"
        id="word-sheet-backdrop"
        phx-click="close_word_sheet"
        aria-label={gettext("Close")}
        class="absolute inset-0 bg-black/50 backdrop-blur-[2px]"
      ></button>

      <div class="relative w-full max-w-2xl rounded-t-3xl border-t border-base-300/70 bg-base-100 px-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] pt-3 shadow-2xl">
        <div class="mx-auto mb-4 h-1 w-10 rounded-full bg-base-300"></div>

        <div class="flex items-start justify-between gap-4">
          <div class="min-w-0">
            <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
              <h2 id="word-sheet-surface" class="font-cjk text-3xl font-semibold leading-tight">
                {@word_sheet.surface}
              </h2>
              <span id="word-sheet-pinyin" class="text-base text-base-content/65">
                {@word_sheet.pinyin}
              </span>
              <span
                :if={@word_sheet.hsk_level}
                id="word-sheet-hsk"
                class="rounded-full bg-primary/15 px-2.5 py-0.5 text-xs font-semibold text-primary"
              >
                HSK {@word_sheet.hsk_level}
              </span>
            </div>
          </div>
          <button
            type="button"
            id="word-sheet-close"
            phx-click="close_word_sheet"
            aria-label={gettext("Close word details")}
            class="flex size-10 shrink-0 items-center justify-center rounded-full bg-base-200/70 text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <div
          id="word-sheet-definitions"
          class="mt-4 space-y-1 text-sm leading-relaxed text-base-content/85"
        >
          <p :for={definition <- @word_sheet.definitions}>{definition}</p>
          <p
            :if={@word_sheet.definitions == []}
            id="word-sheet-no-definition"
            class="text-base-content/55"
          >
            {gettext("No definition available.")}
          </p>
        </div>

        <p
          id="word-sheet-status"
          class="mt-3 text-xs font-medium uppercase tracking-[0.14em] text-base-content/50"
        >
          {status_label(@word_sheet.status)}
        </p>

        <%= cond do %>
          <% @signed_in? && @word_sheet.entry_id -> %>
            <div class="mt-4 grid grid-cols-3 gap-2">
              <button
                type="button"
                id="mark-learning-button"
                phx-click="mark_word"
                phx-value-status="learning"
                aria-pressed={to_string(@word_sheet.status == "learning")}
                class={[
                  "min-h-11 rounded-xl border px-2 py-2 text-xs font-semibold transition-colors duration-150",
                  if(@word_sheet.status == "learning",
                    do: "border-primary bg-primary text-primary-content",
                    else:
                      "border-base-300 bg-base-200/60 text-base-content/75 hover:bg-base-300 hover:text-base-content"
                  )
                ]}
              >
                {gettext("Learning")}
              </button>
              <button
                type="button"
                id="mark-known-button"
                phx-click="mark_word"
                phx-value-status="known"
                aria-pressed={to_string(@word_sheet.status == "known")}
                class={[
                  "min-h-11 rounded-xl border px-2 py-2 text-xs font-semibold transition-colors duration-150",
                  if(@word_sheet.status == "known",
                    do: "border-success bg-success text-success-content",
                    else:
                      "border-base-300 bg-base-200/60 text-base-content/75 hover:bg-base-300 hover:text-base-content"
                  )
                ]}
              >
                {gettext("Known")}
              </button>
              <button
                type="button"
                id="mark-needs-practice-button"
                phx-click="mark_word"
                phx-value-status="needs_practice"
                aria-pressed={to_string(@word_sheet.status == "needs_practice")}
                class={[
                  "min-h-11 rounded-xl border px-2 py-2 text-xs font-semibold transition-colors duration-150",
                  if(@word_sheet.status == "needs_practice",
                    do: "border-warning bg-warning text-warning-content",
                    else:
                      "border-base-300 bg-base-200/60 text-base-content/75 hover:bg-base-300 hover:text-base-content"
                  )
                ]}
              >
                {gettext("Practice")}
              </button>
            </div>
          <% @signed_in? -> %>
            <p
              id="word-sheet-no-entry"
              class="mt-4 rounded-xl bg-base-200/60 px-3 py-2.5 text-sm text-base-content/65"
            >
              {gettext("This word isn't in the dictionary yet.")}
            </p>
          <% true -> %>
            <div
              id="word-sheet-sign-in"
              class="mt-4 flex items-center justify-between gap-3 rounded-xl border border-primary/30 bg-primary/10 px-3 py-2.5"
            >
              <p class="text-sm text-base-content/75">
                {gettext("Sign in to save words and track progress.")}
              </p>
              <.link
                id="word-sheet-sign-in-link"
                navigate={~p"/users/log-in"}
                class="shrink-0 rounded-lg bg-primary px-3 py-2 text-xs font-semibold text-primary-content transition-opacity hover:opacity-90"
              >
                {gettext("Sign in")}
              </.link>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  @doc "Reader settings bottom sheet."
  attr :settings, :map, required: true
  attr :signed_in?, :boolean, default: false

  def settings_sheet(assigns) do
    ~H"""
    <div
      id="reader-settings-sheet"
      role="dialog"
      aria-modal="true"
      aria-label={gettext("Reading settings")}
      class="fixed inset-0 z-40 flex items-end justify-center"
    >
      <button
        type="button"
        id="reader-settings-backdrop"
        phx-click="close_settings"
        aria-label={gettext("Close")}
        class="absolute inset-0 bg-black/50 backdrop-blur-[2px]"
      ></button>

      <div class="relative max-h-[85dvh] w-full max-w-2xl overflow-y-auto rounded-t-3xl border-t border-base-300/70 bg-base-100 px-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] pt-3 shadow-2xl">
        <div class="mx-auto mb-3 h-1 w-10 rounded-full bg-base-300"></div>

        <div class="flex items-center justify-between gap-4">
          <h2 class="text-base font-semibold">{gettext("Reading settings")}</h2>
          <button
            type="button"
            id="reader-settings-close"
            phx-click="close_settings"
            aria-label={gettext("Close settings")}
            class="flex size-10 items-center justify-center rounded-full bg-base-200/70 text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <div class="mt-4 space-y-5">
          <section class="space-y-2">
            <div class="flex items-center justify-between">
              <h3 class="text-sm font-medium">{gettext("Pinyin")}</h3>
              <span class="text-xs text-base-content/50">{pinyin_mode_label(@settings.pinyin_mode)}</span>
            </div>
            <div
              class="grid grid-cols-3 gap-1 rounded-xl bg-base-200/70 p-1"
              role="group"
              aria-label={gettext("Pinyin mode")}
            >
              <button
                type="button"
                id="pinyin-mode-off"
                phx-click="update_setting"
                phx-value-field="pinyin_mode"
                phx-value-value="off"
                aria-pressed={to_string(@settings.pinyin_mode == "off")}
                class={segment_class(@settings.pinyin_mode == "off")}
              >
                {gettext("Off")}
              </button>
              <button
                type="button"
                id="pinyin-mode-smart"
                phx-click="update_setting"
                phx-value-field="pinyin_mode"
                phx-value-value="smart"
                aria-pressed={to_string(@settings.pinyin_mode == "smart")}
                class={segment_class(@settings.pinyin_mode == "smart")}
              >
                {gettext("Smart")}
              </button>
              <button
                type="button"
                id="pinyin-mode-full"
                phx-click="update_setting"
                phx-value-field="pinyin_mode"
                phx-value-value="full"
                aria-pressed={to_string(@settings.pinyin_mode == "full")}
                class={segment_class(@settings.pinyin_mode == "full")}
              >
                {gettext("Full")}
              </button>
            </div>
          </section>

          <section class="flex items-center justify-between gap-4">
            <div>
              <h3 class="text-sm font-medium">{gettext("Tone colors")}</h3>
              <p class="text-xs text-base-content/50">{gettext("Color words by tone")}</p>
            </div>
            <button
              type="button"
              id="tone-colors-toggle"
              role="switch"
              aria-checked={to_string(@settings.tone_colors)}
              aria-label={gettext("Tone colors")}
              phx-click="update_setting"
              phx-value-field="tone_colors"
              phx-value-value={to_string(!@settings.tone_colors)}
              class={toggle_class(@settings.tone_colors)}
            >
              <span class={toggle_knob_class(@settings.tone_colors)}></span>
            </button>
          </section>

          <section class="flex items-center justify-between gap-4">
            <div>
              <h3 class="text-sm font-medium">{gettext("Show English")}</h3>
              <p class="text-xs text-base-content/50">{gettext("Translation below each sentence")}</p>
            </div>
            <button
              type="button"
              id="show-english-toggle"
              role="switch"
              aria-checked={to_string(@settings.show_english)}
              aria-label={gettext("Show English translation")}
              phx-click="update_setting"
              phx-value-field="show_english"
              phx-value-value={to_string(!@settings.show_english)}
              class={toggle_class(@settings.show_english)}
            >
              <span class={toggle_knob_class(@settings.show_english)}></span>
            </button>
          </section>

          <section class="space-y-2">
            <div class="flex items-center justify-between">
              <h3 class="text-sm font-medium">{gettext("Text size")}</h3>
              <span class="text-xs text-base-content/50">{font_size_label(@settings.font_size)}</span>
            </div>
            <div
              class="grid grid-cols-4 gap-1 rounded-xl bg-base-200/70 p-1"
              role="group"
              aria-label={gettext("Font size")}
            >
              <button
                type="button"
                id="font-size-small"
                phx-click="update_setting"
                phx-value-field="font_size"
                phx-value-value="small"
                aria-pressed={to_string(@settings.font_size == "small")}
                class={segment_class(@settings.font_size == "small")}
              >
                {gettext("S")}
              </button>
              <button
                type="button"
                id="font-size-medium"
                phx-click="update_setting"
                phx-value-field="font_size"
                phx-value-value="medium"
                aria-pressed={to_string(@settings.font_size == "medium")}
                class={segment_class(@settings.font_size == "medium")}
              >
                {gettext("M")}
              </button>
              <button
                type="button"
                id="font-size-large"
                phx-click="update_setting"
                phx-value-field="font_size"
                phx-value-value="large"
                aria-pressed={to_string(@settings.font_size == "large")}
                class={segment_class(@settings.font_size == "large")}
              >
                {gettext("L")}
              </button>
              <button
                type="button"
                id="font-size-xlarge"
                phx-click="update_setting"
                phx-value-field="font_size"
                phx-value-value="xlarge"
                aria-pressed={to_string(@settings.font_size == "xlarge")}
                class={segment_class(@settings.font_size == "xlarge")}
              >
                {gettext("XL")}
              </button>
            </div>
          </section>

          <section class="space-y-2">
            <div class="flex items-center justify-between">
              <h3 class="text-sm font-medium">{gettext("Theme")}</h3>
              <span class="text-xs text-base-content/50">{theme_label(@settings.theme)}</span>
            </div>
            <div
              class="grid grid-cols-3 gap-1 rounded-xl bg-base-200/70 p-1"
              role="group"
              aria-label={gettext("Theme")}
            >
              <button
                type="button"
                id="theme-light"
                phx-click="update_setting"
                phx-value-field="theme"
                phx-value-value="light"
                aria-pressed={to_string(@settings.theme == "light")}
                class={segment_class(@settings.theme == "light")}
              >
                {gettext("Light")}
              </button>
              <button
                type="button"
                id="theme-warm"
                phx-click="update_setting"
                phx-value-field="theme"
                phx-value-value="warm"
                aria-pressed={to_string(@settings.theme == "warm")}
                class={segment_class(@settings.theme == "warm")}
              >
                {gettext("Warm")}
              </button>
              <button
                type="button"
                id="theme-dark"
                phx-click="update_setting"
                phx-value-field="theme"
                phx-value-value="dark"
                aria-pressed={to_string(@settings.theme == "dark")}
                class={segment_class(@settings.theme == "dark")}
              >
                {gettext("Dark")}
              </button>
            </div>
          </section>

          <section class="space-y-2">
            <div class="flex items-center justify-between">
              <h3 class="text-sm font-medium">{gettext("Playback speed")}</h3>
              <span id="settings-speed-label" class="text-xs font-semibold text-primary">
                {ReaderHelpers.format_speed(@settings.playback_speed)}×
              </span>
            </div>
            <div class="flex flex-wrap gap-1.5" role="group" aria-label={gettext("Playback speed")}>
              <button
                :for={speed <- [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]}
                type="button"
                id={"speed-option-#{speed_id(speed)}"}
                phx-click="set_speed"
                phx-value-speed={speed}
                aria-pressed={to_string(speed_close?(@settings.playback_speed, speed))}
                class={pill_class(speed_close?(@settings.playback_speed, speed))}
              >
                {ReaderHelpers.format_speed(speed)}×
              </button>
            </div>
          </section>

          <p
            :if={!@signed_in?}
            id="reader-settings-guest-note"
            class="text-xs leading-relaxed text-base-content/50"
          >
            {gettext("Sign in to save these reading preferences.")}
          </p>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Sticky bottom audio player with play/pause, prev/next sentence, speed,
  progress/time, and the colocated `.ReaderAudio` hook.
  """
  attr :audio_url, :string, default: nil
  attr :has_audio?, :boolean, default: false
  attr :playing?, :boolean, default: false
  attr :current_sentence, :map, default: nil
  attr :sentence_index, :integer, default: 0
  attr :sentence_count, :integer, default: 0
  attr :chapter_index, :integer, default: 0
  attr :chapter_count, :integer, default: 0
  attr :audio_offset_ms, :integer, default: 0
  attr :duration_ms, :integer, default: 0
  attr :settings, :map, required: true

  def audio_player(assigns) do
    ~H"""
    <div
      id="audio-player"
      phx-hook=".ReaderAudio"
      data-audio-url={@audio_url || ""}
      data-has-audio={to_string(@has_audio?)}
      data-playing={to_string(@playing?)}
      data-speed={@settings.playback_speed}
      data-sentence-id={@current_sentence && @current_sentence.id}
      data-sentence-start-ms={@audio_offset_ms}
      data-duration-ms={@duration_ms}
      class="fixed inset-x-0 bottom-[calc(4.75rem+env(safe-area-inset-bottom))] z-20 mx-auto w-full max-w-2xl px-3 sm:px-6"
    >
      <div class="rounded-2xl border border-base-300/70 bg-base-100/95 p-3 shadow-xl backdrop-blur-md">
        <audio id="reader-audio" src={@audio_url} preload="metadata" class="hidden"></audio>

        <div class="flex items-center gap-2 sm:gap-3">
          <button
            type="button"
            id="audio-play-button"
            phx-click="toggle_play"
            disabled={!@has_audio?}
            aria-label={if @playing?, do: gettext("Pause audio"), else: gettext("Play audio")}
            class={[
              "flex size-12 shrink-0 items-center justify-center rounded-full bg-primary text-primary-content shadow-md transition-all duration-150",
              if(@has_audio?,
                do: "hover:brightness-105 active:scale-95",
                else: "cursor-not-allowed opacity-40"
              )
            ]}
          >
            <.icon name={if @playing?, do: "hero-pause", else: "hero-play"} class="size-6" />
          </button>

          <button
            type="button"
            id="audio-prev-button"
            phx-click="prev_sentence"
            disabled={@sentence_index <= 0}
            aria-label={gettext("Previous sentence")}
            class="flex size-10 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30"
          >
            <.icon name="hero-backward" class="size-5" />
          </button>

          <button
            type="button"
            id="audio-next-button"
            phx-click="next_sentence"
            disabled={@sentence_index >= @sentence_count - 1}
            aria-label={gettext("Next sentence")}
            class="flex size-10 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30"
          >
            <.icon name="hero-forward" class="size-5" />
          </button>

          <div class="min-w-0 flex-1">
            <div class="flex items-center justify-between gap-2 text-[0.65rem] font-semibold uppercase tracking-[0.12em] text-base-content/50">
              <span id="audio-chapter-label" class="truncate">
                {gettext("Chapter")} {@chapter_index + 1}/{@chapter_count}
              </span>
              <span id="audio-sentence-label" class="shrink-0 tabular-nums">
                {@sentence_index + 1}/{@sentence_count}
              </span>
            </div>
            <div class="mt-1.5 flex items-center gap-2">
              <span
                id="audio-time-current"
                class="w-8 shrink-0 text-[0.7rem] tabular-nums text-base-content/65"
              >
                0:00
              </span>
              <button
                type="button"
                id="audio-progress"
                aria-label={gettext("Seek within sentence")}
                class="relative h-2 flex-1 cursor-pointer rounded-full bg-base-300/70"
              >
                <span
                  id="audio-progress-fill"
                  class="absolute inset-y-0 left-0 rounded-full bg-primary"
                  style="width: 0%"
                ></span>
              </button>
              <span
                id="audio-time-total"
                class="w-8 shrink-0 text-right text-[0.7rem] tabular-nums text-base-content/65"
              >
                {ReaderHelpers.format_time(@duration_ms)}
              </span>
            </div>
          </div>

          <button
            type="button"
            id="audio-speed-button"
            phx-click="cycle_speed"
            aria-label={gettext("Change playback speed")}
            class="flex min-h-11 min-w-11 shrink-0 items-center justify-center rounded-xl border border-base-300/70 bg-base-200/50 px-2 text-xs font-semibold tabular-nums text-primary transition-colors hover:bg-base-300"
          >
            {ReaderHelpers.format_speed(@settings.playback_speed)}×
          </button>
        </div>

        <p
          :if={!@has_audio?}
          id="audio-missing"
          class="mt-2 text-center text-xs text-base-content/55"
        >
          {gettext("Audio isn't available for this sentence.")}
        </p>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ReaderAudio">
      export default {
        mounted() {
          this.audio = this.el.querySelector("#reader-audio");
          this.currentUrl = "";
          this.currentOffset = 0;
          this.currentSentenceId = "";
          this.endedPushed = false;
          this.lastPlaying = false;
          this.seekToken = 0;
          this.raf = null;
          this.activeTokens = new Set();
          this.unlocked = false;

          this.unlock = () => {
            if (!this.audio || this.unlocked) return;
            // Only mark unlocked once there is actually a source to unlock;
            // otherwise a later gesture should still be able to unlock audio.
            if (!this.audio.src) return;
            this.unlocked = true;
            const wasMuted = this.audio.muted;
            // Preserve the current position (which may be a chapter-audio
            // sentence offset or a first-gesture seek). Never reset to 0.
            const resumeAt = this.audio.currentTime || ((this.currentOffset || 0) / 1000);
            const seekToken = this.seekToken || 0;
            this.audio.muted = true;
            const promise = this.audio.play();
            if (promise && promise.then) {
              promise.then(() => {
                if (this.el.dataset.playing !== "true") {
                  this.audio.pause();
                  if ((this.seekToken || 0) === seekToken) {
                    try { this.audio.currentTime = resumeAt; } catch (_e) {}
                  }
                }
                this.audio.muted = wasMuted;
              }).catch(() => {
                this.audio.muted = wasMuted;
              });
            } else {
              this.audio.muted = wasMuted;
            }
          };

          this.onFirstGesture = () => this.unlock();
          this.onDocGesture = () => this.unlock();

          this.onTimeUpdate = () => this.updatePlaybackUI();
          this.onPlay = () => this.scheduleFrame();
          this.onPause = () => {
            this.stopFrame();
            this.updatePlaybackUI();
          };
          this.onLoadedMetadata = () => this.updatePlaybackUI();
          this.onEnded = () => this.endSentence();

          this.onClick = (e) => {
            const playButton = e.target.closest("#audio-play-button");
            if (playButton && !playButton.disabled && this.audio) {
              if (this.el.dataset.playing === "true") {
                this.audio.pause();
              } else if (this.currentUrl) {
                this.endedPushed = false;
                const promise = this.audio.play();
                if (promise && promise.catch) promise.catch(() => {});
              }
              return;
            }

            const bar = e.target.closest("#audio-progress");
            if (bar && this.audio) {
              const total = this.totalSeconds();
              if (!total || !isFinite(total) || total <= 0) return;
              const rect = bar.getBoundingClientRect();
              const ratio = Math.min(Math.max((e.clientX - rect.left) / rect.width, 0), 1);
              const offsetSec = (this.currentOffset || 0) / 1000;
              this.seekToken = (this.seekToken || 0) + 1;
              try {
                this.audio.currentTime = offsetSec + ratio * total;
              } catch (_e) {}
              this.updatePlaybackUI();
            }
          };

          this.el.addEventListener("pointerdown", this.onFirstGesture);
          this.el.addEventListener("touchstart", this.onFirstGesture, {passive: true});
          this.el.addEventListener("click", this.onClick);
          document.addEventListener("pointerdown", this.onDocGesture, {once: true});

          this.audio.addEventListener("timeupdate", this.onTimeUpdate);
          this.audio.addEventListener("play", this.onPlay);
          this.audio.addEventListener("pause", this.onPause);
          this.audio.addEventListener("loadedmetadata", this.onLoadedMetadata);
          this.audio.addEventListener("ended", this.onEnded);

          this.sync();
        },

        updated() {
          this.sync();
        },

        destroyed() {
          this.stopFrame();
          this.el.removeEventListener("pointerdown", this.onFirstGesture);
          this.el.removeEventListener("touchstart", this.onFirstGesture);
          this.el.removeEventListener("click", this.onClick);
          document.removeEventListener("pointerdown", this.onDocGesture);
          if (this.audio) {
            this.audio.removeEventListener("timeupdate", this.onTimeUpdate);
            this.audio.removeEventListener("play", this.onPlay);
            this.audio.removeEventListener("pause", this.onPause);
            this.audio.removeEventListener("loadedmetadata", this.onLoadedMetadata);
            this.audio.removeEventListener("ended", this.onEnded);
          }
        },

        sync() {
          if (!this.audio) return;

          const data = this.el.dataset;
          const url = data.audioUrl || "";
          const playing = data.playing === "true";
          const speed = parseFloat(data.speed || "1") || 1;
          const offset = parseInt(data.sentenceStartMs || "0", 10) || 0;
          const sentenceId = data.sentenceId || "";

          if (this.currentSentenceId !== sentenceId) {
            this.currentSentenceId = sentenceId;
            this.endedPushed = false;
          }

          if (this.currentUrl !== url) {
            this.currentUrl = url;
            this.currentOffset = offset;
            this.endedPushed = false;
            this.clearActive();

            if (url) {
              this.audio.src = url;
              this.audio.load();
              if (offset > 0) {
                try { this.audio.currentTime = offset / 1000; } catch (_e) {}
              }
            } else {
              this.audio.pause();
              this.audio.removeAttribute("src");
            }

            this.resetProgress();
          } else if (this.currentOffset !== offset) {
            this.currentOffset = offset;
            this.endedPushed = false;
            if (url) {
              try { this.audio.currentTime = offset / 1000; } catch (_e) {}
            }
            this.resetProgress();
          }

          this.audio.playbackRate = speed;
          this.audio.defaultPlaybackRate = speed;

          // Re-arm end-of-sentence handling whenever playback transitions
          // from stopped to playing (replay of the last sentence, deep link
          // restart, etc.).
          const wasPlaying = this.lastPlaying === true;
          this.lastPlaying = playing;
          if (playing && !wasPlaying) {
            this.endedPushed = false;
          }

          if (playing && url) {
            const promise = this.audio.play();
            if (promise && promise.catch) promise.catch(() => {});
          } else if (!playing) {
            this.audio.pause();
          }

          this.updatePlaybackUI();
        },

        totalSeconds() {
          if (!this.audio) return 0;
          const durationMs = parseInt(this.el.dataset.durationMs || "0", 10) || 0;
          if (this.currentOffset > 0) return durationMs / 1000;
          if (isFinite(this.audio.duration) && this.audio.duration > 0) return this.audio.duration;
          return durationMs / 1000;
        },

        resetProgress() {
          const current = this.el.querySelector("#audio-time-current");
          const fill = this.el.querySelector("#audio-progress-fill");
          if (current) current.textContent = "0:00";
          if (fill) fill.style.width = "0%";
        },

        updatePlaybackUI() {
          if (!this.audio) return;
          const data = this.el.dataset;
          const offsetSec = (this.currentOffset || 0) / 1000;
          const total = this.totalSeconds();
          const relative = Math.max(0, Math.min(this.audio.currentTime - offsetSec, total || 0));

          const currentEl = this.el.querySelector("#audio-time-current");
          if (currentEl) currentEl.textContent = this.formatTime(relative);

          const fill = this.el.querySelector("#audio-progress-fill");
          if (fill) {
            const percent = total > 0 ? Math.min(100, (relative / total) * 100) : 0;
            fill.style.width = percent + "%";
          }

          this.highlight(relative * 1000);

          const durationMs = parseInt(data.durationMs || "0", 10) || 0;
          if (
            !this.audio.paused &&
            durationMs > 0 &&
            relative * 1000 >= durationMs
          ) {
            this.audio.pause();
            this.endSentence();
          }
        },

        highlight(relativeMs) {
          const sentenceId = this.el.dataset.sentenceId;
          if (!sentenceId) {
            this.clearActive();
            return;
          }

          const sentenceEl = document.getElementById("sentence-" + sentenceId);
          if (!sentenceEl) {
            this.clearActive();
            return;
          }

          const tokens = sentenceEl.querySelectorAll("[data-token-id]");
          tokens.forEach((tokenEl) => {
            const start = parseInt(tokenEl.dataset.startMs || "", 10);
            const end = parseInt(tokenEl.dataset.endMs || "", 10);
            const active =
              Number.isFinite(start) &&
              Number.isFinite(end) &&
              relativeMs >= start &&
              relativeMs < end;

            if (active) {
              tokenEl.setAttribute("data-active", "true");
              this.activeTokens.add(tokenEl);
            } else if (tokenEl.getAttribute("data-active") === "true") {
              tokenEl.removeAttribute("data-active");
              this.activeTokens.delete(tokenEl);
            }
          });
        },

        clearActive() {
          this.activeTokens.forEach((tokenEl) => tokenEl.removeAttribute("data-active"));
          this.activeTokens.clear();
        },

        endSentence() {
          if (this.endedPushed) return;
          this.endedPushed = true;
          this.stopFrame();
          this.pushEvent("audio_ended", {sentence_id: this.el.dataset.sentenceId || null});
        },

        scheduleFrame() {
          if (this.raf) return;
          const tick = () => {
            if (!this.audio || this.audio.paused) {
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
        },

        formatTime(seconds) {
          if (!isFinite(seconds) || seconds < 0) seconds = 0;
          const total = Math.floor(seconds);
          const minutes = Math.floor(total / 60);
          const secs = total % 60;
          return minutes + ":" + (secs < 10 ? "0" : "") + secs;
        }
      };
    </script>
    """
  end

  defp chapter_label(chapter, index) do
    cond do
      is_binary(chapter.title_en) and chapter.title_en != "" -> chapter.title_en
      is_binary(chapter.title_zh) and chapter.title_zh != "" -> "#{chapter.title_zh}"
      true -> "Chapter #{index + 1}"
    end
  end

  defp status_label("known"), do: "Known"
  defp status_label("learning"), do: "Learning"
  defp status_label("needs_practice"), do: "Needs practice"
  defp status_label(_), do: "Not saved yet"

  defp pinyin_mode_label("off"), do: "No pinyin"
  defp pinyin_mode_label("smart"), do: "Smart"
  defp pinyin_mode_label("full"), do: "Full pinyin"
  defp pinyin_mode_label(_), do: "Smart"

  defp font_size_label("small"), do: "Small"
  defp font_size_label("medium"), do: "Medium"
  defp font_size_label("large"), do: "Large"
  defp font_size_label("xlarge"), do: "Extra large"
  defp font_size_label(_), do: "Medium"

  defp theme_label("light"), do: "Light"
  defp theme_label("warm"), do: "Warm"
  defp theme_label("dark"), do: "Dark"
  defp theme_label(_), do: "Dark"

  defp segment_class(true) do
    "min-h-11 rounded-lg bg-base-100 px-2 py-2 text-xs font-semibold text-base-content shadow-sm transition-all duration-150"
  end

  defp segment_class(false) do
    "min-h-11 rounded-lg px-2 py-2 text-xs font-medium text-base-content/60 transition-colors hover:text-base-content"
  end

  defp toggle_class(true) do
    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full bg-primary transition-colors duration-200"
  end

  defp toggle_class(false) do
    "relative inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full bg-base-300 transition-colors duration-200"
  end

  defp toggle_knob_class(true) do
    "inline-block size-5 translate-x-6 rounded-full bg-primary-content shadow-sm transition-transform duration-200"
  end

  defp toggle_knob_class(false) do
    "inline-block size-5 translate-x-1 rounded-full bg-base-100 shadow-sm transition-transform duration-200"
  end

  defp pill_class(true) do
    "min-h-11 rounded-xl border border-primary bg-primary px-3 py-2 text-xs font-semibold text-primary-content transition-colors"
  end

  defp pill_class(false) do
    "min-h-11 rounded-xl border border-base-300/70 bg-base-200/50 px-3 py-2 text-xs font-medium text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
  end

  defp speed_id(0.5), do: "0-5"
  defp speed_id(0.75), do: "0-75"
  defp speed_id(1.0), do: "1-0"
  defp speed_id(1.25), do: "1-25"
  defp speed_id(1.5), do: "1-5"
  defp speed_id(2.0), do: "2-0"

  defp speed_close?(a, b) when is_number(a) and is_number(b), do: abs(a - b) < 0.001
  defp speed_close?(_, _), do: false
end
