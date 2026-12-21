defmodule LanguageAppWeb.ToneGuessLive do
  @moduledoc """
  Tone guesser (`/vocab/tone-guess`), requires authentication.

  Before each session the learner picks a word set: a curated Easy / Medium /
  Hard / Expert difficulty pool, their own vocabulary words, or sentence mode
  for an HSK level. In word mode
  the game presents two dictionary words that share the same segmental
  pronunciation but differ in tone; the target word's audio plays automatically
  (falling back to browser speech synthesis when no stored word clip exists) and
  the learner swipes left/right — or taps a card — to choose the word they
  heard. In sentence mode an HSK library sentence plays its audio with one or
  two words blanked out, and the learner chooses the original word versus a
  tone-contrasting dictionary substitute for each blank. A speaker button below
  either exercise replays the audio.

  A session contains up to 20 rounds built by
  `LanguageApp.Vocabulary.TonePairs.list_rounds/1` or
  `LanguageApp.Vocabulary.SentenceRounds.list_rounds/1` from a deterministic
  session seed, filtered by the chosen difficulty pool, HSK sentence level, or
  the user's saved dictionary entry ids. The selected set, seed, current
  question, picked side/answers, and
  correct count are encoded in URL query params and applied through
  `handle_params/3`, so a reload or LiveView reconnect restores the exact
  screen and score.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents, only: [format_definitions: 2]

  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{SentenceRounds, TonePairs, TonePools}
  alias LanguageAppWeb.ReaderHelpers

  @round_limit 20
  @levels Enum.to_list(1..9)
  @url_param_keys ~w(set level seed q picked ans c words)
  @session_path "/vocab/tone-guess"

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Tone guess")
      |> assign(:noindex, true)
      |> assign(:levels, @levels)
      |> assign(:difficulty_options, Enum.map(TonePools.levels(), &TonePools.meta/1))
      |> assign_session_defaults()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case parse_set(params) do
      :setup ->
        socket = socket |> assign_session_defaults() |> load_setup_counts()
        canonicalise_setup_params(socket, params)

      {:session, source, hsk_level} ->
        apply_session_params(socket, params, source, hsk_level)
    end
  end

  @impl true
  def handle_event("choose_difficulty", %{"difficulty" => difficulty}, socket) do
    case TonePools.normalize_level(difficulty) do
      nil ->
        {:noreply, socket}

      level ->
        params = build_params(:difficulty, level, random_seed(), 0, nil, 0)
        {:noreply, push_patch(socket, to: tone_guess_path(params))}
    end
  end

  def handle_event("choose_sentence_level", %{"level" => level}, socket) do
    case parse_level(level) do
      nil ->
        {:noreply, socket}

      level ->
        params = build_params(:sentence, level, random_seed(), 0, nil, 0)
        {:noreply, push_patch(socket, to: tone_guess_path(params))}
    end
  end

  def handle_event("choose_my_words", _params, socket) do
    entry_ids = user_entry_ids(socket.assigns.current_user.id)

    params =
      build_params(:my_words, nil, random_seed(), 0, nil, 0, nil, words: entry_ids)

    {:noreply, push_patch(socket, to: tone_guess_path(params))}
  end

  def handle_event("change_set", _params, socket) do
    {:noreply, push_patch(socket, to: @session_path)}
  end

  def handle_event("answer", %{"side" => side, "question-id" => question_id}, socket)
      when side in ["left", "right"] do
    with %{target_side: target_side} = current <- socket.assigns.current,
         true <- not socket.assigns.answered?,
         true <- current.question_id == question_id do
      correct? = side == Atom.to_string(target_side)
      correct_count = socket.assigns.correct_count + if(correct?, do: 1, else: 0)

      params =
        build_params(
          socket.assigns.source,
          socket.assigns.hsk_level,
          socket.assigns.seed,
          socket.assigns.q,
          side,
          correct_count,
          nil,
          words: socket.assigns.session_entry_ids
        )

      {:noreply, push_patch(socket, to: tone_guess_path(params))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("answer", _params, socket), do: {:noreply, socket}

  def handle_event("answer_sentence", params, socket) do
    with %{question_id: question_id, blanks: blanks} <- socket.assigns.current,
         true <- socket.assigns.source == :sentence,
         true <- not socket.assigns.answered?,
         ^question_id <- params["question-id"],
         {:ok, blank_index} <- parse_non_negative_int_param(params["blank"]),
         {:ok, entry_id} <- parse_non_negative_int_param(params["entry-id"]),
         {:ok, blank} <- Enum.fetch(blanks, blank_index),
         true <- Enum.any?(blank.options, &(&1.id == entry_id)) do
      selected =
        socket.assigns.selected_answers
        |> pad_answers(length(blanks))
        |> List.replace_at(blank_index, entry_id)

      complete? = Enum.all?(selected, &is_integer/1)
      correct? = complete? and sentence_answers_correct?(blanks, selected)

      correct_count =
        socket.assigns.correct_count + if(complete? and correct?, do: 1, else: 0)

      params =
        build_params(
          socket.assigns.source,
          socket.assigns.hsk_level,
          socket.assigns.seed,
          socket.assigns.q,
          nil,
          correct_count,
          encode_answers(selected),
          words: socket.assigns.session_entry_ids
        )

      {:noreply, push_patch(socket, to: tone_guess_path(params))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("next", _params, socket) do
    if socket.assigns.answered? and socket.assigns.current != nil do
      params =
        build_params(
          socket.assigns.source,
          socket.assigns.hsk_level,
          socket.assigns.seed,
          min(socket.assigns.q + 1, socket.assigns.total),
          nil,
          socket.assigns.correct_count,
          nil,
          words: socket.assigns.session_entry_ids
        )

      {:noreply, push_patch(socket, to: tone_guess_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("restart", _params, socket) do
    if socket.assigns.source != nil do
      params =
        build_params(
          socket.assigns.source,
          socket.assigns.hsk_level,
          random_seed(),
          0,
          nil,
          0,
          nil,
          words: socket.assigns.session_entry_ids
        )

      {:noreply, push_patch(socket, to: tone_guess_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
      <div id="tone-guess-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Listening")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Tone guess")}</h1>
            <p class="text-sm text-base-content/70">
              {if @setup?,
                do: gettext("Pick a difficulty, your own words, or sentence mode to practice tones."),
                else:
                  if(@source == :sentence,
                    do: gettext("Hear a sentence, then guess the missing word or words."),
                    else: gettext("Hear a word, then swipe toward the tone you heard.")
                  )}
            </p>
          </div>
          <.link
            id="tone-guess-back-link"
            navigate={~p"/vocab"}
            aria-label={gettext("Back to vocabulary")}
            class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-left" class="size-5" />
          </.link>
        </header>

        <%= cond do %>
          <% @setup? -> %>
            <div id="tone-guess-setup" class="space-y-5">
              <section class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-5 shadow-sm">
                <div class="flex items-start gap-3">
                  <span class="flex size-11 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                    <.icon name="hero-speaker-wave" class="size-5" />
                  </span>
                  <div class="min-w-0">
                    <h2 class="text-base font-semibold tracking-tight">
                      {gettext("Choose your words")}
                    </h2>
                    <p class="mt-0.5 text-sm leading-relaxed text-base-content/65">
                      {gettext(
                        "Practice curated tone-difficulty pools, use your own vocabulary, or fill in missing words from HSK sentences."
                      )}
                    </p>
                  </div>
                </div>
              </section>

              <section id="tone-guess-difficulties" class="space-y-2">
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("Tone difficulty")}
                </h2>
                <p class="px-0.5 text-xs leading-relaxed text-base-content/60">
                  {gettext(
                    "Each level has 100 curated words, ordered by the tone contrasts learners find hardest."
                  )}
                </p>
                <div class="grid grid-cols-2 gap-2">
                  <button
                    :for={option <- @difficulty_options}
                    id={"tone-guess-difficulty-#{option.key}"}
                    type="button"
                    phx-click="choose_difficulty"
                    phx-value-difficulty={option.key}
                    class="flex min-h-28 flex-col items-start justify-center gap-1 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 text-left shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-base-200 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <span class="text-lg font-semibold tracking-tight">
                      {option.label}
                    </span>
                    <span
                      id={"tone-guess-difficulty-#{option.key}-description"}
                      class="text-xs leading-snug text-base-content/60"
                    >
                      {option.description}
                    </span>
                    <span class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                      {gettext("%{count} words", count: option.word_count)}
                    </span>
                  </button>
                </div>
              </section>

              <section id="tone-guess-sentence-levels" class="space-y-2">
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("Sentence mode")}
                </h2>
                <p class="px-0.5 text-xs leading-relaxed text-base-content/60">
                  {gettext("Hear an HSK sentence and choose the missing word or two.")}
                </p>
                <div class="grid grid-cols-3 gap-2">
                  <button
                    :for={level <- @levels}
                    id={"tone-guess-sentence-level-#{level}"}
                    type="button"
                    phx-click="choose_sentence_level"
                    phx-value-level={level}
                    class="flex min-h-20 flex-col items-center justify-center gap-0.5 rounded-2xl border border-primary/25 bg-primary/5 px-3 py-3 text-center shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <span class="text-lg font-semibold tracking-tight">
                      {gettext("HSK %{level}", level: level)}
                    </span>
                    <span class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
                      {gettext("Sentences")}
                    </span>
                  </button>
                </div>
              </section>

              <section id="tone-guess-my-words" class="space-y-2">
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("Your words")}
                </h2>
                <button
                  id="tone-guess-my-words-button"
                  type="button"
                  phx-click="choose_my_words"
                  class="flex min-h-16 w-full items-center justify-between gap-3 rounded-2xl border border-primary/30 bg-primary/10 p-4 text-left shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/15 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <span class="flex min-w-0 items-center gap-3">
                    <span class="flex size-11 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                      <.icon name="hero-bookmark" class="size-5" />
                    </span>
                    <span class="min-w-0">
                      <span class="block text-sm font-semibold tracking-tight">
                        {gettext("My words")}
                      </span>
                      <span id="tone-guess-my-words-count" class="block text-xs text-base-content/65">
                        {if @my_words_count == 0,
                          do: gettext("No saved words yet — save words while reading."),
                          else:
                            gettext("%{count} words from your vocabulary",
                              count: @my_words_count
                            )}
                      </span>
                    </span>
                  </span>
                  <.icon name="hero-chevron-right" class="size-5 shrink-0 text-primary" />
                </button>
              </section>
            </div>
          <% @finished? and @total == 0 -> %>
            <div
              id="tone-guess-empty"
              class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/10 text-primary">
                <.icon name="hero-speaker-wave" class="size-7" />
              </div>
              <h2 class="mt-4 text-lg font-semibold">
                {empty_title(@source, @hsk_level)}
              </h2>
              <p class="mt-1 text-sm text-base-content/65">
                {empty_description(@source, @hsk_level)}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <button
                  id="tone-guess-empty-change-set"
                  type="button"
                  phx-click="change_set"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-adjustments-horizontal" class="size-4" />
                  {gettext("Choose another set")}
                </button>
                <.link
                  id="tone-guess-empty-back-link"
                  navigate={~p"/vocab"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
              </div>
            </div>
          <% @finished? -> %>
            <div
              id="tone-guess-summary"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                <.icon name="hero-trophy" class="size-7" />
              </div>
              <h2 class="mt-4 text-xl font-semibold tracking-tight">
                {gettext("Tone session complete")}
              </h2>
              <p id="tone-guess-summary-score" class="mt-1 text-sm text-base-content/65">
                {gettext("You got %{correct} of %{total} right.",
                  correct: @correct_count,
                  total: @total
                )}
              </p>
              <p
                id="tone-guess-summary-selection"
                class="mt-1 text-xs font-medium text-base-content/50"
              >
                {selection_label(@source, @hsk_level)}
              </p>
              <div class="mt-6 flex flex-col gap-2 sm:flex-row sm:flex-wrap sm:justify-center">
                <button
                  id="tone-guess-restart"
                  type="button"
                  phx-click="restart"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-arrow-path" class="size-4" />
                  {gettext("Play again")}
                </button>
                <button
                  id="tone-guess-summary-change-set"
                  type="button"
                  phx-click="change_set"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-primary/35 bg-primary/10 px-5 py-2.5 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-adjustments-horizontal" class="size-4" />
                  {gettext("Change word set")}
                </button>
                <.link
                  id="tone-guess-summary-back-link"
                  navigate={~p"/vocab"}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
              </div>
            </div>
          <% true -> %>
            <div
              id="tone-guess-selection"
              class="flex items-center justify-between gap-2 rounded-2xl border border-base-300/60 bg-base-200/40 px-3 py-1.5 text-xs"
            >
              <span class="inline-flex min-w-0 items-center gap-1.5 font-medium text-base-content/70">
                <.icon name="hero-adjustments-horizontal" class="size-3.5 shrink-0 text-primary" />
                <span id="tone-guess-selection-label" class="truncate">
                  {selection_label(@source, @hsk_level)}
                </span>
              </span>
              <button
                id="tone-guess-change-set"
                type="button"
                phx-click="change_set"
                class="min-h-8 shrink-0 rounded-full px-2.5 py-1 text-xs font-semibold text-primary transition-colors hover:bg-primary/10 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                {gettext("Change")}
              </button>
            </div>

            <div class="space-y-1.5">
              <div class="flex items-center justify-between gap-3 text-xs font-medium text-base-content/60">
                <span id="tone-guess-progress">
                  {gettext("Question %{current} of %{total}",
                    current: question_number(@answered_count, @answered?),
                    total: @total
                  )}
                </span>
                <span id="tone-guess-score">
                  {gettext("%{correct} correct", correct: @correct_count)} / {@answered_count}
                </span>
              </div>
              <div
                class="h-1.5 overflow-hidden rounded-full bg-base-300/60"
                role="progressbar"
                aria-valuemin="0"
                aria-valuemax={@total}
                aria-valuenow={@answered_count}
              >
                <div
                  class="h-full rounded-full bg-primary transition-all duration-300"
                  style={"width: #{progress_percent(@answered_count, @total)}%"}
                >
                </div>
              </div>
            </div>

            <%= if @source == :sentence do %>
              <div
                id="tone-guess-sentence-arena"
                phx-hook=".SentenceAudio"
                data-question-id={@current.question_id}
                data-answered={to_string(@answered?)}
                data-audio-url={@audio_url || ""}
                data-audio-text={@audio_text || ""}
                class="space-y-4"
              >
                <audio id="tone-guess-audio" preload="auto" class="hidden"></audio>

                <p :if={not @answered?} class="text-center text-xs font-medium text-base-content/50">
                  {gettext("Listen, then choose the missing word or words.")}
                </p>

                <div
                  id="tone-guess-sentence-card"
                  class="rounded-3xl border border-base-300/70 bg-gradient-to-br from-base-200/90 via-base-200/70 to-base-100/60 p-5 text-center shadow-sm"
                >
                  <p
                    id="tone-guess-sentence-text"
                    class="font-cjk text-2xl font-semibold leading-loose tracking-tight sm:text-3xl"
                  >
                    <%= for segment <- @sentence_segments do %>
                      <%= if segment.type == :blank do %>
                        <span
                          id={"tone-guess-blank-#{segment.index}"}
                          class={sentence_blank_class(segment, @answered?)}
                        >
                          {if segment.selected_entry,
                            do: segment.selected_entry.simplified,
                            else: "＿＿"}
                        </span>
                      <% else %>
                        <span>{segment.text}</span>
                      <% end %>
                    <% end %>
                  </p>
                </div>

                <div id="tone-guess-blanks" class="space-y-4">
                  <%= for blank <- @current.blanks do %>
                    <div id={"tone-guess-blank-options-#{blank.index}"} class="space-y-2">
                      <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                        {blank_prompt(blank.index, length(@current.blanks))}
                      </p>
                      <div class="grid grid-cols-2 gap-3">
                        <%= for option <- blank.options do %>
                          <button
                            id={"tone-guess-blank-#{blank.index}-option-#{option.id}"}
                            type="button"
                            phx-click="answer_sentence"
                            phx-value-blank={blank.index}
                            phx-value-entry-id={option.id}
                            phx-value-question-id={@current.question_id}
                            disabled={@answered?}
                            aria-label={gettext("Choose %{word}", word: option.simplified)}
                            class={
                              sentence_option_class(
                                @answered?,
                                selected_answer(@selected_answers, blank.index),
                                blank.entry.id,
                                option.id
                              )
                            }
                          >
                            <span class="font-cjk mt-1 break-words text-3xl font-semibold leading-tight tracking-tight sm:text-4xl">
                              {option.simplified}
                            </span>
                            <span class="mt-1 text-base font-medium text-primary">
                              {option.pinyin}
                            </span>
                            <span
                              :if={@answered?}
                              class="mt-1 line-clamp-2 text-xs leading-relaxed text-base-content/65"
                            >
                              {format_definitions(option.definitions, 1)}
                            </span>
                          </button>
                        <% end %>
                      </div>
                    </div>
                  <% end %>
                </div>

                <div :if={@answered?} id="tone-guess-feedback" class={feedback_class(@correct?)}>
                  <div class="flex items-start gap-3">
                    <span class={[
                      "mt-0.5 flex size-10 shrink-0 items-center justify-center rounded-2xl",
                      if(@correct?,
                        do: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-300",
                        else: "bg-rose-500/15 text-rose-600 dark:text-rose-300"
                      )
                    ]}>
                      <.icon
                        name={if @correct?, do: "hero-check-circle", else: "hero-x-circle"}
                        class="size-6"
                      />
                    </span>
                    <div class="min-w-0 flex-1">
                      <p id="tone-guess-feedback-title" class="text-sm font-semibold">
                        {if @correct?, do: gettext("Correct!"), else: gettext("Not quite")}
                      </p>
                      <div
                        id="tone-guess-sentence-answer"
                        class="mt-0.5 space-y-1 text-sm leading-relaxed text-base-content/75"
                      >
                        <%= for blank <- @current.blanks do %>
                          <p>
                            <span
                              id={"tone-guess-sentence-answer-#{blank.index}"}
                              class="font-cjk font-semibold"
                            >
                              {blank.entry.simplified}
                            </span>
                            <span class="font-semibold text-primary">
                              {blank.entry.pinyin}
                            </span>
                            <span class="text-base-content/60">
                              — {format_definitions(blank.entry.definitions, 2)}
                            </span>
                          </p>
                        <% end %>
                      </div>
                      <p
                        :if={@current.sentence.en_text not in [nil, ""]}
                        id="tone-guess-sentence-translation"
                        class="mt-1 text-xs text-base-content/55"
                      >
                        {@current.sentence.en_text}
                      </p>
                    </div>
                  </div>

                  <button
                    id="tone-guess-next"
                    type="button"
                    phx-click="next"
                    class="mt-4 flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    {if last_round?(@q, @total),
                      do: gettext("See results"),
                      else: gettext("Next sentence")}
                    <.icon name="hero-arrow-right" class="size-4" />
                  </button>
                </div>

                <div class="flex flex-col items-center gap-2 pt-1">
                  <button
                    id="tone-guess-replay"
                    type="button"
                    aria-label={gettext("Replay sentence audio")}
                    class="flex size-16 items-center justify-center rounded-full border border-primary/35 bg-primary/10 text-primary shadow-sm transition-all duration-150 hover:bg-primary/20 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <.icon name="hero-speaker-wave" class="size-8" />
                  </button>
                  <p class="text-xs text-base-content/50">{gettext("Tap to replay the sentence")}</p>
                </div>
              </div>
            <% else %>
              <div
                id="tone-guess-arena"
                phx-hook=".ToneSwipe"
                data-question-id={@current.question_id}
                data-answered={to_string(@answered?)}
                data-audio-url={@audio_url || ""}
                data-audio-text={@audio_text || ""}
                data-target-side={@current.target_side}
                class="space-y-4 select-none"
              >
                <audio id="tone-guess-audio" preload="auto" class="hidden"></audio>

                <p
                  :if={not @answered?}
                  class="text-center text-xs font-medium text-base-content/50"
                >
                  {gettext("Swipe left or right — or tap a card — to choose the word you heard.")}
                </p>

                <div id="tone-guess-cards" class="grid grid-cols-2 gap-3 touch-pan-y">
                  <button
                    id="tone-guess-left"
                    type="button"
                    phx-click="answer"
                    phx-value-side="left"
                    phx-value-question-id={@current.question_id}
                    disabled={@answered?}
                    aria-label={gettext("Choose left word")}
                    class={card_class(@answered?, @selected_side, @current.target_side, "left")}
                  >
                    <span class="flex items-center gap-1 text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                      <.icon name="hero-arrow-left" class="size-3.5" />
                      {gettext("Left")}
                    </span>
                    <span class="font-cjk mt-1 break-words text-4xl font-semibold leading-tight tracking-tight sm:text-5xl">
                      {@current.left.simplified}
                    </span>
                    <span class="mt-1 text-lg font-medium text-primary">
                      {@current.left.pinyin}
                    </span>
                    <span
                      :if={@answered?}
                      class="mt-2 line-clamp-2 text-xs leading-relaxed text-base-content/65"
                    >
                      {format_definitions(@current.left.definitions, 1)}
                    </span>
                    <span
                      :if={@answered? and correct_side?(@current.target_side, "left")}
                      class="mt-2 inline-flex items-center gap-1 rounded-full bg-emerald-500/15 px-2 py-0.5 text-[0.65rem] font-semibold text-emerald-700 dark:text-emerald-300"
                    >
                      <.icon name="hero-check" class="size-3" />
                      {gettext("Correct word")}
                    </span>
                  </button>

                  <button
                    id="tone-guess-right"
                    type="button"
                    phx-click="answer"
                    phx-value-side="right"
                    phx-value-question-id={@current.question_id}
                    disabled={@answered?}
                    aria-label={gettext("Choose right word")}
                    class={card_class(@answered?, @selected_side, @current.target_side, "right")}
                  >
                    <span class="flex items-center gap-1 text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                      {gettext("Right")}
                      <.icon name="hero-arrow-right" class="size-3.5" />
                    </span>
                    <span class="font-cjk mt-1 break-words text-4xl font-semibold leading-tight tracking-tight sm:text-5xl">
                      {@current.right.simplified}
                    </span>
                    <span class="mt-1 text-lg font-medium text-primary">
                      {@current.right.pinyin}
                    </span>
                    <span
                      :if={@answered?}
                      class="mt-2 line-clamp-2 text-xs leading-relaxed text-base-content/65"
                    >
                      {format_definitions(@current.right.definitions, 1)}
                    </span>
                    <span
                      :if={@answered? and correct_side?(@current.target_side, "right")}
                      class="mt-2 inline-flex items-center gap-1 rounded-full bg-emerald-500/15 px-2 py-0.5 text-[0.65rem] font-semibold text-emerald-700 dark:text-emerald-300"
                    >
                      <.icon name="hero-check" class="size-3" />
                      {gettext("Correct word")}
                    </span>
                  </button>
                </div>

                <div
                  :if={@answered?}
                  id="tone-guess-feedback"
                  class={feedback_class(@correct?)}
                >
                  <div class="flex items-start gap-3">
                    <span class={[
                      "mt-0.5 flex size-10 shrink-0 items-center justify-center rounded-2xl",
                      if(@correct?,
                        do: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-300",
                        else: "bg-rose-500/15 text-rose-600 dark:text-rose-300"
                      )
                    ]}>
                      <.icon
                        name={if @correct?, do: "hero-check-circle", else: "hero-x-circle"}
                        class="size-6"
                      />
                    </span>
                    <div class="min-w-0 flex-1">
                      <p id="tone-guess-feedback-title" class="text-sm font-semibold">
                        {if @correct?, do: gettext("Correct!"), else: gettext("Not quite")}
                      </p>
                      <p class="mt-0.5 text-sm leading-relaxed text-base-content/75">
                        {gettext("The word was")}
                        <span id="tone-guess-answer-word" class="font-cjk font-semibold">
                          {@target_entry.simplified}
                        </span>
                        <span id="tone-guess-answer-pinyin" class="font-semibold text-primary">
                          {@target_entry.pinyin}
                        </span>
                        <span class="text-base-content/60">
                          — {format_definitions(@target_entry.definitions, 2)}
                        </span>
                      </p>
                    </div>
                  </div>

                  <div
                    id="tone-guess-compare"
                    class="mt-4 rounded-2xl border border-base-300/60 bg-base-100/40 p-3"
                  >
                    <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                      {gettext("Compare both words")}
                    </p>
                    <p class="mt-0.5 text-[0.68rem] leading-snug text-base-content/50">
                      {gettext("Tap a word to hear it and watch its pitch.")}
                    </p>
                    <div class="mt-2 grid grid-cols-2 gap-2">
                      <div class="min-w-0 space-y-2">
                        <button
                          id="tone-guess-compare-left"
                          type="button"
                          data-word-play="true"
                          data-word-side="left"
                          data-audio-url={@left_audio_url || ""}
                          data-audio-text={@current.left.simplified}
                          aria-label={gettext("Play left word audio")}
                          class="flex min-h-11 w-full items-center justify-center gap-2 rounded-xl border border-base-300/70 bg-base-200/60 px-3 py-2 transition-all duration-150 hover:border-primary/50 hover:bg-base-200 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                        >
                          <.icon name="hero-speaker-wave" class="size-4 shrink-0 text-primary" />
                          <span class="font-cjk text-sm font-semibold">
                            {@current.left.simplified}
                          </span>
                          <span class="text-xs font-medium text-primary">
                            {@current.left.pinyin}
                          </span>
                        </button>
                        <p
                          id="tone-guess-compare-left-definition"
                          class="px-1 text-xs leading-relaxed text-base-content/65"
                        >
                          {format_definitions(@current.left.definitions, 2)}
                        </p>
                        <div
                          id="tone-guess-chart-left"
                          phx-hook="ToneGuessChart"
                          phx-update="ignore"
                          data-word-side="left"
                          data-audio-url={@left_audio_url || ""}
                          data-word-text={@current.left.simplified}
                          data-pinyin={@current.left.pinyin}
                          aria-label={
                            gettext("Pitch graph for %{word}", word: @current.left.simplified)
                          }
                          class="min-h-[84px] rounded-xl border border-base-300/60 bg-base-100/60 p-1.5"
                        >
                          <p class="px-1 py-2 text-[0.68rem] leading-snug text-base-content/45">
                            {gettext("Pitch graph appears after your guess.")}
                          </p>
                        </div>
                      </div>
                      <div class="min-w-0 space-y-2">
                        <button
                          id="tone-guess-compare-right"
                          type="button"
                          data-word-play="true"
                          data-word-side="right"
                          data-audio-url={@right_audio_url || ""}
                          data-audio-text={@current.right.simplified}
                          aria-label={gettext("Play right word audio")}
                          class="flex min-h-11 w-full items-center justify-center gap-2 rounded-xl border border-base-300/70 bg-base-200/60 px-3 py-2 transition-all duration-150 hover:border-primary/50 hover:bg-base-200 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                        >
                          <.icon name="hero-speaker-wave" class="size-4 shrink-0 text-primary" />
                          <span class="font-cjk text-sm font-semibold">
                            {@current.right.simplified}
                          </span>
                          <span class="text-xs font-medium text-primary">
                            {@current.right.pinyin}
                          </span>
                        </button>
                        <p
                          id="tone-guess-compare-right-definition"
                          class="px-1 text-xs leading-relaxed text-base-content/65"
                        >
                          {format_definitions(@current.right.definitions, 2)}
                        </p>
                        <div
                          id="tone-guess-chart-right"
                          phx-hook="ToneGuessChart"
                          phx-update="ignore"
                          data-word-side="right"
                          data-audio-url={@right_audio_url || ""}
                          data-word-text={@current.right.simplified}
                          data-pinyin={@current.right.pinyin}
                          aria-label={
                            gettext("Pitch graph for %{word}", word: @current.right.simplified)
                          }
                          class="min-h-[84px] rounded-xl border border-base-300/60 bg-base-100/60 p-1.5"
                        >
                          <p class="px-1 py-2 text-[0.68rem] leading-snug text-base-content/45">
                            {gettext("Pitch graph appears after your guess.")}
                          </p>
                        </div>
                      </div>
                    </div>
                  </div>

                  <button
                    id="tone-guess-next"
                    type="button"
                    phx-click="next"
                    class="mt-4 flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    {if last_round?(@q, @total),
                      do: gettext("See results"),
                      else: gettext("Next word")}
                    <.icon name="hero-arrow-right" class="size-4" />
                  </button>
                </div>

                <div class="flex flex-col items-center gap-2 pt-1">
                  <button
                    id="tone-guess-replay"
                    type="button"
                    aria-label={gettext("Replay word audio")}
                    class="flex size-16 items-center justify-center rounded-full border border-primary/35 bg-primary/10 text-primary shadow-sm transition-all duration-150 hover:bg-primary/20 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <.icon name="hero-speaker-wave" class="size-8" />
                  </button>
                  <p class="text-xs text-base-content/50">{gettext("Tap to replay the word")}</p>
                </div>
              </div>
            <% end %>
        <% end %>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".ToneSwipe">
        export default {
          mounted() {
            this.audio = this.el.querySelector("#tone-guess-audio");
            this.cards = this.el.querySelector("#tone-guess-cards");
            this.leftCard = this.el.querySelector("#tone-guess-left");
            this.rightCard = this.el.querySelector("#tone-guess-right");
            this.lastQuestionId = null;
            this.lastAnswered = null;
            this.currentUrl = "";
            this.currentText = "";
            this.drag = null;
            this.swipedAt = 0;

            this.onPointerDown = (e) => {
              if (this.el.dataset.answered === "true") return;
              if (e.pointerType === "mouse" && e.button !== 0) return;
              if (e.target && e.target.closest && e.target.closest("#tone-guess-replay")) return;

              this.drag = {
                id: e.pointerId,
                startX: e.clientX,
                startY: e.clientY,
                dx: 0,
                dy: 0
              };
              if (this.cards) this.cards.style.transition = "none";
              try {
                if (this.el.setPointerCapture) this.el.setPointerCapture(e.pointerId);
              } catch (_e) {}
            };

            this.onPointerMove = (e) => {
              if (!this.drag || e.pointerId !== this.drag.id) return;
              const dx = e.clientX - this.drag.startX;
              const dy = e.clientY - this.drag.startY;
              this.drag.dx = dx;
              this.drag.dy = dy;

              if (Math.abs(dx) < 6 && Math.abs(dy) < 6) return;
              if (Math.abs(dy) > Math.abs(dx) * 1.4) {
                this.resetCardStyles();
                return;
              }
              if (e.cancelable) e.preventDefault();
              this.applyDrag(dx);
            };

            this.onPointerUp = (e) => {
              if (!this.drag || e.pointerId !== this.drag.id) return;
              const drag = this.drag;
              this.drag = null;
              const dx = e.clientX - drag.startX;
              const dy = e.clientY - drag.startY;
              this.resetCardStyles();

              // Suppress the trailing click whenever the pointer actually moved,
              // so scroll/drag gestures do not accidentally select a card.
              if (Math.abs(dx) > 12 || Math.abs(dy) > 12) this.swipedAt = Date.now();

              if (this.el.dataset.answered === "true") return;
              if (Math.abs(dx) < 60 || Math.abs(dx) <= Math.abs(dy) * 1.2) return;

              const side = dx < 0 ? "left" : "right";
              this.swipedAt = Date.now();
              this.pushEvent("answer", {
                side: side,
                "question-id": this.el.dataset.questionId || ""
              });
            };

            this.onPointerCancel = () => {
              this.drag = null;
              this.resetCardStyles();
            };

            this.onClickCapture = (e) => {
              const target = e.target;

              const replay =
                target && target.closest ? target.closest("#tone-guess-replay") : null;
              if (replay) {
                e.preventDefault();
                e.stopPropagation();
                this.playAudio();
                return;
              }

              const compare =
                target && target.closest ? target.closest("[data-word-play]") : null;
              if (compare) {
                e.preventDefault();
                e.stopPropagation();
                this.playAudio(
                  compare.dataset.audioUrl || "",
                  compare.dataset.audioText || "",
                  compare.dataset.wordSide || ""
                );
                return;
              }

              if (Date.now() - this.swipedAt < 400) {
                e.preventDefault();
                e.stopPropagation();
              }
            };

            this.onAudioError = () => {
              const text = this.currentText || this.el.dataset.audioText || "";
              if (text) this.speak(text);
            };

            this.el.addEventListener("pointerdown", this.onPointerDown);
            this.el.addEventListener("pointermove", this.onPointerMove, {passive: false});
            this.el.addEventListener("pointerup", this.onPointerUp);
            this.el.addEventListener("pointercancel", this.onPointerCancel);
            this.el.addEventListener("click", this.onClickCapture, true);

            if (this.audio) this.audio.addEventListener("error", this.onAudioError);

            this.sync();
          },

          updated() {
            this.sync();
          },

          destroyed() {
            this.el.removeEventListener("pointerdown", this.onPointerDown);
            this.el.removeEventListener("pointermove", this.onPointerMove);
            this.el.removeEventListener("pointerup", this.onPointerUp);
            this.el.removeEventListener("pointercancel", this.onPointerCancel);
            this.el.removeEventListener("click", this.onClickCapture, true);
            if (this.audio) this.audio.removeEventListener("error", this.onAudioError);
            this.stopAudio();
            this.stopSpeech();
          },

          refreshElements() {
            this.audio = this.el.querySelector("#tone-guess-audio");
            this.cards = this.el.querySelector("#tone-guess-cards");
            this.leftCard = this.el.querySelector("#tone-guess-left");
            this.rightCard = this.el.querySelector("#tone-guess-right");
          },

          sync() {
            this.refreshElements();
            const questionId = this.el.dataset.questionId || "";
            const answered = this.el.dataset.answered === "true";

            if (questionId !== this.lastQuestionId) {
              this.lastQuestionId = questionId;
              this.lastAnswered = answered;
              this.drag = null;
              this.resetCardStyles();
              this.currentUrl = "";
              this.currentText = this.el.dataset.audioText || "";
              this.stopSpeech();
              this.stopAudio();
              if (questionId && !answered) this.playAudio();
            } else if (this.lastAnswered === true && !answered) {
              // Browser Back can restore an unanswered question with the same ID.
              this.lastAnswered = false;
              this.drag = null;
              this.resetCardStyles();
              this.stopSpeech();
              this.stopAudio();
              if (questionId) this.playAudio();
            } else if (answered) {
              this.lastAnswered = true;
              this.drag = null;
              this.resetCardStyles();
            }
          },

          applyDrag(dx) {
            if (!this.cards) return;
            const clamped = Math.max(-140, Math.min(140, dx));
            const rotate = Math.max(-8, Math.min(8, dx * 0.05));
            this.cards.style.transform = `translateX(${clamped}px) rotate(${rotate}deg)`;

            if (this.leftCard) {
              this.leftCard.style.transform = dx < -20 ? "scale(1.04)" : "scale(0.98)";
              this.leftCard.style.opacity = dx > 20 ? "0.65" : "1";
            }
            if (this.rightCard) {
              this.rightCard.style.transform = dx > 20 ? "scale(1.04)" : "scale(0.98)";
              this.rightCard.style.opacity = dx < -20 ? "0.65" : "1";
            }
          },

          resetCardStyles() {
            if (this.cards) {
              this.cards.style.transition = "";
              this.cards.style.transform = "";
              this.cards.style.opacity = "";
            }
            [this.leftCard, this.rightCard].forEach((el) => {
              if (!el) return;
              el.style.transform = "";
              el.style.opacity = "";
            });
          },

          playAudio(url = null, text = null, side = null) {
            this.stopSpeech();
            const audioUrl = url !== null ? url : (this.el.dataset.audioUrl || "");
            const audioText = text !== null ? text : (this.el.dataset.audioText || "");
            const wordSide = side !== null ? side : (this.el.dataset.targetSide || "");
            this.currentText = audioText;

            if (wordSide) {
              window.dispatchEvent(
                new CustomEvent("tone-guess:word-play", {
                  detail: {side: wordSide, url: audioUrl, text: audioText}
                })
              );
            }

            if (this.audio && audioUrl) {
              if (this.currentUrl !== audioUrl) {
                this.currentUrl = audioUrl;
                this.audio.src = audioUrl;
              }
              try { this.audio.currentTime = 0; } catch (_e) {}
              try {
                const promise = this.audio.play();
                if (promise && promise.catch) promise.catch(() => {});
              } catch (_e) {}
              return;
            }

            this.stopAudio();
            this.speak(audioText);
          },

          stopAudio() {
            if (!this.audio) return;
            try { this.audio.pause(); } catch (_e) {}
          },

          speak(text) {
            if (!text || !("speechSynthesis" in window)) return;
            try {
              window.speechSynthesis.cancel();
              const utterance = new SpeechSynthesisUtterance(text);
              utterance.lang = "zh-CN";
              utterance.rate = 0.9;
              const voices = window.speechSynthesis.getVoices
                ? window.speechSynthesis.getVoices()
                : [];
              const zhVoice = voices.find((voice) =>
                (voice.lang || "").toLowerCase().startsWith("zh")
              );
              if (zhVoice) utterance.voice = zhVoice;
              window.speechSynthesis.speak(utterance);
            } catch (_e) {}
          },

          stopSpeech() {
            if (!("speechSynthesis" in window)) return;
            try { window.speechSynthesis.cancel(); } catch (_e) {}
          }
        };
      </script>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".SentenceAudio">
        export default {
          mounted() {
            this.audio = this.el.querySelector("#tone-guess-audio");
            this.lastQuestionId = null;
            this.lastAnswered = null;
            this.currentUrl = "";

            this.onClick = (e) => {
              const replay =
                e.target && e.target.closest ? e.target.closest("#tone-guess-replay") : null;
              if (replay) {
                e.preventDefault();
                this.playAudio();
              }
            };

            this.onAudioError = () => {
              const text = this.el.dataset.audioText || "";
              if (text) this.speak(text);
            };

            this.el.addEventListener("click", this.onClick);
            if (this.audio) this.audio.addEventListener("error", this.onAudioError);

            this.sync();
          },

          updated() {
            this.sync();
          },

          destroyed() {
            this.el.removeEventListener("click", this.onClick);
            if (this.audio) this.audio.removeEventListener("error", this.onAudioError);
            this.stopAudio();
            this.stopSpeech();
          },

          sync() {
            this.audio = this.el.querySelector("#tone-guess-audio");
            const questionId = this.el.dataset.questionId || "";
            const answered = this.el.dataset.answered === "true";

            if (questionId !== this.lastQuestionId) {
              this.lastQuestionId = questionId;
              this.lastAnswered = answered;
              this.currentUrl = "";
              this.stopSpeech();
              this.stopAudio();
              if (questionId && !answered) this.playAudio();
            } else if (this.lastAnswered === true && !answered) {
              // Browser Back can restore an unanswered question with the same ID.
              this.lastAnswered = false;
              this.stopSpeech();
              this.stopAudio();
              if (questionId) this.playAudio();
            } else if (answered) {
              this.lastAnswered = true;
            }
          },

          playAudio() {
            this.stopSpeech();
            const url = this.el.dataset.audioUrl || "";
            const text = this.el.dataset.audioText || "";

            if (this.audio && url) {
              if (this.currentUrl !== url) {
                this.currentUrl = url;
                this.audio.src = url;
              }
              try { this.audio.currentTime = 0; } catch (_e) {}
              try {
                const promise = this.audio.play();
                if (promise && promise.catch) promise.catch(() => {});
              } catch (_e) {}
              return;
            }

            this.speak(text);
          },

          stopAudio() {
            if (!this.audio) return;
            try { this.audio.pause(); } catch (_e) {}
          },

          speak(text) {
            if (!text || !("speechSynthesis" in window)) return;
            try {
              window.speechSynthesis.cancel();
              const utterance = new SpeechSynthesisUtterance(text);
              utterance.lang = "zh-CN";
              utterance.rate = 0.9;
              const voices = window.speechSynthesis.getVoices
                ? window.speechSynthesis.getVoices()
                : [];
              const zhVoice = voices.find((voice) =>
                (voice.lang || "").toLowerCase().startsWith("zh")
              );
              if (zhVoice) utterance.voice = zhVoice;
              window.speechSynthesis.speak(utterance);
            } catch (_e) {}
          },

          stopSpeech() {
            if (!("speechSynthesis" in window)) return;
            try { window.speechSynthesis.cancel(); } catch (_e) {}
          }
        };
      </script>
    </Layouts.app>
    """
  end

  defp assign_session_defaults(socket) do
    socket
    |> assign(:setup?, true)
    |> assign(:source, nil)
    |> assign(:hsk_level, nil)
    |> assign(:seed, nil)
    |> assign(:q, 0)
    |> assign(:rounds, [])
    |> assign(:total, 0)
    |> assign(:answered_count, 0)
    |> assign(:correct_count, 0)
    |> assign(:answered?, false)
    |> assign(:selected_side, nil)
    |> assign(:correct?, nil)
    |> assign(:finished?, false)
    |> assign(:current, nil)
    |> assign(:target_entry, nil)
    |> assign(:audio_url, nil)
    |> assign(:audio_text, nil)
    |> assign(:left_audio_url, nil)
    |> assign(:right_audio_url, nil)
    |> assign(:selected_answers, [])
    |> assign(:sentence_segments, [])
    |> assign(:my_words_count, 0)
    |> assign(:session_entry_ids, [])
  end

  defp canonicalise_setup_params(socket, params) do
    if canonical_params_match?(params, %{}) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: @session_path, replace: true)}
    end
  end

  defp apply_session_params(socket, params, source, hsk_level) do
    seed = parse_seed(params["seed"]) || random_seed()

    entry_ids =
      if source == :my_words do
        parse_entry_ids(params["words"]) ||
          socket.assigns.current_user.id |> user_entry_ids() |> Enum.uniq() |> Enum.sort()
      else
        []
      end

    rounds = build_rounds(socket, source, hsk_level, seed, entry_ids)
    total = length(rounds)
    q = min(parse_non_negative_int(params["q"]) || 0, total)
    current = Enum.at(rounds, q)

    {picked, selected_answers, answered?, correct?, answered_count} =
      case source do
        :sentence ->
          blanks = if current, do: current.blanks, else: []
          answers = validate_answers(parse_answers(params["ans"], length(blanks)), blanks)
          complete? = current != nil and blanks != [] and Enum.all?(answers, &is_integer/1)
          correct? = complete? and sentence_answers_correct?(blanks, answers)
          {nil, answers, complete?, correct?, min(q, total) + if(complete?, do: 1, else: 0)}

        _word_source ->
          picked = parse_picked(params["picked"])
          answered? = current != nil and picked != nil
          correct? = answered? and picked == Atom.to_string(current.target_side)
          answered_count = min(q, total) + if(answered?, do: 1, else: 0)
          {if(answered?, do: picked, else: nil), [], answered?, correct?, answered_count}
      end

    correct_count = min(parse_non_negative_int(params["c"]) || 0, answered_count)
    finished? = total == 0 or q >= total

    socket =
      socket
      |> assign(:setup?, false)
      |> assign(:source, source)
      |> assign(:hsk_level, hsk_level)
      |> assign(:seed, seed)
      |> assign(:q, q)
      |> assign(:rounds, rounds)
      |> assign(:total, total)
      |> assign(:answered_count, answered_count)
      |> assign(:correct_count, correct_count)
      |> assign(:answered?, answered?)
      |> assign(:session_entry_ids, entry_ids)
      |> assign(:selected_side, picked)
      |> assign(:selected_answers, selected_answers)
      |> assign(:correct?, correct?)
      |> assign(:finished?, finished?)
      |> assign_current()

    ans = if source == :sentence, do: encode_answers(selected_answers), else: nil

    expected =
      build_params(source, hsk_level, seed, q, picked, correct_count, ans, words: entry_ids)

    if canonical_params_match?(params, expected) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: tone_guess_path(expected), replace: true)}
    end
  end

  defp build_rounds(_socket, :sentence, hsk_level, seed, _entry_ids) do
    [hsk_level: hsk_level, limit: @round_limit, seed: seed]
    |> SentenceRounds.list_rounds()
    |> Enum.with_index()
    |> Enum.map(fn {round, index} ->
      Map.put(round, :question_id, "#{index}-#{round.question_key}")
    end)
  end

  defp build_rounds(_socket, :difficulty, difficulty, seed, _entry_ids) do
    [difficulty: difficulty, limit: @round_limit, seed: seed]
    |> TonePairs.list_rounds()
    |> Enum.with_index()
    |> Enum.map(fn {round, index} ->
      Map.put(round, :question_id, "#{index}-#{round.left.id}-#{round.right.id}")
    end)
  end

  defp build_rounds(_socket, :my_words, _level, seed, entry_ids) do
    TonePairs.list_rounds(entry_ids: entry_ids, limit: @round_limit, seed: seed)
    |> Enum.with_index()
    |> Enum.map(fn {round, index} ->
      Map.put(round, :question_id, "#{index}-#{round.left.id}-#{round.right.id}")
    end)
  end

  defp build_rounds(_socket, _source, _level, seed, _entry_ids) do
    TonePairs.list_rounds(limit: @round_limit, seed: seed)
    |> Enum.with_index()
    |> Enum.map(fn {round, index} ->
      Map.put(round, :question_id, "#{index}-#{round.left.id}-#{round.right.id}")
    end)
  end

  defp parse_set(params) do
    case params["set"] do
      "difficulty" ->
        case TonePools.normalize_level(params["level"]) do
          nil -> :setup
          level -> {:session, :difficulty, level}
        end

      "hsk" ->
        case parse_level(params["level"]) do
          nil -> :setup
          level -> {:session, :difficulty, legacy_difficulty(level)}
        end

      "my" ->
        {:session, :my_words, nil}

      "sentence" ->
        case parse_level(params["level"]) do
          nil -> :setup
          level -> {:session, :sentence, level}
        end

      _other ->
        :setup
    end
  end

  defp parse_seed(value), do: parse_non_negative_int(value)

  defp parse_picked("left"), do: "left"
  defp parse_picked("right"), do: "right"
  defp parse_picked(_value), do: nil

  defp parse_answers(value, count) when is_binary(value) and count > 0 do
    value
    |> String.split(",", trim: false)
    |> Enum.map(fn part ->
      case Integer.parse(String.trim(part)) do
        {parsed, ""} when parsed > 0 -> parsed
        _ -> nil
      end
    end)
    |> pad_answers(count)
  end

  defp parse_answers(_value, _count), do: []

  defp pad_answers(answers, count) do
    answers = Enum.take(answers, count)
    answers ++ List.duplicate(nil, max(count - length(answers), 0))
  end

  defp validate_answers(answers, blanks) do
    blanks
    |> Enum.with_index()
    |> Enum.map(fn {blank, index} ->
      answer = Enum.at(answers, index)
      if Enum.any?(blank.options, &(&1.id == answer)), do: answer, else: nil
    end)
  end

  defp encode_answers(answers) do
    if Enum.any?(answers, &is_integer/1) do
      Enum.map_join(answers, ",", fn
        id when is_integer(id) -> Integer.to_string(id)
        _ -> ""
      end)
    end
  end

  defp sentence_answers_correct?(blanks, selected_answers) do
    Enum.zip(blanks, selected_answers)
    |> Enum.all?(fn {blank, selected_id} -> blank.entry.id == selected_id end)
  end

  defp parse_non_negative_int(value) when is_integer(value) and value >= 0, do: value

  defp parse_non_negative_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed >= 0 and parsed <= 999_999_999 -> parsed
      _ -> nil
    end
  end

  defp parse_non_negative_int(_value), do: nil

  defp parse_non_negative_int_param(value) when is_integer(value) and value >= 0,
    do: {:ok, value}

  defp parse_non_negative_int_param(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed >= 0 -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_non_negative_int_param(_value), do: :error

  defp random_seed, do: :rand.uniform(999_999_999)

  defp build_params(source, level, seed, q, picked, correct_count, ans \\ nil, opts \\ []) do
    set =
      case source do
        :my_words -> "my"
        :sentence -> "sentence"
        :difficulty -> "difficulty"
        _other -> "hsk"
      end

    level_param =
      case source do
        :difficulty -> level && Atom.to_string(level)
        :sentence -> level && Integer.to_string(level)
        :hsk -> level && Integer.to_string(level)
        _other -> nil
      end

    %{
      "set" => set,
      "seed" => Integer.to_string(seed),
      "q" => Integer.to_string(q)
    }
    |> maybe_put("level", level_param)
    |> maybe_put("picked", picked)
    |> maybe_put("ans", ans)
    |> maybe_put(
      "words",
      if(source == :my_words, do: encode_entry_ids(Keyword.get(opts, :words)))
    )
    |> maybe_put(
      "c",
      if(is_integer(correct_count) and correct_count > 0, do: to_string(correct_count))
    )
  end

  defp encode_entry_ids(ids) when is_list(ids) do
    case ids |> Enum.filter(&is_integer/1) |> Enum.uniq() |> Enum.sort() do
      [] -> nil
      ids -> Enum.map_join(ids, ",", &Integer.to_string/1)
    end
  end

  defp encode_entry_ids(_), do: nil

  defp parse_entry_ids(value) when is_binary(value) and value != "" do
    parsed =
      value
      |> String.split(",", trim: false)
      |> Enum.map(fn part ->
        case Integer.parse(String.trim(part)) do
          {parsed, ""} when parsed > 0 -> parsed
          _ -> nil
        end
      end)

    if Enum.all?(parsed, &is_integer/1) do
      parsed |> Enum.uniq() |> Enum.sort()
    else
      nil
    end
  end

  defp parse_entry_ids(_value), do: nil

  defp maybe_put(params, _key, nil), do: params
  defp maybe_put(params, _key, ""), do: params
  defp maybe_put(params, key, value), do: Map.put(params, key, value)

  defp tone_guess_path(params) do
    case URI.encode_query(params) do
      "" -> @session_path
      query -> @session_path <> "?" <> query
    end
  end

  defp canonical_params_match?(params, expected) do
    normalized =
      params
      |> Map.take(@url_param_keys)
      |> Enum.reject(fn {key, value} ->
        value in [nil, ""] or (key == "c" and value in ["0", 0])
      end)
      |> Map.new()

    normalized == expected
  end

  defp load_setup_counts(socket) do
    user_id = socket.assigns.current_user.id
    words = Vocabulary.list_saved_words(user_id, status: :all)
    assign(socket, :my_words_count, length(words))
  end

  defp user_entry_ids(user_id) do
    user_id
    |> Vocabulary.list_saved_words(status: :all)
    |> Enum.map(& &1.dictionary_entry_id)
  end

  defp parse_level(level) when is_integer(level) and level in 1..9, do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {parsed, ""} when parsed in 1..9 -> parsed
      _ -> nil
    end
  end

  defp parse_level(_level), do: nil

  defp legacy_difficulty(level) when level in 1..2, do: :easy
  defp legacy_difficulty(level) when level in 3..4, do: :medium
  defp legacy_difficulty(level) when level in 5..6, do: :hard
  defp legacy_difficulty(level) when level in 7..9, do: :expert

  defp selection_label(:difficulty, difficulty) do
    case TonePools.meta(difficulty) do
      %{label: label} -> label
      _ -> gettext("Words")
    end
  end

  defp selection_label(:hsk, level) when is_integer(level) do
    gettext("HSK %{level}", level: level)
  end

  defp selection_label(:my_words, _level), do: gettext("My words")

  defp selection_label(:sentence, level) when is_integer(level) do
    gettext("HSK %{level} sentences", level: level)
  end

  defp selection_label(_source, _level), do: gettext("Words")

  defp difficulty_label(difficulty) do
    case TonePools.meta(difficulty) do
      %{label: label} -> label
      _ -> gettext("Difficulty")
    end
  end

  defp empty_title(:difficulty, difficulty) do
    gettext("No %{level} tone pairs yet", level: difficulty_label(difficulty))
  end

  defp empty_title(:hsk, level) when is_integer(level) do
    gettext("No tone pairs at HSK %{level}", level: level)
  end

  defp empty_title(:my_words, _level), do: gettext("No tone pairs in your words")

  defp empty_title(:sentence, level) when is_integer(level) do
    gettext("No sentence questions at HSK %{level}", level: level)
  end

  defp empty_title(_source, _level), do: gettext("No tone pairs yet")

  defp empty_description(:difficulty, difficulty) do
    gettext(
      "The %{level} word pool doesn't have two dictionary words with the same sound and different tones yet. Try another level or your own words.",
      level: difficulty_label(difficulty)
    )
  end

  defp empty_description(:hsk, level) when is_integer(level) do
    gettext(
      "HSK %{level} doesn't have two words with the same sound and different tones yet. Try another level or your own words.",
      level: level
    )
  end

  defp empty_description(:my_words, _level) do
    gettext("Save at least two words that share a sound with different tones, then come back.")
  end

  defp empty_description(:sentence, level) when is_integer(level) do
    gettext(
      "HSK %{level} needs a published sentence with a word that has a tone partner in the dictionary.",
      level: level
    )
  end

  defp empty_description(_source, _level) do
    gettext("Tone guess needs dictionary words with the same sound and different tones.")
  end

  defp assign_current(socket) do
    case Enum.at(socket.assigns.rounds, socket.assigns.q) do
      nil ->
        socket
        |> assign(:current, nil)
        |> assign(:target_entry, nil)
        |> assign(:audio_url, nil)
        |> assign(:audio_text, nil)
        |> assign(:left_audio_url, nil)
        |> assign(:right_audio_url, nil)
        |> assign(:sentence_segments, [])

      %{sentence: sentence, blanks: blanks} = round ->
        socket
        |> assign(:current, round)
        |> assign(:target_entry, nil)
        |> assign(:audio_url, sentence_audio_url(sentence))
        |> assign(:audio_text, sentence.zh_text)
        |> assign(:left_audio_url, nil)
        |> assign(:right_audio_url, nil)
        |> assign(
          :sentence_segments,
          build_sentence_segments(sentence, blanks, socket.assigns.selected_answers)
        )

      round ->
        target = target_entry(round)

        socket
        |> assign(:current, round)
        |> assign(:target_entry, target)
        |> assign(:audio_url, word_audio_url(target))
        |> assign(:audio_text, target.simplified)
        |> assign(:left_audio_url, word_audio_url(round.left))
        |> assign(:right_audio_url, word_audio_url(round.right))
        |> assign(:sentence_segments, [])
    end
  end

  defp build_sentence_segments(sentence, blanks, selected_answers) do
    sentence.zh_text
    |> ReaderHelpers.build_segments(sentence.tokens || [])
    |> Enum.map(fn
      %{type: :token, token: token, surface: surface} ->
        case Enum.find(blanks, &(&1.token_position == token.position)) do
          nil ->
            %{type: :text, text: surface}

          blank ->
            selected_id = Enum.at(selected_answers, blank.index)
            selected_entry = Enum.find(blank.options, &(&1.id == selected_id))

            %{
              type: :blank,
              index: blank.index,
              blank: blank,
              selected_entry: selected_entry
            }
        end

      %{type: :text, text: text} ->
        %{type: :text, text: text}
    end)
  end

  defp target_entry(%{target_side: :left, left: left}), do: left
  defp target_entry(%{target_side: :right, right: right}), do: right

  defp word_audio_url(%{audio_url: key}), do: storage_url(key)
  defp word_audio_url(_entry), do: nil

  defp sentence_audio_url(%{audio_url: key}), do: storage_url(key)
  defp sentence_audio_url(_sentence), do: nil

  defp storage_url(key) when is_binary(key) do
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

  defp storage_url(_key), do: nil

  defp question_number(answered_count, true), do: max(answered_count, 1)
  defp question_number(answered_count, false), do: answered_count + 1

  defp progress_percent(_answered_count, total) when total <= 0, do: 0

  defp progress_percent(answered_count, total) do
    answered_count
    |> Kernel.*(100)
    |> div(total)
    |> min(100)
    |> max(0)
  end

  defp last_round?(q, total) when is_integer(q) and is_integer(total),
    do: total > 0 and q == total - 1

  defp last_round?(_q, _total), do: false

  defp correct_side?(target_side, side), do: Atom.to_string(target_side) == side

  defp card_class(false, _selected_side, _target_side, _side) do
    [
      "relative flex min-h-60 w-full cursor-grab flex-col items-center justify-center rounded-3xl border border-base-300/70 bg-gradient-to-br from-base-200/90 via-base-200/70 to-base-100/60 p-4 text-center shadow-sm transition-all duration-200 hover:-translate-y-0.5 hover:border-primary/50 hover:shadow-md active:scale-[0.98] active:cursor-grabbing focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
    ]
  end

  defp card_class(true, selected_side, target_side, side) do
    condition =
      cond do
        correct_side?(target_side, side) -> "border-emerald-500/60 bg-emerald-500/10"
        selected_side == side -> "border-rose-500/60 bg-rose-500/10"
        true -> "border-base-300/50 bg-base-200/40 opacity-55"
      end

    [
      "relative flex min-h-60 w-full flex-col items-center justify-center rounded-3xl border p-4 text-center shadow-sm transition-all duration-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
      condition
    ]
  end

  defp feedback_class(true) do
    "rounded-3xl border border-emerald-500/40 bg-emerald-500/10 p-4 shadow-sm"
  end

  defp feedback_class(_correct?) do
    "rounded-3xl border border-rose-500/40 bg-rose-500/10 p-4 shadow-sm"
  end

  defp blank_prompt(0, 1), do: gettext("Guess the missing word")

  defp blank_prompt(index, total) do
    gettext("Guess word %{number} of %{total}", number: index + 1, total: total)
  end

  defp selected_answer(selected_answers, index) do
    Enum.at(selected_answers || [], index)
  end

  defp sentence_blank_class(%{selected_entry: nil}, _answered?) do
    "inline-flex min-h-10 min-w-12 items-center justify-center rounded-xl border border-dashed border-primary/50 bg-primary/10 px-2 align-middle text-primary"
  end

  defp sentence_blank_class(_segment, false) do
    "inline-flex min-h-10 min-w-12 items-center justify-center rounded-xl border border-primary/50 bg-primary/15 px-2 align-middle text-primary"
  end

  defp sentence_blank_class(%{selected_entry: entry, blank: %{entry: target}}, true) do
    if entry.id == target.id do
      "inline-flex min-h-10 min-w-12 items-center justify-center rounded-xl border border-emerald-500/60 bg-emerald-500/10 px-2 align-middle text-emerald-700 dark:text-emerald-300"
    else
      "inline-flex min-h-10 min-w-12 items-center justify-center rounded-xl border border-rose-500/60 bg-rose-500/10 px-2 align-middle text-rose-700 dark:text-rose-300"
    end
  end

  defp sentence_option_class(answered?, selected_id, target_id, option_id) do
    base =
      "relative flex min-h-24 w-full flex-col items-center justify-center rounded-2xl border p-3 text-center shadow-sm transition-all duration-150 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"

    condition =
      cond do
        answered? and option_id == target_id ->
          "border-emerald-500/60 bg-emerald-500/10"

        answered? and option_id == selected_id ->
          "border-rose-500/60 bg-rose-500/10"

        answered? ->
          "border-base-300/50 bg-base-200/40 opacity-55"

        selected_id == option_id ->
          "border-primary/60 bg-primary/10"

        true ->
          "border-base-300/70 bg-base-200/50 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-base-200"
      end

    [base, condition]
  end
end
