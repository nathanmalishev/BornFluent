defmodule LanguageAppWeb.ReaderComponents do
  @moduledoc """
  Presentational components for the story reader and audio player.

  The chapter tabs own the `.ChapterTabs` scroll hook and the audio player
  owns the colocated `.ReaderAudio` hook. Server-rendered markup exposes all
  controls and chapter-absolute timing attributes so the hook can highlight
  tokens, step word-by-word, and track the active sentence in sync with the
  chapter audio without reloading or re-rendering the sentence tree.
  """
  use LanguageAppWeb, :html

  alias LanguageAppWeb.ReaderHelpers

  @doc "Top reader bar with back link, chapter position, and settings button."
  attr :language, :any, default: nil
  attr :chapter_index, :integer, default: 0
  attr :chapter_count, :integer, default: 0
  attr :show_chapter_nav, :boolean, default: true

  def reader_top_bar(assigns) do
    ~H"""
    <header
      id="reader-top-bar"
      class="sticky top-0 z-30 -mx-3 flex items-center justify-between gap-2 border-b border-base-300/60 bg-base-100/90 px-3 py-2 backdrop-blur-md sm:-mx-5 sm:px-5"
    >
      <.link
        id="reader-back-link"
        navigate={language_path(@language, ~p"/")}
        aria-label={gettext("Back to Library")}
        class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/70 transition-colors hover:bg-base-200/70 hover:text-base-content"
      >
        <.icon name="hero-chevron-left" class="size-5" />
      </.link>

      <div class="flex min-w-0 flex-1 items-center justify-center gap-1">
        <button
          :if={@show_chapter_nav}
          type="button"
          id="chapter-prev-button"
          phx-click="prev_chapter"
          disabled={@chapter_index <= 0}
          aria-label={gettext("Previous chapter")}
          class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30"
        >
          <.icon name="hero-chevron-left" class="size-4" />
        </button>

        <div class="flex min-w-0 flex-col items-center leading-none">
          <span
            id="reader-progress-label"
            class="text-[11px] font-semibold tabular-nums text-base-content/70"
          >
            {if @chapter_count > 0, do: "#{@chapter_index + 1}/#{@chapter_count}", else: "0/0"}
          </span>
          <span
            id="reader-chapter-position"
            class="mt-0.5 whitespace-nowrap text-[9px] font-medium uppercase tracking-[0.12em] text-base-content/45"
          >
            {gettext("Chapter")} {@chapter_index + 1} / {@chapter_count}
          </span>
        </div>

        <button
          :if={@show_chapter_nav}
          type="button"
          id="chapter-next-button"
          phx-click="next_chapter"
          disabled={@chapter_count == 0 or @chapter_index >= @chapter_count - 1}
          aria-label={gettext("Next chapter")}
          class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30"
        >
          <.icon name="hero-chevron-right" class="size-4" />
        </button>
      </div>

      <button
        type="button"
        id="reader-settings-button"
        phx-click="open_settings"
        aria-label={gettext("Reading settings")}
        class="flex size-9 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/60 text-xs font-semibold text-base-content/80 transition-colors hover:bg-base-200 hover:text-base-content"
      >
        Aa
      </button>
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
    <div
      id="chapter-tabs"
      phx-hook=".ChapterTabs"
      role="tablist"
      aria-label={gettext("Chapters")}
      class="flex touch-pan-x snap-x gap-1.5 overflow-x-auto pb-0.5 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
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
          "flex min-h-8 shrink-0 snap-start items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-medium transition-all duration-200",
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
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ChapterTabs">
      export default {
        mounted() {
          this.onClick = (e) => {
            const tab = e.target.closest('[role="tab"]');
            if (!tab) return;
            this.scrollTab(tab);
            window.setTimeout(() => this.scrollActiveTab(), 120);
          };
          this.el.addEventListener("click", this.onClick);
          this.scrollActiveTab();
        },
        updated() {
          this.scrollActiveTab();
        },
        destroyed() {
          this.el.removeEventListener("click", this.onClick);
        },
        scrollActiveTab() {
          this.scrollTab(this.el.querySelector('[aria-selected="true"]'));
        },
        scrollTab(tab) {
          if (!tab) return;
          const containerRect = this.el.getBoundingClientRect();
          const tabRect = tab.getBoundingClientRect();
          const delta = tabRect.left - containerRect.left - (containerRect.width - tabRect.width) / 2;
          if (Math.abs(delta) < 2) return;

          const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
          const target = Math.max(0, this.el.scrollLeft + delta);

          if (typeof this.el.scrollTo === "function") {
            this.el.scrollTo({left: target, behavior: reduced ? "auto" : "smooth"});
          } else {
            this.el.scrollLeft = target;
          }
        }
      };
    </script>
    """
  end

  @doc "Renders the ordered sentences of the current chapter."
  attr :sentences, :list, required: true
  attr :current_sentence_id, :any, default: nil
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil
  attr :id, :string, default: "reader-sentences"

  def sentence_list(assigns) do
    ~H"""
    <div id={@id} class="space-y-2">
      <.sentence_block
        :for={sentence <- @sentences}
        sentence={sentence}
        current?={sentence.id == @current_sentence_id}
        settings={@settings}
        word_statuses={@word_statuses}
        language={@language}
        language_features={@language_features}
      />
    </div>
    """
  end

  attr :sentence, :map, required: true
  attr :current?, :boolean, default: false
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil

  def sentence_block(assigns) do
    ~H"""
    <div
      id={"sentence-#{@sentence.id}"}
      phx-click="play_sentence"
      phx-value-sentence-id={@sentence.id}
      data-sentence-id={@sentence.id}
      data-chapter-id={@sentence.chapter_id}
      data-position={@sentence.position}
      data-speaker={@sentence.speaker || "narrator"}
      data-start-ms={@sentence.start_ms}
      data-end-ms={@sentence.end_ms}
      data-pause-points={Enum.join(Map.get(@sentence, :pause_points, []), ",")}
      data-pause-segments={
        Enum.map_join(
          Map.get(@sentence, :pause_segments, []),
          ",",
          fn segment -> "#{segment.start_ms}:#{segment.end_ms}" end
        )
      }
      data-current={to_string(@current?)}
      class={[
        "-mx-3 cursor-pointer rounded-2xl px-3 py-3 transition-colors duration-200",
        if(@current?,
          do: "bg-base-200/55 ring-1 ring-primary/20",
          else: "hover:bg-base-200/35"
        )
      ]}
    >
      <div
        :if={@sentence.speaker not in [nil, "", "narrator"]}
        id={"sentence-#{@sentence.id}-speaker"}
        class="mb-1.5"
      >
        <span class={[
          "inline-flex items-center rounded-full px-2 py-0.5 font-cjk text-[11px] font-medium tracking-wide",
          ReaderHelpers.speaker_badge_class(@sentence.speaker)
        ]}>
          {@sentence.speaker}
        </span>
      </div>
      <%= if @sentence.has_tokens? do %>
        <div class={[
          "flex flex-wrap items-end gap-x-0.5 gap-y-2",
          ReaderHelpers.font_size_class(@settings.font_size)
        ]}>
          <.sentence_group
            :for={group <- ReaderHelpers.group_segments(@sentence.segments)}
            segments={group}
            sentence_id={@sentence.id}
            settings={@settings}
            word_statuses={@word_statuses}
            language={@language}
            language_features={@language_features}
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

  attr :segments, :list, required: true
  attr :sentence_id, :any, default: nil
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil

  def sentence_group(assigns) do
    ~H"""
    <span class="inline-flex items-end whitespace-nowrap">
      <.sentence_segment
        :for={segment <- @segments}
        segment={segment}
        sentence_id={@sentence_id}
        settings={@settings}
        word_statuses={@word_statuses}
        language={@language}
        language_features={@language_features}
      />
    </span>
    """
  end

  attr :segment, :map, required: true
  attr :sentence_id, :any, default: nil
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil

  def sentence_segment(%{segment: %{type: :token, token: token, surface: surface}} = assigns) do
    assigns =
      assigns
      |> assign(:token, token)
      |> assign(:surface, surface)

    ~H"""
    <.token_span
      token={@token}
      surface={@surface}
      sentence_id={@sentence_id}
      settings={@settings}
      word_statuses={@word_statuses}
      language={@language}
      language_features={@language_features}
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
  attr :sentence_id, :any, default: nil
  attr :settings, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil

  def token_span(assigns) do
    token = assigns.token
    status = Map.get(assigns.word_statuses || %{}, token.entry_id, "new")
    reading_aid = reading_aid_enabled?(assigns)

    show_pinyin =
      reading_aid and
        ReaderHelpers.show_pinyin?(assigns.settings.pinyin_mode, status, token.pinyin)

    tone_class =
      if assigns.settings.tone_colors do
        ReaderHelpers.tone_class(token.tone)
      else
        nil
      end

    assigns =
      assigns
      |> assign(:status, status)
      |> assign(:reading_aid, reading_aid)
      |> assign(:show_pinyin, show_pinyin)
      |> assign(:tone_class, tone_class)

    ~H"""
    <button
      type="button"
      id={"token-#{@token.id}"}
      phx-click="select_token"
      phx-value-token-id={@token.id}
      data-token-id={@token.id}
      data-sentence-id={@sentence_id || @token.sentence_id}
      data-start-ms={@token.start_ms}
      data-end-ms={@token.end_ms}
      data-word-index={@token.word_index}
      data-surface={@token.surface}
      data-tone={if @reading_aid, do: @token.tone, else: nil}
      data-status={@status}
      data-entry-id={@token.entry_id}
      data-card-key={Map.get(@token, :card_key)}
      data-pinyin={if @reading_aid, do: @token.pinyin, else: nil}
      aria-label={@token.surface}
      class={[
        "group relative inline-flex flex-col items-center rounded-lg px-0.5 align-baseline transition-colors duration-150",
        "hover:bg-base-200/80 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/60",
        "data-[active=true]:bg-primary/20 data-[active=true]:ring-1 data-[active=true]:ring-primary/40",
        @status == "known" && "bg-success/10",
        @status == "saved" && "bg-base-300/40",
        @status == "learning" && "bg-primary/10",
        @status == "needs_practice" && "bg-warning/15"
      ]}
    >
      <span
        :if={@reading_aid}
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

  @doc """
  Shared word detail card: headword, reading, HSK badge, definitions, and a
  character/component breakdown for Chinese words.
  """
  attr :card, :map, required: true
  attr :id_prefix, :string, default: nil
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil
  attr :status, :string, default: "new"
  attr :show_status?, :boolean, default: false

  def word_card(assigns) do
    assigns = assign(assigns, :reading_aid, reading_aid_enabled?(assigns))

    ~H"""
    <div class="min-w-0">
      <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <h2
          id={@id_prefix && "#{@id_prefix}-surface"}
          class="font-cjk text-3xl font-semibold leading-tight"
        >
          {@card.surface}
        </h2>
        <span
          :if={@reading_aid}
          id={@id_prefix && "#{@id_prefix}-pinyin"}
          class="text-base text-base-content/65"
        >
          {@card.pinyin}
        </span>
        <span
          :if={@card.hsk_level}
          id={@id_prefix && "#{@id_prefix}-hsk"}
          class="rounded-full bg-primary/15 px-2.5 py-0.5 text-xs font-semibold text-primary"
        >
          {LanguageApp.Languages.level_label(@language || "zh", @card.hsk_level)}
        </span>
        <span
          :if={@show_status? and @status not in [nil, "", "new"]}
          data-word-status={@status}
          class={[
            "rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-[0.1em]",
            status_badge_class(@status)
          ]}
        >
          {status_label(@status)}
        </span>
      </div>

      <div
        id={@id_prefix && "#{@id_prefix}-definitions"}
        class="mt-3 space-y-1 text-sm leading-snug text-base-content/85"
      >
        <p :for={definition <- @card.definitions}>{definition}</p>
        <p
          :if={@card.definitions == []}
          id={@id_prefix && "#{@id_prefix}-no-definition"}
          class="text-base-content/55"
        >
          {gettext("No definition available.")}
        </p>
      </div>

      <.character_breakdown
        :if={@card.chars not in [nil, []]}
        chars={@card.chars}
        id_prefix={@id_prefix}
      />
    </div>
    """
  end

  @doc "Character-by-character breakdown with components, radical, and etymology."
  attr :chars, :list, required: true
  attr :id_prefix, :string, default: nil

  def character_breakdown(assigns) do
    ~H"""
    <div
      id={@id_prefix && "#{@id_prefix}-breakdown"}
      data-character-breakdown="true"
      class="mt-3 rounded-xl bg-base-200/55 p-3"
    >
      <p class="text-[10px] font-semibold uppercase tracking-[0.16em] text-base-content/50">
        {gettext("Characters & components")}
      </p>
      <div class="mt-2 space-y-2.5">
        <div
          :for={{char, index} <- Enum.with_index(@chars)}
          id={@id_prefix && "#{@id_prefix}-char-#{index}"}
          data-breakdown-char={char.char}
          class="rounded-lg border border-base-300/60 bg-base-100/60 p-2.5"
        >
          <div class="flex items-start gap-2.5">
            <span class="font-cjk text-2xl leading-none text-base-content">{char.char}</span>
            <div class="min-w-0 flex-1 space-y-1">
              <div class="flex flex-wrap items-center gap-x-2 gap-y-0.5">
                <span
                  :if={char.pinyin not in [nil, ""]}
                  class="text-sm font-medium text-base-content/80"
                >
                  {char.pinyin}
                </span>
                <span
                  :if={char.radical not in [nil, ""]}
                  class="rounded-full bg-base-200 px-1.5 py-0.5 text-[10px] font-medium text-base-content/55"
                >
                  {gettext("Radical")} {char.radical}
                </span>
                <span
                  :if={char.hsk_level}
                  class="text-[10px] font-semibold uppercase tracking-wide text-primary/70"
                >
                  {LanguageApp.Languages.level_label("zh", char.hsk_level)}
                </span>
              </div>
              <p :if={char.definitions != []} class="text-xs leading-snug text-base-content/65">
                {Enum.join(char.definitions, " · ")}
              </p>
            </div>
          </div>
          <div :if={char.components != []} class="mt-2 flex flex-wrap items-center gap-1">
            <span class="text-[10px] font-medium uppercase tracking-wide text-base-content/40">
              {gettext("Parts")}
            </span>
            <span
              :for={component <- char.components}
              class="inline-flex flex-wrap items-baseline gap-1 rounded-md bg-base-200/80 px-1.5 py-0.5 text-xs text-base-content/75"
            >
              <span class="font-cjk">{component.char}</span>
              <span
                :if={component.pinyin not in [nil, ""]}
                class="text-[10px] text-base-content/45"
              >
                {component.pinyin}
              </span>
              <span
                :if={component.definitions != []}
                data-component-meaning
                class="text-[10px] text-base-content/55"
              >
                {Enum.join(component.definitions, "; ")}
              </span>
            </span>
          </div>
          <p
            :if={char.hint not in [nil, ""]}
            class="mt-1.5 text-[11px] leading-snug text-base-content/50"
          >
            {char.hint}
          </p>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Hidden server-rendered word cards used by the `HoverDictionary` hook to
  render an instant desktop hover popover with no network roundtrip.

  These are plain hidden `<div>`s (not `<template>`s) so LiveView patches their
  contents normally when word statuses or async definitions change; the JS hook
  clones the live node into its floating popover.
  """
  attr :cards, :map, required: true
  attr :word_statuses, :map, default: %{}
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil

  def dictionary_card_store(assigns) do
    assigns =
      assign(
        assigns,
        :ordered_cards,
        assigns.cards |> Map.values() |> Enum.sort_by(& &1.key)
      )

    ~H"""
    <div id="dictionary-card-store" hidden aria-hidden="true">
      <div :for={card <- @ordered_cards} data-dictionary-card={card.key}>
        <div class="space-y-3">
          <.word_card
            card={card}
            language={@language}
            language_features={@language_features}
            status={Map.get(@word_statuses, card.entry_id, "new")}
            show_status?={true}
          />
          <p class="border-t border-base-300/60 pt-2 text-[11px] font-medium text-base-content/40">
            {gettext("Click the word to open details and save it")}
          </p>
        </div>
      </div>
    </div>
    """
  end

  @doc "Bottom sheet with a word's reading, level, definitions, and mark actions."
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil
  attr :word_sheet, :map, required: true
  attr :signed_in?, :boolean, default: false

  def word_sheet(assigns) do
    ~H"""
    <div
      id="word-sheet"
      phx-hook=".WordMarking"
      data-entry-id={@word_sheet.entry_id}
      data-token-id={@word_sheet.token_id}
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

      <div class="relative w-full max-w-2xl overflow-hidden rounded-t-3xl border-t border-base-300/70 bg-base-100 shadow-2xl">
        <div class="mx-auto mb-2 mt-3 h-1 w-10 rounded-full bg-base-300"></div>

        <button
          type="button"
          id="word-sheet-close"
          phx-click="close_word_sheet"
          aria-label={gettext("Close word details")}
          class="absolute right-5 top-5 z-10 flex size-10 shrink-0 items-center justify-center rounded-full bg-base-200/70 text-base-content/70 transition-colors hover:bg-base-300 hover:text-base-content"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>

        <div
          data-word-sheet-scroll
          class="max-h-[calc(85dvh-2.5rem)] overflow-y-auto overscroll-contain px-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] pt-1"
        >
          <div class="pr-11">
            <.word_card
              card={@word_sheet}
              id_prefix="word-sheet"
              language={@language}
              language_features={@language_features}
              status={@word_sheet.status}
            />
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
                  data-mark-word-status="learning"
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
                  data-mark-word-status="known"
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
                  data-mark-word-status="needs_practice"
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
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".WordMarking">
      export default {
        mounted() {
          this.onClick = (e) => {
            if (!e.target || !e.target.closest) return;
            const button = e.target.closest("[data-mark-word-status]");
            if (!button || !this.el.contains(button) || button.disabled) return;
            const status = button.dataset.markWordStatus;
            if (!status) return;

            e.stopPropagation();
            this.applyStatus(status);
            this.pushEvent("mark_word", {status: status});
          };

          this.el.addEventListener("click", this.onClick);
        },

        destroyed() {
          if (this.onClick) this.el.removeEventListener("click", this.onClick);
        },

        applyStatus(status) {
          this.updateButtons(status);
          this.updateStatusLabel(status);
          this.updateTokens(status);
        },

        updateButtons(status) {
          const base = "min-h-11 rounded-xl border px-2 py-2 text-xs font-semibold transition-colors duration-150";
          const inactive = "border-base-300 bg-base-200/60 text-base-content/75 hover:bg-base-300 hover:text-base-content";
          const active = {
            learning: "border-primary bg-primary text-primary-content",
            known: "border-success bg-success text-success-content",
            needs_practice: "border-warning bg-warning text-warning-content"
          };
          const buttons = [
            ["learning", "mark-learning-button"],
            ["known", "mark-known-button"],
            ["needs_practice", "mark-needs-practice-button"]
          ];

          buttons.forEach(([value, id]) => {
            const el = document.getElementById(id);
            if (!el) return;
            const selected = value === status;
            el.setAttribute("aria-pressed", selected ? "true" : "false");
            el.className = base + " " + (selected ? active[value] : inactive);
          });
        },

        updateStatusLabel(status) {
          const label = document.getElementById("word-sheet-status");
          if (!label) return;
          const labels = {
            learning: "Learning",
            known: "Known",
            needs_practice: "Needs practice",
            saved: "Saved"
          };
          label.textContent = labels[status] || "Not saved yet";
        },

        updateTokens(status) {
          const entryId = this.el.dataset.entryId || "";
          const tokenId = this.el.dataset.tokenId || "";
          let tokens = [];

          if (entryId) {
            tokens = Array.from(document.querySelectorAll("[data-token-id][data-status]")).filter(
              (el) => el.dataset.entryId === entryId
            );
          }

          if (tokens.length === 0 && tokenId) {
            const token = document.getElementById("token-" + tokenId);
            if (token) tokens = [token];
          }

          tokens.forEach((token) => this.updateToken(token, status));
        },

        updateToken(token, status) {
          const tintClasses = ["bg-success/10", "bg-base-300/40", "bg-primary/10", "bg-warning/15"];
          const tints = {
            known: "bg-success/10",
            saved: "bg-base-300/40",
            learning: "bg-primary/10",
            needs_practice: "bg-warning/15"
          };

          token.classList.remove(...tintClasses);
          if (tints[status]) token.classList.add(tints[status]);
          token.dataset.status = status;

          const pinyinEl = document.getElementById(token.id + "-pinyin");
          if (!pinyinEl) return;

          const page = document.getElementById("reader-page");
          const mode = page ? page.dataset.pinyinMode : "smart";
          const pinyin = token.dataset.pinyin || "";
          let showPinyin = false;

          if (mode === "full") {
            showPinyin = pinyin !== "";
          } else if (mode === "smart") {
            showPinyin = pinyin !== "" && status !== "known";
          }

          pinyinEl.textContent = showPinyin ? pinyin : "";
          pinyinEl.setAttribute("aria-hidden", showPinyin ? "false" : "true");
          pinyinEl.classList.toggle("opacity-100", showPinyin);
          pinyinEl.classList.toggle("opacity-0", !showPinyin);
          pinyinEl.classList.toggle("select-none", !showPinyin);
        }
      };
    </script>
    """
  end

  @doc "Reader settings bottom sheet."
  attr :settings, :map, required: true
  attr :language, :any, default: nil
  attr :language_features, :map, default: nil
  attr :signed_in?, :boolean, default: false
  attr :shadow_pause_custom?, :boolean, default: false
  attr :repeat_pause_custom?, :boolean, default: false

  def settings_sheet(assigns) do
    assigns = assign(assigns, :reading_aid, reading_aid_enabled?(assigns))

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
          <section :if={@reading_aid} class="space-y-2">
            <div class="flex items-center justify-between">
              <h3 class="text-sm font-medium">{reading_aid_label(@language)}</h3>
              <span class="text-xs text-base-content/50">
                {pinyin_mode_label(@settings.pinyin_mode, @language)}
              </span>
            </div>
            <div
              class="grid grid-cols-3 gap-1 rounded-xl bg-base-200/70 p-1"
              role="group"
              aria-label={"#{reading_aid_label(@language)} mode"}
            >
              <button
                type="button"
                id="pinyin-mode-off"
                phx-click={pinyin_option_js("pinyin-mode-off")}
                phx-value-field="pinyin_mode"
                phx-value-setting="off"
                aria-pressed={to_string(@settings.pinyin_mode == "off")}
                class={segment_class(@settings.pinyin_mode == "off")}
              >
                {gettext("Off")}
              </button>
              <button
                type="button"
                id="pinyin-mode-smart"
                phx-click={pinyin_option_js("pinyin-mode-smart")}
                phx-value-field="pinyin_mode"
                phx-value-setting="smart"
                aria-pressed={to_string(@settings.pinyin_mode == "smart")}
                class={segment_class(@settings.pinyin_mode == "smart")}
              >
                {gettext("Smart")}
              </button>
              <button
                type="button"
                id="pinyin-mode-full"
                phx-click={pinyin_option_js("pinyin-mode-full")}
                phx-value-field="pinyin_mode"
                phx-value-setting="full"
                aria-pressed={to_string(@settings.pinyin_mode == "full")}
                class={segment_class(@settings.pinyin_mode == "full")}
              >
                {gettext("Full")}
              </button>
            </div>
          </section>

          <section
            :if={LanguageApp.Languages.tones?(@language || "zh")}
            class="flex items-center justify-between gap-4"
          >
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
              phx-click={toggle_setting_js("tone-colors-toggle", "data-tone-colors")}
              phx-value-field="tone_colors"
              phx-value-setting="toggle"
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
              phx-click={toggle_setting_js("show-english-toggle", "data-show-english")}
              phx-value-field="show_english"
              phx-value-setting="toggle"
              class={toggle_class(@settings.show_english)}
            >
              <span class={toggle_knob_class(@settings.show_english)}></span>
            </button>
          </section>

          <section class="flex items-center justify-between gap-4">
            <div>
              <h3 class="text-sm font-medium">{gettext("Auto-scroll")}</h3>
              <p class="text-xs text-base-content/50">
                {gettext("Follow the highlighted word while audio plays")}
              </p>
            </div>
            <button
              type="button"
              id="auto-scroll-toggle"
              role="switch"
              aria-checked={to_string(@settings.auto_scroll)}
              aria-label={gettext("Auto-scroll while playing")}
              phx-click={toggle_setting_js("auto-scroll-toggle", "data-auto-scroll", "#audio-player")}
              phx-value-field="auto_scroll"
              phx-value-setting="toggle"
              class={toggle_class(@settings.auto_scroll)}
            >
              <span class={toggle_knob_class(@settings.auto_scroll)}></span>
            </button>
          </section>

          <section class="flex items-center justify-between gap-4">
            <div>
              <h3 class="text-sm font-medium">{gettext("Whole story")}</h3>
              <p class="text-xs text-base-content/50">
                {gettext("Read all chapters together and play straight through")}
              </p>
            </div>
            <button
              type="button"
              id="continuous-reading-toggle"
              role="switch"
              aria-checked={to_string(@settings.continuous_reading)}
              aria-label={gettext("Read whole story on one page")}
              phx-click={toggle_setting_js("continuous-reading-toggle", "data-continuous-reading")}
              phx-value-field="continuous_reading"
              phx-value-setting="toggle"
              class={toggle_class(@settings.continuous_reading)}
            >
              <span class={toggle_knob_class(@settings.continuous_reading)}></span>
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
                phx-click={font_size_option_js("font-size-small")}
                phx-value-field="font_size"
                phx-value-setting="small"
                aria-pressed={to_string(@settings.font_size == "small")}
                class={segment_class(@settings.font_size == "small")}
              >
                {gettext("S")}
              </button>
              <button
                type="button"
                id="font-size-medium"
                phx-click={font_size_option_js("font-size-medium")}
                phx-value-field="font_size"
                phx-value-setting="medium"
                aria-pressed={to_string(@settings.font_size == "medium")}
                class={segment_class(@settings.font_size == "medium")}
              >
                {gettext("M")}
              </button>
              <button
                type="button"
                id="font-size-large"
                phx-click={font_size_option_js("font-size-large")}
                phx-value-field="font_size"
                phx-value-setting="large"
                aria-pressed={to_string(@settings.font_size == "large")}
                class={segment_class(@settings.font_size == "large")}
              >
                {gettext("L")}
              </button>
              <button
                type="button"
                id="font-size-xlarge"
                phx-click={font_size_option_js("font-size-xlarge")}
                phx-value-field="font_size"
                phx-value-setting="xlarge"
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
                phx-click={theme_option_js("theme-light")}
                data-phx-theme="light"
                phx-value-field="theme"
                phx-value-setting="light"
                aria-pressed={to_string(@settings.theme == "light")}
                class={segment_class(@settings.theme == "light")}
              >
                {gettext("White")}
              </button>
              <button
                type="button"
                id="theme-warm"
                phx-click={theme_option_js("theme-warm")}
                data-phx-theme="warm"
                phx-value-field="theme"
                phx-value-setting="warm"
                aria-pressed={to_string(@settings.theme == "warm")}
                class={segment_class(@settings.theme == "warm")}
              >
                {gettext("Warm")}
              </button>
              <button
                type="button"
                id="theme-dark"
                phx-click={theme_option_js("theme-dark")}
                data-phx-theme="dark"
                phx-value-field="theme"
                phx-value-setting="dark"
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
                phx-click={speed_option_js("speed-option-#{speed_id(speed)}")}
                phx-value-speed={speed}
                aria-pressed={to_string(speed_close?(@settings.playback_speed, speed))}
                class={pill_class(speed_close?(@settings.playback_speed, speed))}
              >
                {ReaderHelpers.format_speed(speed)}×
              </button>
            </div>
          </section>

          <section class="space-y-3">
            <div class="flex items-center justify-between gap-4">
              <div>
                <h3 class="text-sm font-medium">{gettext("Repeat sentence")}</h3>
                <p class="text-xs text-base-content/50">
                  {gettext("Play each sentence twice before moving on")}
                </p>
              </div>
              <button
                type="button"
                id="repeat-sentence-toggle"
                role="switch"
                aria-checked={to_string(@settings.repeat_sentence)}
                aria-label={gettext("Repeat sentence")}
                phx-click={
                  toggle_setting_js(
                    "repeat-sentence-toggle",
                    "data-repeat-sentence",
                    "#audio-player"
                  )
                }
                phx-value-field="repeat_sentence"
                phx-value-setting="toggle"
                class={toggle_class(@settings.repeat_sentence)}
              >
                <span class={toggle_knob_class(@settings.repeat_sentence)}></span>
              </button>
            </div>

            <div :if={@settings.repeat_sentence} id="repeat-pause-controls" class="space-y-2">
              <div class="flex items-center justify-between gap-3">
                <label for="repeat-pause-seconds" class="text-xs font-medium text-base-content/65">
                  {gettext("Pause before repeat")}
                </label>
                <span id="settings-repeat-pause-label" class="text-xs font-semibold text-primary">
                  {ReaderHelpers.format_pause_seconds(@settings.repeat_pause_seconds)}
                </span>
              </div>
              <div
                class="flex flex-wrap gap-1.5"
                role="group"
                aria-label={gettext("Pause before repeating each sentence")}
              >
                <button
                  :for={seconds <- ReaderHelpers.shadow_pause_presets()}
                  type="button"
                  id={"repeat-pause-option-#{pause_id(seconds)}"}
                  phx-click={repeat_pause_option_js("repeat-pause-option-#{pause_id(seconds)}")}
                  phx-value-preset="true"
                  phx-value-seconds={seconds}
                  aria-pressed={
                    to_string(
                      not @repeat_pause_custom? and
                        speed_close?(@settings.repeat_pause_seconds, seconds)
                    )
                  }
                  class={
                    pill_class(
                      not @repeat_pause_custom? and
                        speed_close?(@settings.repeat_pause_seconds, seconds)
                    )
                  }
                >
                  {ReaderHelpers.format_speed(seconds)}s
                </button>
                <button
                  type="button"
                  id="repeat-pause-option-custom"
                  phx-click={repeat_pause_option_js("repeat-pause-option-custom")}
                  phx-value-custom="true"
                  aria-pressed={to_string(@repeat_pause_custom?)}
                  class={pill_class(@repeat_pause_custom?)}
                >
                  {gettext("Custom")}
                </button>
              </div>
              <form
                :if={@repeat_pause_custom?}
                id="repeat-pause-form"
                phx-change="set_repeat_pause"
                phx-submit="set_repeat_pause"
              >
                <input
                  type="number"
                  id="repeat-pause-seconds"
                  name="seconds"
                  value={ReaderHelpers.format_speed(@settings.repeat_pause_seconds)}
                  min="1"
                  max="30"
                  step="any"
                  inputmode="decimal"
                  aria-label={gettext("Custom pause before repeat in seconds")}
                  class="w-full input min-h-11 bg-base-100/60 font-medium tabular-nums"
                />
              </form>
            </div>
          </section>

          <section class="space-y-3">
            <div class="flex items-center justify-between gap-4">
              <div>
                <h3 class="text-sm font-medium">{gettext("Shadow reading")}</h3>
                <p class="text-xs text-base-content/50">
                  {gettext("Pause after each sentence so you can say it aloud")}
                </p>
              </div>
              <button
                type="button"
                id="shadow-reading-toggle"
                role="switch"
                aria-checked={to_string(@settings.shadow_reading)}
                aria-label={gettext("Shadow reading")}
                phx-click={
                  toggle_setting_js("shadow-reading-toggle", "data-shadow-reading", "#audio-player")
                }
                phx-value-field="shadow_reading"
                phx-value-setting="toggle"
                class={toggle_class(@settings.shadow_reading)}
              >
                <span class={toggle_knob_class(@settings.shadow_reading)}></span>
              </button>
            </div>

            <div :if={@settings.shadow_reading} id="shadow-pause-controls" class="space-y-2">
              <div class="flex items-center justify-between gap-3">
                <label for="shadow-pause-seconds" class="text-xs font-medium text-base-content/65">
                  {gettext("Pause length")}
                </label>
                <span id="settings-shadow-pause-label" class="text-xs font-semibold text-primary">
                  {ReaderHelpers.format_pause_seconds(@settings.shadow_pause_seconds)}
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
                  id={"shadow-pause-option-#{pause_id(seconds)}"}
                  phx-click={shadow_pause_option_js("shadow-pause-option-#{pause_id(seconds)}")}
                  phx-value-preset="true"
                  phx-value-seconds={seconds}
                  aria-pressed={
                    to_string(
                      not @shadow_pause_custom? and
                        speed_close?(@settings.shadow_pause_seconds, seconds)
                    )
                  }
                  class={
                    pill_class(
                      not @shadow_pause_custom? and
                        speed_close?(@settings.shadow_pause_seconds, seconds)
                    )
                  }
                >
                  {ReaderHelpers.format_speed(seconds)}s
                </button>
                <button
                  type="button"
                  id="shadow-pause-option-custom"
                  phx-click={shadow_pause_option_js("shadow-pause-option-custom")}
                  phx-value-custom="true"
                  aria-pressed={to_string(@shadow_pause_custom?)}
                  class={pill_class(@shadow_pause_custom?)}
                >
                  {gettext("Custom")}
                </button>
              </div>
              <form
                :if={@shadow_pause_custom?}
                id="shadow-pause-form"
                phx-change="set_shadow_pause"
                phx-submit="set_shadow_pause"
              >
                <input
                  type="number"
                  id="shadow-pause-seconds"
                  name="seconds"
                  value={ReaderHelpers.format_speed(@settings.shadow_pause_seconds)}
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
  Sticky bottom whole-chapter audio player with play/pause, word-by-word
  stepping, word timer/progress, speed, and the colocated `.ReaderAudio` hook.
  """
  attr :audio_url, :string, default: nil
  attr :has_audio?, :boolean, default: false
  attr :playing?, :boolean, default: false
  attr :chapter_id, :any, default: nil
  attr :chapter_index, :integer, default: 0
  attr :chapter_count, :integer, default: 0
  attr :word_count, :integer, default: 0
  attr :current_word_index, :integer, default: 0
  attr :current_word_surface, :string, default: "—"
  attr :seek_ms, :integer, default: 0
  attr :seek_request, :integer, default: 0
  attr :duration_ms, :integer, default: 0
  attr :can_step_prev?, :boolean, default: false
  attr :can_step_next?, :boolean, default: false
  attr :settings, :map, required: true

  def audio_player(assigns) do
    assigns =
      assign(
        assigns,
        :progress_style,
        word_progress_style(assigns.current_word_index, assigns.word_count)
      )

    ~H"""
    <div
      id="audio-player"
      phx-hook=".ReaderAudio"
      data-audio-url={@audio_url || ""}
      data-chapter-id={@chapter_id}
      data-chapter-index={@chapter_index}
      data-chapter-count={@chapter_count}
      data-has-audio={to_string(@has_audio?)}
      data-playing={to_string(@playing?)}
      data-speed={@settings.playback_speed}
      data-seek-ms={@seek_ms}
      data-seek-request={@seek_request}
      data-auto-scroll={to_string(@settings.auto_scroll)}
      data-continuous-reading={to_string(@settings.continuous_reading)}
      data-can-step-prev={to_string(@can_step_prev?)}
      data-can-step-next={to_string(@can_step_next?)}
      data-shadow-reading={to_string(@settings.shadow_reading)}
      data-shadow-pause-seconds={@settings.shadow_pause_seconds}
      data-repeat-sentence={to_string(@settings.repeat_sentence)}
      data-repeat-pause-seconds={@settings.repeat_pause_seconds}
      data-duration-ms={@duration_ms}
      class="fixed inset-x-0 bottom-[max(0.4rem,env(safe-area-inset-bottom))] z-20 mx-auto w-full max-w-2xl px-2.5 sm:px-5"
    >
      <div class="relative rounded-2xl border border-base-300/70 bg-base-100/95 p-3 shadow-xl backdrop-blur-md">
        <audio id="reader-audio" src={@audio_url} preload="metadata" class="hidden"></audio>

        <div class="flex items-center gap-1 sm:gap-2">
          <button
            type="button"
            id="audio-play-button"
            phx-click="toggle_play"
            disabled={!@has_audio?}
            aria-label={if @playing?, do: gettext("Pause audio"), else: gettext("Play audio")}
            class={[
              "flex size-11 shrink-0 items-center justify-center rounded-full bg-primary text-primary-content shadow-md transition-all duration-150 sm:size-12",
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
            id="audio-prev-10-button"
            disabled={!@has_audio? or @word_count == 0}
            aria-label={gettext("Previous line")}
            class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-10"
          >
            <.icon name="hero-chevron-double-left" class="size-4" />
          </button>

          <button
            type="button"
            id="audio-prev-button"
            disabled={!@has_audio? or @word_count == 0}
            aria-label={gettext("Previous word")}
            class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-10"
          >
            <.icon name="hero-chevron-left" class="size-5" />
          </button>

          <button
            type="button"
            id="audio-next-button"
            disabled={!@has_audio? or @word_count == 0}
            aria-label={gettext("Next word")}
            class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-10"
          >
            <.icon name="hero-chevron-right" class="size-5" />
          </button>

          <button
            type="button"
            id="audio-next-10-button"
            disabled={!@has_audio? or @word_count == 0}
            aria-label={gettext("Next line")}
            class="flex size-9 shrink-0 items-center justify-center rounded-full text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content disabled:cursor-not-allowed disabled:opacity-30 sm:size-10"
          >
            <.icon name="hero-chevron-double-right" class="size-4" />
          </button>

          <div class="ml-auto flex shrink-0 items-center gap-1 sm:gap-1.5">
            <button
              type="button"
              id="audio-speed-button"
              phx-click={audio_speed_menu_js()}
              aria-label={gettext("Change playback speed")}
              aria-expanded="false"
              aria-controls="audio-speed-menu"
              class="flex min-h-11 min-w-11 shrink-0 items-center justify-center rounded-xl border border-base-300/70 bg-base-200/50 px-2 text-xs font-semibold tabular-nums text-primary transition-colors hover:bg-base-300"
            >
              {ReaderHelpers.format_speed(@settings.playback_speed)}×
            </button>

            <button
              type="button"
              id="audio-translate-button"
              phx-click={audio_translate_toggle_js()}
              phx-value-field="show_english"
              phx-value-setting="toggle"
              aria-label={gettext("Toggle English translation")}
              aria-pressed={to_string(@settings.show_english)}
              title={gettext("Toggle English translation")}
              class={[
                "flex min-h-11 min-w-11 shrink-0 items-center justify-center rounded-xl border p-1.5 transition-all duration-150 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                translate_button_class(@settings.show_english)
              ]}
            >
              <img
                src={~p"/images/logo-mark.svg"}
                alt=""
                width="28"
                height="28"
                class={[
                  "size-7 rounded-[22%] shadow-sm transition-opacity duration-150",
                  if(@settings.show_english, do: "opacity-100", else: "opacity-60 grayscale")
                ]}
              />
            </button>
          </div>
        </div>

        <div
          id="audio-speed-menu"
          role="group"
          aria-label={gettext("Playback speed")}
          class="absolute bottom-full right-2 z-30 mb-2 hidden"
        >
          <div class="grid grid-cols-3 gap-1 rounded-2xl border border-base-300/70 bg-base-100/95 p-1.5 shadow-2xl backdrop-blur-md">
            <button
              :for={speed <- [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]}
              type="button"
              id={"audio-speed-option-#{speed_id(speed)}"}
              phx-click={audio_speed_option_js()}
              phx-value-speed={speed}
              aria-pressed={to_string(speed_close?(@settings.playback_speed, speed))}
              class={[pill_class(speed_close?(@settings.playback_speed, speed)), "w-full"]}
            >
              {ReaderHelpers.format_speed(speed)}×
            </button>
          </div>
        </div>

        <div class="mt-2">
          <div class="flex items-center justify-between gap-2 text-[0.65rem] font-semibold uppercase tracking-[0.12em] text-base-content/50">
            <span class="flex min-w-0 items-center gap-1.5">
              <span id="audio-chapter-label" class="truncate">
                {gettext("Chapter")} {@chapter_index + 1}/{@chapter_count}
              </span>
              <span
                id="audio-shadow-status"
                class="hidden shrink-0 rounded-full bg-primary/15 px-1.5 py-0.5 text-[0.6rem] font-semibold uppercase tracking-wide text-primary"
              ></span>
            </span>
            <span id="audio-word-label" class="shrink-0 tabular-nums"><span id="audio-word-current">{@current_word_index}</span>
            / <span id="audio-word-total">{@word_count}</span></span>
          </div>

          <p
            id="audio-current-word"
            class="mt-0.5 truncate font-cjk text-sm font-medium leading-tight text-base-content/80"
          >
            {@current_word_surface}
          </p>

          <div class="mt-1.5 flex items-center gap-2">
            <button
              type="button"
              id="audio-progress"
              disabled={!@has_audio? or @word_count == 0}
              aria-label={gettext("Seek by word")}
              class="relative flex h-6 flex-1 cursor-pointer items-center disabled:cursor-not-allowed disabled:opacity-40"
            >
              <span class="relative block h-2 w-full rounded-full bg-base-300/70">
                <span
                  id="audio-progress-fill"
                  class="absolute inset-y-0 left-0 rounded-full bg-primary"
                  style={@progress_style}
                ></span>
              </span>
            </button>
          </div>
        </div>

        <p
          :if={!@has_audio?}
          id="audio-missing"
          class="mt-2 text-center text-xs text-base-content/55"
        >
          {gettext("Audio isn't available for this chapter.")}
        </p>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ReaderAudio">
      export default {
        mounted() {
          this.audio = this.el.querySelector("#reader-audio");
          this.currentUrl = "";
          this.currentChapterId = "";
          this.endedPushed = false;
          this.lastPlaying = false;
          this.seekToken = 0;
          this.lastSeekRequest = 0;
          this.raf = null;
          this.timeline = [];
          this.activeIndex = -1;
          this.activeTokenEl = null;
          this.lastAutoScrolledToken = null;
          this.unlocked = false;
          this.lastSentenceId = "";
          this.lastSentencePushAt = 0;
          this.pendingSentenceId = null;
          this.sentenceTimer = null;
          this.pendingSeekMs = null;
          this.userSeeked = false;
          this.pausePoints = [];
          this.sentences = [];
          this.lastShadowMs = null;
          this.shadowPaused = false;
          this.shadowPausedPointId = null;
          this.shadowPausedAction = null;
          this.shadowPausedPoint = null;
          this.repeatedPointIds = new Set();
          this.shadowDurationMs = 0;
          this.shadowPauseEndsAt = 0;
          this.shadowResumeTimer = null;
          this.shadowCountdownTimer = null;

          this.unlock = () => {
            if (!this.audio || this.unlocked) return;
            if (!this.audio.src) return;
            this.unlocked = true;
            const wasMuted = this.audio.muted;
            const resumeAt = this.audio.currentTime || 0;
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
          this.onPlay = () => {
            this.lastShadowMs = this.currentTimeMs();
            this.scheduleFrame();
            this.updatePlaybackUI();
          };
          this.onPause = () => {
            this.lastShadowMs = null;
            this.stopFrame();
            this.updatePlaybackUI();
          };
          this.onLoadedMetadata = () => {
            if (this.pendingSeekMs !== null && this.audio) {
              const ms = this.pendingSeekMs;
              this.pendingSeekMs = null;
              try { this.audio.currentTime = Math.max(0, ms) / 1000; } catch (_e) {}
            }
            this.updatePlaybackUI(true);
          };
          this.onEnded = () => this.endChapter();
          this.onClick = (e) => this.handleClick(e);
          this.onResize = () => this.refreshPausePoints();

          this.el.addEventListener("pointerdown", this.onFirstGesture);
          this.el.addEventListener("touchstart", this.onFirstGesture, {passive: true});
          this.el.addEventListener("click", this.onClick);
          window.addEventListener("resize", this.onResize);
          document.addEventListener("pointerdown", this.onDocGesture, {once: true});

          this.audio.addEventListener("timeupdate", this.onTimeUpdate);
          this.audio.addEventListener("play", this.onPlay);
          this.audio.addEventListener("pause", this.onPause);
          this.audio.addEventListener("loadedmetadata", this.onLoadedMetadata);
          this.audio.addEventListener("ended", this.onEnded);

          this.sync();

          if (document.fonts && document.fonts.ready && document.fonts.ready.then) {
            document.fonts.ready.then(() => this.refreshPausePoints()).catch(() => {});
          }
        },

        updated() {
          this.sync();
        },

        destroyed() {
          this.stopFrame();
          this.cancelShadowPause(false);
          this.cancelSentencePush();
          this.el.removeEventListener("pointerdown", this.onFirstGesture);
          this.el.removeEventListener("touchstart", this.onFirstGesture);
          this.el.removeEventListener("click", this.onClick);
          window.removeEventListener("resize", this.onResize);
          document.removeEventListener("pointerdown", this.onDocGesture);
          if (this.audio) {
            this.audio.removeEventListener("timeupdate", this.onTimeUpdate);
            this.audio.removeEventListener("play", this.onPlay);
            this.audio.removeEventListener("pause", this.onPause);
            this.audio.removeEventListener("loadedmetadata", this.onLoadedMetadata);
            this.audio.removeEventListener("ended", this.onEnded);
          }
        },

        handleClick(e) {
          if (!this.audio) return;

          const playButton = e.target.closest("#audio-play-button");
          if (playButton) {
            if (playButton.disabled) return;
            if (this.el.dataset.playing === "true") {
              this.cancelShadowPause(false);
              this.audio.pause();
            } else if (this.currentUrl) {
              this.endedPushed = false;
              this.seekToken = (this.seekToken || 0) + 1;
              if (this.audio.ended) {
                try { this.audio.currentTime = 0; } catch (_e) {}
                this.resetShadowPause();
              }
              const promise = this.audio.play();
              if (promise && promise.catch) promise.catch(() => {});
            }
            return;
          }

          const prevLineButton = e.target.closest("#audio-prev-10-button");
          if (prevLineButton) {
            if (prevLineButton.disabled) return;
            this.stepLine(-1);
            return;
          }

          const prevButton = e.target.closest("#audio-prev-button");
          if (prevButton) {
            if (prevButton.disabled) return;
            const playing = this.el.dataset.playing === "true";
            this.stepWords(playing ? -2 : -1);
            return;
          }

          const nextButton = e.target.closest("#audio-next-button");
          if (nextButton) {
            if (nextButton.disabled) return;
            this.stepWords(1);
            return;
          }

          const nextLineButton = e.target.closest("#audio-next-10-button");
          if (nextLineButton) {
            if (nextLineButton.disabled) return;
            this.stepLine(1);
            return;
          }

          const bar = e.target.closest("#audio-progress");
          if (bar) {
            if (bar.disabled || !this.currentUrl || this.timeline.length === 0) return;
            const rect = bar.getBoundingClientRect();
            if (rect.width <= 0) return;
            const ratio = Math.min(Math.max((e.clientX - rect.left) / rect.width, 0), 1);
            const idx = Math.min(
              this.timeline.length - 1,
              Math.max(0, Math.floor(ratio * this.timeline.length))
            );
            this.seekToMs(this.timeline[idx].startMs);
          }
        },

        sync() {
          if (!this.audio) return;

          const data = this.el.dataset;
          const url = data.audioUrl || "";
          const chapterId = data.chapterId || "";
          const playing = data.playing === "true";
          const speed = parseFloat(data.speed || "1") || 1;
          const seekRequest = parseInt(data.seekRequest || "0", 10) || 0;
          const seekMs = parseInt(data.seekMs || "0", 10) || 0;
          const shadowEnabled = data.shadowReading === "true";
          const repeatEnabled = data.repeatSentence === "true";
          const urlChanged = this.currentUrl !== url || this.currentChapterId !== chapterId;

          if (urlChanged) {
            this.currentUrl = url;
            this.currentChapterId = chapterId;
            this.endedPushed = false;
            this.userSeeked = false;
            this.activeIndex = -1;
            this.clearActive();
            this.lastAutoScrolledToken = null;
            this.cancelSentencePush();
            this.resetShadowPause();
            this.shadowPausedPointId = null;
            this.repeatedPointIds.clear();
            this.lastSeekRequest = seekRequest;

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
          }

          this.refreshTimeline();
          this.refreshPausePoints();
          this.refreshSentences();

          const serverSentenceId = this.serverSentenceId();
          if (urlChanged) {
            this.lastSentenceId = serverSentenceId;
          } else if (serverSentenceId && this.pendingSentenceId === null) {
            this.lastSentenceId = serverSentenceId;
          }

          if (!urlChanged && seekRequest !== this.lastSeekRequest) {
            this.lastSeekRequest = seekRequest;
            if (url) {
              this.userSeeked = true;
              this.applySeek(seekMs);
              this.updatePlaybackUI(true);
              this.userSeeked = false;
            }
          }

          this.audio.playbackRate = speed;
          this.audio.defaultPlaybackRate = speed;

          if (this.shadowPaused) {
            const action = this.shadowPausedAction || "resume";
            const shouldCancel =
              action === "repeat"
                ? !repeatEnabled || !playing
                : !shadowEnabled || !playing;
            if (shouldCancel) this.cancelShadowPause(false);
          }

          const wasPlaying = this.lastPlaying === true;
          this.lastPlaying = playing;
          if (playing && !wasPlaying) {
            this.endedPushed = false;
            this.lastAutoScrolledToken = null;
            this.lastShadowMs = null;
          }

          if (playing && url) {
            if (!wasPlaying) {
              const duration = this.audio.duration;
              if (
                this.audio.ended ||
                (isFinite(duration) && duration > 0 && this.audio.currentTime >= duration - 0.05)
              ) {
                try { this.audio.currentTime = 0; } catch (_e) {}
                this.resetShadowPause();
                this.shadowPausedPointId = null;
                this.repeatedPointIds.clear();
              }
            }
            if (this.shadowPaused) {
              this.rescheduleShadowPause();
              this.renderShadowStatus();
            } else {
              const promise = this.audio.play();
              if (promise && promise.catch) promise.catch(() => {});
            }
          } else {
            this.cancelShadowPause(false);
            this.audio.pause();
          }

          this.updatePlaybackUI(true);
        },

        applySeek(ms) {
          if (!this.audio) return;
          this.endedPushed = false;
          this.resetShadowPause();
          this.shadowPausedPointId = null;
          this.repeatedPointIds.clear();
          this.seekToken = (this.seekToken || 0) + 1;
          try { this.audio.currentTime = Math.max(0, ms) / 1000; } catch (_e) {}
        },

        seekToMs(ms) {
          if (!this.audio || !this.currentUrl) return;
          this.userSeeked = true;
          this.applySeek(ms);
          this.updatePlaybackUI(true);
          this.userSeeked = false;
        },

        stepWords(delta) {
          if (!this.audio || !this.currentUrl || this.timeline.length === 0) return;
          const ms = this.currentTimeMs();
          const idx = Math.max(0, this.indexForTime(ms));
          let targetIndex;

          if (delta === -1) {
            const entry = this.timeline[idx];
            targetIndex = (entry && ms > entry.startMs + 20) ? idx : idx - 1;
          } else {
            targetIndex = idx + delta;
          }

          if (targetIndex < 0 || targetIndex >= this.timeline.length) {
            const continuous = this.el.dataset.continuousReading === "true";
            const canCross =
              delta < 0
                ? this.el.dataset.canStepPrev === "true"
                : this.el.dataset.canStepNext === "true";

            if (continuous && canCross) {
              this.pushEvent("step_words_across_chapters", {
                chapter_id: this.el.dataset.chapterId || null,
                index: idx,
                delta: delta
              });
              return;
            }

            targetIndex = Math.min(this.timeline.length - 1, Math.max(0, targetIndex));
          }

          this.seekToMs(this.timeline[targetIndex].startMs);
        },

        stepLine(direction) {
          if (!this.audio || !this.currentUrl || this.timeline.length === 0) return;
          if (this.sentences.length === 0) return;

          const ms = this.currentTimeMs();
          const currentIndex = this.currentSentenceIndex(ms);
          const targetIndex = currentIndex + direction;

          if (targetIndex < 0 || targetIndex >= this.sentences.length) {
            const continuous = this.el.dataset.continuousReading === "true";
            const canCross =
              direction < 0
                ? this.el.dataset.canStepPrev === "true"
                : this.el.dataset.canStepNext === "true";

            if (continuous && canCross) {
              this.pushEvent("step_lines_across_chapters", {
                chapter_id: this.el.dataset.chapterId || null,
                direction: direction
              });
            }
            return;
          }

          this.seekToMs(this.sentences[targetIndex].startMs);
        },

        currentSentenceIndex(ms) {
          if (this.sentences.length === 0) return -1;
          let idx = -1;
          for (let i = 0; i < this.sentences.length; i++) {
            if (this.sentences[i].startMs <= ms) {
              idx = i;
            } else {
              break;
            }
          }
          return idx;
        },

        refreshTimeline() {
          const root = document.getElementById("reader-content");
          if (!root) {
            this.timeline = [];
            this.updateWordTotal();
            return;
          }

          const nodes = Array.from(root.querySelectorAll("[data-token-id]"));
          const entries = [];

          nodes.forEach((el) => {
            const start = parseInt(el.dataset.startMs || "", 10);
            const end = parseInt(el.dataset.endMs || "", 10);
            const wordIndex = parseInt(el.dataset.wordIndex || "", 10);
            if (!Number.isFinite(start) || !Number.isFinite(end) || !Number.isFinite(wordIndex)) return;
            if (end < start) return;

            const sentenceEl = el.closest("[data-sentence-id]");
            const sentenceId = el.dataset.sentenceId || (sentenceEl ? sentenceEl.dataset.sentenceId : "") || "";
            const chapterId =
              (el.dataset.chapterId ||
                (sentenceEl ? sentenceEl.dataset.chapterId : "") ||
                (el.closest("[data-chapter-id]") ? el.closest("[data-chapter-id]").dataset.chapterId : "") ||
                "");

            if (this.currentChapterId && chapterId && chapterId !== this.currentChapterId) return;

            const surface = el.dataset.surface || el.getAttribute("aria-label") || "";

            entries.push({
              el: el,
              tokenId: el.dataset.tokenId || "",
              sentenceId: sentenceId,
              startMs: start,
              endMs: end,
              wordIndex: wordIndex,
              surface: surface
            });
          });

          entries.sort((a, b) => (a.startMs - b.startMs) || (a.wordIndex - b.wordIndex));
          this.timeline = entries;

          const timelineEls = entries.map((entry) => entry.el);
          if (this.activeTokenEl && !timelineEls.includes(this.activeTokenEl)) {
            this.activeTokenEl = null;
            this.activeIndex = -1;
            nodes.forEach((el) => el.removeAttribute("data-active"));
          }

          this.updateWordTotal();
        },

        refreshPausePoints() {
          const root = document.getElementById("reader-content");
          if (!root || !this.el || !this.el.isConnected) {
            this.pausePoints = [];
            return;
          }

          const points = [];
          const nodes = Array.from(root.querySelectorAll("[data-sentence-id][data-position]"));

          nodes.forEach((sentenceEl) => {
            const sentenceId = sentenceEl.dataset.sentenceId || "";
            if (!sentenceId) return;

            const chapterEl = sentenceEl.closest("[data-chapter-id]");
            const chapterId =
              sentenceEl.dataset.chapterId ||
              (chapterEl ? chapterEl.dataset.chapterId : "") ||
              "";
            if (this.currentChapterId && chapterId && chapterId !== this.currentChapterId) return;

            const start = parseInt(sentenceEl.dataset.startMs || "0", 10) || 0;
            const end = parseInt(sentenceEl.dataset.endMs || "", 10);
            const rawSegments = sentenceEl.dataset.pauseSegments || "";
            const segments = rawSegments
              .split(",")
              .map((value) => {
                const parts = value.trim().split(":");
                if (parts.length !== 2) return null;
                const segmentStart = parseInt(parts[0], 10);
                const segmentEnd = parseInt(parts[1], 10);
                if (
                  !Number.isFinite(segmentStart) ||
                  !Number.isFinite(segmentEnd) ||
                  segmentEnd <= segmentStart
                ) {
                  return null;
                }
                return {startMs: segmentStart, endMs: segmentEnd};
              })
              .filter((segment) => segment !== null && segment.endMs > start);

            if (segments.length > 0) {
              segments.forEach((segment) => {
                points.push({
                  id: `${sentenceId}:${segment.endMs}`,
                  startMs: segment.startMs,
                  endMs: segment.endMs
                });
              });
              return;
            }

            const rawPoints = sentenceEl.dataset.pausePoints || "";
            const timings = rawPoints
              .split(",")
              .map((value) => parseInt(value.trim(), 10))
              .filter((value) => Number.isFinite(value) && value > start);

            if (timings.length > 0) {
              timings.forEach((endMs) => {
                points.push({
                  id: `${sentenceId}:${endMs}`,
                  startMs: start,
                  endMs: endMs
                });
              });
              return;
            }

            if (!Number.isFinite(end) || end <= start) return;
            points.push({id: `${sentenceId}:${end}`, startMs: start, endMs: end});
          });

          points.sort((a, b) => (a.endMs - b.endMs) || (a.startMs - b.startMs));
          this.pausePoints = points;
        },

        refreshSentences() {
          const root = document.getElementById("reader-content");
          if (!root) {
            this.sentences = [];
            return;
          }

          const nodes = Array.from(root.querySelectorAll("[data-sentence-id][data-position]"));
          const sentences = [];
          const seen = new Set();

          nodes.forEach((el) => {
            const id = el.dataset.sentenceId || "";
            if (!id || seen.has(id)) return;

            const chapterId =
              el.dataset.chapterId ||
              (el.closest("[data-chapter-id]") ? el.closest("[data-chapter-id]").dataset.chapterId : "") ||
              "";
            if (this.currentChapterId && chapterId && chapterId !== this.currentChapterId) return;

            const start = parseInt(el.dataset.startMs || "", 10);
            const end = parseInt(el.dataset.endMs || "", 10);
            if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) return;

            seen.add(id);
            sentences.push({id: id, startMs: start, endMs: end});
          });

          sentences.sort((a, b) => (a.startMs - b.startMs) || (a.endMs - b.endMs));
          this.sentences = sentences;
        },

        updateWordTotal() {
          const totalEl = this.el.querySelector("#audio-word-total");
          if (!totalEl) return;
          const totalText = String(this.timeline.length);
          if (totalEl.textContent !== totalText) totalEl.textContent = totalText;
        },

        serverSentenceId() {
          const page = document.getElementById("reader-page");
          return page && page.dataset.sentenceId ? page.dataset.sentenceId : "";
        },

        currentTimeMs() {
          return this.audio ? Math.max(0, this.audio.currentTime * 1000) : 0;
        },

        indexForTime(ms) {
          if (this.timeline.length === 0) return -1;
          let idx = 0;
          for (let i = 0; i < this.timeline.length; i++) {
            if (this.timeline[i].startMs <= ms) {
              idx = i;
            } else {
              break;
            }
          }
          return idx;
        },

        shadowPauseSeconds() {
          const seconds = parseFloat(this.el.dataset.shadowPauseSeconds || "3");
          return Number.isFinite(seconds) && seconds > 0 ? seconds : 3;
        },

        repeatPauseSeconds() {
          const seconds = parseFloat(this.el.dataset.repeatPauseSeconds || "3");
          return Number.isFinite(seconds) && seconds > 0 ? seconds : 3;
        },

        maybeShadowPause(ms) {
          if (!this.audio || this.audio.paused) return false;
          const shadowEnabled = this.el.dataset.shadowReading === "true";
          const repeatEnabled = this.el.dataset.repeatSentence === "true";
          if (!shadowEnabled && !repeatEnabled) {
            this.lastShadowMs = ms;
            return false;
          }
          if (this.shadowPaused) return false;
          if (this.pausePoints.length === 0) {
            this.lastShadowMs = ms;
            return false;
          }

          const previous = this.lastShadowMs;
          this.lastShadowMs = ms;
          if (previous === null || previous === undefined) return false;
          if (ms < previous) return false;

          for (const point of this.pausePoints) {
            if (point.endMs > previous && point.endMs <= ms) {
              if (repeatEnabled && !this.repeatedPointIds.has(point.id)) {
                this.repeatedPointIds.add(point.id);
                this.startShadowPause(point, "repeat");
                return true;
              }
              if (!shadowEnabled) continue;
              if (this.shadowPausedPointId === point.id) continue;
              this.startShadowPause(point, "resume");
              return true;
            }
          }

          return false;
        },

        repeatSentenceAt(point) {
          if (!this.audio) return;
          const targetMs = Math.max(0, point.startMs || 0);
          this.lastShadowMs = targetMs;
          this.stopFrame();
          try { this.audio.currentTime = targetMs / 1000; } catch (_e) {}
          const promise = this.audio.play();
          if (promise && promise.catch) promise.catch(() => {});
        },

        startShadowPause(point, action = "resume") {
          if (!this.audio) return;
          this.shadowPaused = true;
          this.shadowPausedAction = action;
          this.shadowPausedPoint = point;
          this.shadowPausedPointId = action === "resume" ? point.id : null;
          this.lastShadowMs = null;
          this.stopFrame();

          const pauseAtMs = Math.max(point.startMs || 0, point.endMs - 1);
          this.audio.pause();
          try { this.audio.currentTime = pauseAtMs / 1000; } catch (_e) {}

          const seconds =
            action === "repeat" ? this.repeatPauseSeconds() : this.shadowPauseSeconds();
          const durationMs = Math.max(500, Math.round(seconds * 1000));
          this.shadowDurationMs = durationMs;
          this.shadowPauseEndsAt = Date.now() + durationMs;
          if (this.shadowResumeTimer) window.clearTimeout(this.shadowResumeTimer);
          this.shadowResumeTimer = window.setTimeout(() => {
            this.shadowResumeTimer = null;
            this.finishShadowPause();
          }, durationMs);

          this.startShadowCountdown();
          this.updatePlaybackUI(true);
        },

        finishShadowPause() {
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
          const action = this.shadowPausedAction || "resume";
          const point = this.shadowPausedPoint;
          this.shadowPausedAction = null;
          this.shadowPausedPoint = null;

          if (!this.audio) return;
          if (this.el.dataset.playing !== "true") return;

          if (action === "repeat" && point) {
            this.shadowPausedPointId = null;
            this.repeatSentenceAt(point);
            return;
          }

          if (this.el.dataset.shadowReading === "true") {
            this.lastShadowMs = this.currentTimeMs();
            const promise = this.audio.play();
            if (promise && promise.catch) promise.catch(() => {});
          }
        },

        cancelShadowPause(resume) {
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
          this.shadowPausedAction = null;
          this.shadowPausedPoint = null;

          if (resume && this.audio && this.el.dataset.playing === "true") {
            this.lastShadowMs = this.currentTimeMs();
            const promise = this.audio.play();
            if (promise && promise.catch) promise.catch(() => {});
          }
        },

        resetShadowPause() {
          this.cancelShadowPause(false);
          this.shadowPausedPointId = null;
          this.shadowPausedAction = null;
          this.shadowPausedPoint = null;
          this.lastShadowMs = null;
          this.shadowDurationMs = 0;
          this.shadowPauseEndsAt = 0;
        },

        rescheduleShadowPause() {
          if (!this.shadowPaused) return;
          const seconds =
            this.shadowPausedAction === "repeat"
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

          this.shadowResumeTimer = window.setTimeout(() => {
            this.shadowResumeTimer = null;
            this.finishShadowPause();
          }, remaining);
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
          const el = this.el.querySelector("#audio-shadow-status");
          if (!el) return;
          if (!this.shadowPaused) {
            el.classList.add("hidden");
            el.textContent = "";
            return;
          }

          const remainingMs = Math.max(0, this.shadowPauseEndsAt - Date.now());
          const seconds = Math.max(1, Math.ceil(remainingMs / 1000));
          el.textContent = `Repeat · ${seconds}s`;
          el.classList.remove("hidden");
        },

        hideShadowStatus() {
          const el = this.el.querySelector("#audio-shadow-status");
          if (!el) return;
          el.classList.add("hidden");
          el.textContent = "";
        },

        updatePlaybackUI(force) {
          if (!this.audio) return;
          const ms = this.currentTimeMs();
          if (this.maybeShadowPause(ms)) return;
          const idx = this.indexForTime(ms);

          if (idx < 0) {
            if (force || this.activeIndex !== -1) {
              this.activeIndex = -1;
              this.clearActive();
              this.setText("#audio-word-current", "0");
              this.setText("#audio-current-word", "—");
              this.setFill(0);
            }
            this.updateStepButtons(-1, ms, null);
            return;
          }

          const entry = this.timeline[idx];

          if (force || idx !== this.activeIndex) {
            this.activeIndex = idx;
            this.setActiveToken(entry.el);
            this.setText("#audio-word-current", String(idx + 1));
            this.setText("#audio-current-word", entry.surface || "—");
            const percent = this.timeline.length > 0 ? ((idx + 1) / this.timeline.length) * 100 : 0;
            this.setFill(percent);

            if (!this.audio.paused || this.userSeeked) {
              this.maybePushSentence(entry);
            }
          }

          this.updateStepButtons(idx, ms, entry);
        },

        setText(selector, text) {
          const el = this.el.querySelector(selector);
          if (el && el.textContent !== text) el.textContent = text;
        },

        setFill(percent) {
          const fill = this.el.querySelector("#audio-progress-fill");
          if (!fill) return;
          const width = Math.max(0, Math.min(100, percent)) + "%";
          if (fill.style.width !== width) fill.style.width = width;
        },

        setActiveToken(el) {
          if (this.activeTokenEl !== el) {
            if (this.activeTokenEl) this.activeTokenEl.removeAttribute("data-active");
            this.activeTokenEl = el || null;
            if (this.activeTokenEl) {
              this.activeTokenEl.setAttribute("data-active", "true");
            }
          }

          this.maybeAutoScroll(this.activeTokenEl);
        },

        clearActive() {
          if (this.activeTokenEl) {
            this.activeTokenEl.removeAttribute("data-active");
            this.activeTokenEl = null;
          }
        },

        updateStepButtons(idx, ms, entry) {
          const prev = this.el.querySelector("#audio-prev-button");
          const next = this.el.querySelector("#audio-next-button");
          const prevLine = this.el.querySelector("#audio-prev-10-button");
          const nextLine = this.el.querySelector("#audio-next-10-button");
          const usable = !!this.currentUrl && this.timeline.length > 0;
          const continuous = this.el.dataset.continuousReading === "true";
          const canStepPrev = continuous && this.el.dataset.canStepPrev === "true";
          const canStepNext = continuous && this.el.dataset.canStepNext === "true";
          const wordsAtStart =
            !usable ||
            (idx <= 0 && (!entry || ms <= entry.startMs + 20) && !canStepPrev);
          const wordsAtEnd = !usable || (idx >= this.timeline.length - 1 && !canStepNext);
          const sentenceCount = this.sentences.length;
          const sentenceIndex = this.currentSentenceIndex(ms);
          const linesAtStart =
            !usable ||
            sentenceCount === 0 ||
            (sentenceIndex <= 0 && !canStepPrev);
          const linesAtEnd =
            !usable ||
            sentenceCount === 0 ||
            (sentenceIndex >= sentenceCount - 1 && !canStepNext);

          if (prev && prev.disabled !== wordsAtStart) prev.disabled = wordsAtStart;
          if (next && next.disabled !== wordsAtEnd) next.disabled = wordsAtEnd;
          if (prevLine && prevLine.disabled !== linesAtStart) prevLine.disabled = linesAtStart;
          if (nextLine && nextLine.disabled !== linesAtEnd) nextLine.disabled = linesAtEnd;
        },

        maybePushSentence(entry) {
          if (!entry || !entry.sentenceId) return;
          if (entry.sentenceId === this.lastSentenceId && this.pendingSentenceId === null) return;
          if (entry.sentenceId === this.pendingSentenceId) return;

          this.pendingSentenceId = entry.sentenceId;
          const now = Date.now();
          const delay = Math.max(0, 600 - (now - (this.lastSentencePushAt || 0)));

          if (delay === 0) {
            this.flushSentencePush();
          } else if (!this.sentenceTimer) {
            this.sentenceTimer = window.setTimeout(() => {
              this.sentenceTimer = null;
              this.flushSentencePush();
            }, delay);
          }
        },

        flushSentencePush() {
          const sentenceId = this.pendingSentenceId;
          if (!sentenceId) return;
          this.pendingSentenceId = null;
          if (sentenceId === this.lastSentenceId) return;

          this.lastSentenceId = sentenceId;
          this.lastSentencePushAt = Date.now();
          this.pushEvent("sentence_changed", {
            chapter_id: this.el.dataset.chapterId || null,
            sentence_id: sentenceId,
            word_index: this.activeIndex >= 0 ? this.activeIndex + 1 : null
          });
        },

        cancelSentencePush() {
          if (this.sentenceTimer) {
            window.clearTimeout(this.sentenceTimer);
            this.sentenceTimer = null;
          }
          this.pendingSentenceId = null;
        },

        maybeAutoScroll(tokenEl) {
          if (!this.audio || this.audio.paused) return;
          if (this.el.dataset.autoScroll !== "true") return;
          if (!tokenEl) return;

          const tokenId = tokenEl.dataset.tokenId || "";
          if (!tokenId || this.lastAutoScrolledToken === tokenId) return;
          this.lastAutoScrolledToken = tokenId;

          const rect = tokenEl.getBoundingClientRect();
          const playerTop = this.el.getBoundingClientRect().top;
          const topLimit = Math.max(24, window.innerHeight * 0.12);
          const bottomLimit = Math.min(window.innerHeight - 24, playerTop - 24);

          if (rect.top < topLimit || rect.bottom > bottomLimit) {
            const reduceMotion =
              window.matchMedia &&
              window.matchMedia("(prefers-reduced-motion: reduce)").matches;

            tokenEl.scrollIntoView({
              behavior: reduceMotion ? "auto" : "smooth",
              block: "center",
              inline: "nearest",
            });
          }
        },

        endChapter() {
          if (this.endedPushed) return;
          this.endedPushed = true;
          this.stopFrame();
          this.updatePlaybackUI(true);
          this.pushEvent("audio_ended", {chapter_id: this.el.dataset.chapterId || null});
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
        }
      };
    </script>
    """
  end

  defp word_progress_style(0, _total), do: "width: 0%"
  defp word_progress_style(_current, 0), do: "width: 0%"

  defp word_progress_style(current, total) do
    percent = (current / total * 100) |> max(0) |> min(100) |> Float.round(1)
    "width: #{percent}%"
  end

  defp chapter_label(chapter, index) do
    cond do
      is_binary(chapter.title_en) and chapter.title_en != "" -> chapter.title_en
      is_binary(chapter.title_zh) and chapter.title_zh != "" -> "#{chapter.title_zh}"
      true -> "Chapter #{index + 1}"
    end
  end

  defp status_label("known"), do: "Known"
  defp status_label("saved"), do: "Saved"
  defp status_label("learning"), do: "Learning"
  defp status_label("needs_practice"), do: "Needs practice"
  defp status_label(_), do: "Not saved yet"

  defp status_badge_class("known"), do: "bg-success/15 text-success"
  defp status_badge_class("saved"), do: "bg-base-300 text-base-content/70"
  defp status_badge_class("learning"), do: "bg-primary/15 text-primary"
  defp status_badge_class("needs_practice"), do: "bg-warning/20 text-warning"
  defp status_badge_class(_), do: "bg-base-200 text-base-content/60"

  defp reading_aid_enabled?(assigns) do
    case assigns[:language_features] do
      %{reading_aid: value} when is_boolean(value) ->
        value

      _ ->
        case assigns[:language] do
          nil -> true
          language -> LanguageApp.Languages.feature?(language, :reading_aid)
        end
    end
  end

  defp reading_aid_label(language) do
    code = LanguageApp.Languages.code(language || "zh")
    LanguageApp.Languages.features(code)[:reading_aid_label] || "Reading aid"
  end

  defp pinyin_mode_label("off", language),
    do: "No #{String.downcase(reading_aid_label(language))}"

  defp pinyin_mode_label("smart", _language), do: "Smart"

  defp pinyin_mode_label("full", language) do
    "Full #{String.downcase(reading_aid_label(language))}"
  end

  defp pinyin_mode_label(_, _language), do: "Smart"

  defp font_size_label("small"), do: "Small"
  defp font_size_label("medium"), do: "Medium"
  defp font_size_label("large"), do: "Large"
  defp font_size_label("xlarge"), do: "Extra large"
  defp font_size_label(_), do: "Medium"

  defp theme_label("light"), do: "White"
  defp theme_label("warm"), do: "Warm"
  defp theme_label("dark"), do: "Dark"
  defp theme_label(_), do: "White"

  @segment_active_classes "bg-base-100 font-semibold text-base-content shadow-sm transition-all duration-150"
  @segment_inactive_classes "font-medium text-base-content/60 transition-colors hover:text-base-content"
  @pill_active_classes "border-primary bg-primary font-semibold text-primary-content"
  @pill_inactive_classes "border-base-300/70 bg-base-200/50 font-medium text-base-content/70 hover:bg-base-300 hover:text-base-content"
  @translate_active_classes "border-primary/60 bg-primary/10 ring-1 ring-primary/25"
  @translate_inactive_classes "border-base-300/70 bg-base-200/50 hover:border-primary/35 hover:bg-base-200"
  @toggle_button_state_classes "bg-primary bg-base-300"
  @toggle_knob_state_classes "translate-x-6 translate-x-1 bg-primary-content bg-base-100"

  defp pinyin_option_js(active_id) do
    ~w(pinyin-mode-off pinyin-mode-smart pinyin-mode-full)
    |> select_option_js(active_id, @segment_active_classes, @segment_inactive_classes)
    |> JS.push("update_setting")
  end

  defp font_size_option_js(active_id) do
    ~w(font-size-small font-size-medium font-size-large font-size-xlarge)
    |> select_option_js(active_id, @segment_active_classes, @segment_inactive_classes)
    |> JS.push("update_setting")
  end

  defp theme_option_js(active_id) do
    ~w(theme-light theme-warm theme-dark)
    |> select_option_js(active_id, @segment_active_classes, @segment_inactive_classes)
    |> JS.dispatch("phx:set-theme")
    |> JS.push("update_setting")
  end

  defp speed_option_js(active_id) do
    [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    |> Enum.map(&"speed-option-#{speed_id(&1)}")
    |> select_option_js(active_id, @pill_active_classes, @pill_inactive_classes)
    |> JS.push("set_speed")
  end

  defp audio_speed_menu_js do
    JS.toggle_class("hidden", to: "#audio-speed-menu")
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "#audio-speed-button")
  end

  defp audio_speed_option_js do
    JS.push("set_speed")
    |> JS.add_class("hidden", to: "#audio-speed-menu")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#audio-speed-button")
  end

  defp shadow_pause_option_js(active_id) do
    ids =
      ReaderHelpers.shadow_pause_presets()
      |> Enum.map(&"shadow-pause-option-#{pause_id(&1)}")
      |> Kernel.++(["shadow-pause-option-custom"])

    ids
    |> select_option_js(active_id, @pill_active_classes, @pill_inactive_classes)
    |> JS.push("set_shadow_pause")
  end

  defp repeat_pause_option_js(active_id) do
    ids =
      ReaderHelpers.shadow_pause_presets()
      |> Enum.map(&"repeat-pause-option-#{pause_id(&1)}")
      |> Kernel.++(["repeat-pause-option-custom"])

    ids
    |> select_option_js(active_id, @pill_active_classes, @pill_inactive_classes)
    |> JS.push("set_repeat_pause")
  end

  defp audio_translate_toggle_js do
    JS.toggle_class(@translate_active_classes, to: "#audio-translate-button")
    |> JS.toggle_class(@translate_inactive_classes, to: "#audio-translate-button")
    |> JS.toggle_class("opacity-60 grayscale", to: "#audio-translate-button img")
    |> JS.toggle_attribute({"aria-pressed", "true", "false"}, to: "#audio-translate-button")
    |> JS.toggle_attribute({"data-show-english", "true", "false"}, to: "#reader-page")
    |> JS.push("update_setting")
  end

  defp toggle_setting_js(button_id, page_attr, extra_target \\ nil) do
    js =
      JS.toggle_class(@toggle_button_state_classes, to: "##{button_id}")
      |> JS.toggle_class(@toggle_knob_state_classes, to: "##{button_id} > span")
      |> JS.toggle_attribute({"aria-checked", "true", "false"}, to: "##{button_id}")
      |> JS.toggle_attribute({page_attr, "true", "false"}, to: "#reader-page")

    js =
      if extra_target do
        JS.toggle_attribute(js, {page_attr, "true", "false"}, to: extra_target)
      else
        js
      end

    JS.push(js, "update_setting")
  end

  defp select_option_js(ids, active_id, active_classes, inactive_classes) do
    Enum.reduce(ids, %JS{}, fn id, js ->
      if id == active_id do
        js
        |> JS.add_class(active_classes, to: "##{id}")
        |> JS.remove_class(inactive_classes, to: "##{id}")
        |> JS.set_attribute({"aria-pressed", "true"}, to: "##{id}")
      else
        js
        |> JS.add_class(inactive_classes, to: "##{id}")
        |> JS.remove_class(active_classes, to: "##{id}")
        |> JS.set_attribute({"aria-pressed", "false"}, to: "##{id}")
      end
    end)
  end

  defp translate_button_class(true), do: @translate_active_classes
  defp translate_button_class(false), do: @translate_inactive_classes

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

  defp pause_id(2.0), do: "2"
  defp pause_id(3.0), do: "3"
  defp pause_id(5.0), do: "5"
  defp pause_id(8.0), do: "8"

  defp speed_close?(a, b) when is_number(a) and is_number(b), do: abs(a - b) < 0.001
  defp speed_close?(_, _), do: false
end
