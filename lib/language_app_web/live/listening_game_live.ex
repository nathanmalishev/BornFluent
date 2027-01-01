defmodule LanguageAppWeb.ListeningGameLive do
  @moduledoc """
  Listening game (`/vocab/listen`), requires authentication.

  The learner picks a level for the current language (HSK 1..9 for Chinese,
  CEFR A1..C2 for Spanish), hears ten published library sentences one at a
  time, and types what they understood. `LanguageApp.Content.ListeningGrader`
  scores each answer 0-100 through DeepSeek; 80 or above passes. For Chinese,
  only answers written in Chinese characters can score 100; pinyin and English
  answers are capped at 90. For Spanish, only a correct Spanish sentence can
  score 100; English translations are capped at 90.

  All resumable state is encoded in URL query params and applied through
  `handle_params/3`: `level`, `seed`, `q`, `a` (current submitted answer),
  `s` (current score), `r` (comma-separated prior scores), `m`
  (comma-separated missed sentence ids snapshotted for this session), and `o`
  (comma-separated ordered sentence ids snapshotted for this session). A
  pending answer (`a` without `s`) triggers async grading, so a reload or
  reconnect re-runs grading and restores the pending screen. Grading results
  from stale URL states are ignored. Sentences answered below 80 are stored in
  `LanguageApp.Library.ListeningMisses`; passing clears the miss. At most three
  unresolved misses are focused in a game; the remaining rounds come from the
  recency-ordered pool. Every graded
  sentence updates `LanguageApp.Library.ListeningHistory`, so new games prefer
  unseen sentences and then the least recently practiced ones instead of
  immediately repeating a just-finished sentence. The `o` snapshot keeps the
  current session's round order stable while grading updates recency.

  The setup screen also links to the numbers-only games:
  `LanguageAppWeb.NumbersListenLive` (`/vocab/listen/numbers`) and
  `LanguageAppWeb.NumberSpotLive` (`/vocab/listen/numbers/spot`).
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.Content.ListeningGrader
  alias LanguageApp.Languages
  alias LanguageApp.Library
  alias LanguageApp.Library.{ListeningHistory, ListeningMisses, ListeningRounds}
  alias LanguageApp.RateLimiter
  alias LanguageApp.Storage

  @round_limit 10
  @max_focus_misses 3
  @url_param_keys ~w(level seed q a s r m o)
  @session_path "/vocab/listen"
  @rate_limit 30
  @rate_window_ms 300_000
  @grade_receive_timeout 30_000
  @grade_max_retries 1
  @passing_score ListeningGrader.passing_score()
  @max_answer_graphemes ListeningGrader.max_answer_graphemes()

  @impl true
  def mount(
        _params,
        _session,
        %{assigns: %{language_features: %{listening_game: false}}} = socket
      ) do
    {:ok,
     socket
     |> put_flash(:error, gettext("This feature is not available for this language yet."))
     |> redirect(to: language_home_path(socket.assigns.language))}
  end

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Listening game")
      |> assign(:noindex, true)
      |> assign(:levels, Languages.levels(socket.assigns.language))
      |> assign(:round_limit, @round_limit)
      |> assign(:passing_score, @passing_score)
      |> assign(:max_answer_graphemes, @max_answer_graphemes)
      |> assign(:available_counts, %{})
      |> assign(:route_prefix, "")
      |> assign_session_defaults()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, uri, socket) do
    prefix = route_prefix(URI.parse(uri).path || "/")
    socket = assign(socket, :route_prefix, prefix)

    with level when not is_nil(level) <-
           parse_level(socket.assigns.language, params["level"]),
         seed when not is_nil(seed) <- parse_seed(params["seed"]) do
      apply_session_params(socket, params, level, seed)
    else
      _ -> apply_setup_params(socket, params)
    end
  end

  @impl true
  def handle_event("choose_level", %{"level" => level}, socket) do
    with level when not is_nil(level) <- parse_level(socket.assigns.language, level),
         true <- playable_level?(socket.assigns.available_counts, level) do
      seed = random_seed()
      focus_ids = load_focus_ids(socket, level)
      sentence_ids = fresh_sentence_ids(socket, level, seed, focus_ids)

      params = session_params(level, seed, 0, [], nil, nil, focus_ids, sentence_ids)

      {:noreply,
       push_patch(socket,
         to: listening_path(params, socket.assigns.route_prefix, socket.assigns.language)
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("submit_answer", %{"answer" => raw}, socket)
      when is_binary(raw) do
    with true <- answerable?(socket),
         true <- socket.assigns.answer == nil,
         {:ok, normalized} <- ListeningGrader.normalize_answer(raw) do
      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.q,
          socket.assigns.history,
          normalized,
          nil,
          socket.assigns.focus_ids,
          socket.assigns.sentence_ids
        )

      {:noreply,
       socket
       |> assign(:answer_error, nil)
       |> push_patch(
         to: listening_path(params, socket.assigns.route_prefix, socket.assigns.language)
       )}
    else
      {:error, :invalid_answer} ->
        {:noreply,
         assign(socket, :answer_error, answer_error_message(socket.assigns.language, raw))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("submit_answer", _params, socket) do
    {:noreply, assign(socket, :answer_error, answer_error_message(socket.assigns.language, nil))}
  end

  def handle_event("retry_grade", _params, socket) do
    if answerable?(socket) and socket.assigns.pending? do
      socket =
        socket
        |> assign(:grade_error, nil)
        |> assign(:grade_error_key, nil)
        |> assign(:grading_key, nil)

      {:noreply, maybe_start_grading(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("next", _params, socket) do
    if answerable?(socket) and socket.assigns.graded? and socket.assigns.q < @round_limit do
      history = socket.assigns.history ++ [socket.assigns.score]

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          length(history),
          history,
          nil,
          nil,
          socket.assigns.focus_ids,
          socket.assigns.sentence_ids
        )

      {:noreply,
       push_patch(socket,
         to: listening_path(params, socket.assigns.route_prefix, socket.assigns.language)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("restart", _params, socket) do
    if is_integer(socket.assigns.level) do
      level = socket.assigns.level
      seed = random_seed()
      focus_ids = load_focus_ids(socket, level)
      sentence_ids = fresh_sentence_ids(socket, level, seed, focus_ids)
      params = session_params(level, seed, 0, [], nil, nil, focus_ids, sentence_ids)

      {:noreply,
       push_patch(socket,
         to: listening_path(params, socket.assigns.route_prefix, socket.assigns.language)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("change_level", _params, socket) do
    {:noreply,
     push_patch(socket,
       to:
         route_language_path(socket.assigns.route_prefix, socket.assigns.language, @session_path)
     )}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:grade_answer, {:ok, {key, {:ok, %{score: score}}}}, socket) do
    if current_grading_key?(socket, key) and socket.assigns.pending? do
      socket = assign(socket, :grading_key, nil)
      record_listening_result(socket, score)

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.q,
          socket.assigns.history,
          socket.assigns.answer,
          score,
          socket.assigns.focus_ids,
          socket.assigns.sentence_ids
        )

      {:noreply,
       push_patch(socket,
         to: listening_path(params, socket.assigns.route_prefix, socket.assigns.language)
       )}
    else
      {:noreply, clear_grading_key(socket, key)}
    end
  end

  def handle_async(:grade_answer, {:ok, {key, {:error, reason}}}, socket) do
    if current_grading_key?(socket, key) do
      {:noreply,
       socket
       |> assign(:grading_key, nil)
       |> assign(:grade_error_key, key)
       |> assign(:grade_error, reason)}
    else
      {:noreply, clear_grading_key(socket, key)}
    end
  end

  def handle_async(:grade_answer, {:exit, _reason}, socket) do
    if socket.assigns.pending? and is_tuple(socket.assigns.grading_key) do
      key = socket.assigns.grading_key

      {:noreply,
       socket
       |> assign(:grading_key, nil)
       |> assign(:grade_error_key, key)
       |> assign(:grade_error, :grade_failed)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
      <div id="listening-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Listening")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Listening game")}</h1>
            <p class="text-sm text-base-content/70">
              {if @setup?,
                do: listening_setup_subtitle(@language),
                else: gettext("Hear the sentence and type what you understood.")}
            </p>
          </div>
          <.link
            id="listening-back-link"
            navigate={language_path(@language, ~p"/vocab")}
            aria-label={gettext("Back to vocabulary")}
            class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-left" class="size-5" />
          </.link>
        </header>

        <%= cond do %>
          <% @setup? -> %>
            <div id="listening-setup" class="space-y-5">
              <section class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-5 shadow-sm">
                <div class="flex items-start gap-3">
                  <span class="flex size-11 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                    <.icon name="hero-language" class="size-5" />
                  </span>
                  <div class="min-w-0">
                    <h2 class="text-base font-semibold tracking-tight">
                      {gettext("Choose your level")}
                    </h2>
                    <p class="mt-0.5 text-sm leading-relaxed text-base-content/65">
                      {listening_setup_intro(@language)}
                    </p>
                  </div>
                </div>
              </section>

              <section id="listening-levels" class="space-y-2">
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {listening_levels_heading(@language)}
                </h2>
                <div class="grid grid-cols-3 gap-2">
                  <button
                    :for={level <- @levels}
                    id={"listening-level-#{level}"}
                    type="button"
                    phx-click="choose_level"
                    phx-value-level={level}
                    disabled={@available_counts[level] < @round_limit}
                    class={[
                      "flex min-h-24 flex-col items-center justify-center gap-1 rounded-2xl border px-3 py-3 text-center shadow-sm transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                      if(@available_counts[level] >= @round_limit,
                        do:
                          "border-primary/25 bg-primary/5 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10 active:scale-[0.98]",
                        else: "cursor-not-allowed border-base-300/50 bg-base-200/30 opacity-55"
                      )
                    ]}
                  >
                    <span class="text-lg font-semibold tracking-tight">
                      {level_label(@language, level)}
                    </span>
                    <span
                      id={"listening-level-#{level}-count"}
                      class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50"
                    >
                      {if @available_counts[level] >= @round_limit,
                        do: gettext("%{count} sentences", count: @available_counts[level]),
                        else:
                          gettext("%{count} / %{need} needed",
                            count: @available_counts[level],
                            need: @round_limit
                          )}
                    </span>
                    <span
                      :if={(@missed_counts[level] || 0) > 0}
                      id={"listening-level-#{level}-missed"}
                      class="text-[0.6rem] font-semibold uppercase tracking-wider text-primary"
                    >
                      {gettext("%{count} to review", count: @missed_counts[level])}
                    </span>
                  </button>
                </div>
              </section>

              <section
                :if={@language_features[:number_games]}
                id="listening-numbers-hub"
                class="space-y-2"
              >
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("Numbers only")}
                </h2>
                <div class="grid gap-2 sm:grid-cols-2">
                  <.link
                    id="listening-numbers-practice-link"
                    navigate={language_path(@language, ~p"/vocab/listen/numbers")}
                    class="flex items-center gap-3 rounded-2xl border border-primary/25 bg-primary/5 px-4 py-3 shadow-sm transition-all hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10"
                  >
                    <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/15 text-primary">
                      <.icon name="hero-hashtag" class="size-5" />
                    </span>
                    <span class="min-w-0">
                      <span class="block text-sm font-semibold tracking-tight">{gettext(
                        "Number listening"
                      )}</span>
                      <span class="block text-xs text-base-content/60">{gettext(
                        "Hear a number and write it"
                      )}</span>
                    </span>
                  </.link>
                  <.link
                    id="listening-numbers-spot-link"
                    navigate={language_path(@language, ~p"/vocab/listen/numbers/spot")}
                    class="flex items-center gap-3 rounded-2xl border border-primary/25 bg-primary/5 px-4 py-3 shadow-sm transition-all hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10"
                  >
                    <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/15 text-primary">
                      <.icon name="hero-bell-alert" class="size-5" />
                    </span>
                    <span class="min-w-0">
                      <span class="block text-sm font-semibold tracking-tight">{gettext(
                        "Spot Your Number"
                      )}</span>
                      <span class="block text-xs text-base-content/60">{gettext(
                        "Tap only when you hear yours"
                      )}</span>
                    </span>
                  </.link>
                </div>
              </section>

              <div
                :if={not Enum.any?(@levels, &playable_level?(@available_counts, &1))}
                id="listening-empty"
                class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
              >
                <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/10 text-primary">
                  <.icon name="hero-language" class="size-7" />
                </div>
                <h2 class="mt-4 text-lg font-semibold">{gettext("Not enough sentences yet")}</h2>
                <p class="mt-1 text-sm text-base-content/65">
                  {listening_empty_level_copy(@language)}
                </p>
              </div>
            </div>
          <% @unavailable? -> %>
            <div
              id="listening-empty"
              class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/10 text-primary">
                <.icon name="hero-language" class="size-7" />
              </div>
              <h2 class="mt-4 text-lg font-semibold">
                {gettext("Not enough sentences at %{level}",
                  level: level_label(@language, @level)
                )}
              </h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("This category needs at least 10 published sentences for a full game.")}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <button
                  id="listen-change-level"
                  type="button"
                  phx-click="change_level"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-adjustments-horizontal" class="size-4" />
                  {gettext("Choose another level")}
                </button>
              </div>
            </div>
          <% @summary? -> %>
            <div
              id="listening-game-summary"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                <.icon name="hero-trophy" class="size-7" />
              </div>
              <h2 class="mt-4 text-xl font-semibold tracking-tight">
                {gettext("Listening session complete")}
              </h2>
              <p id="listening-summary-score" class="mt-1 text-sm text-base-content/65">
                {gettext("You passed %{passed} of %{total} questions at %{level}.",
                  passed: summary_passed_count(@history),
                  total: @round_limit,
                  level: level_label(@language, @level)
                )}
              </p>
              <p id="listening-summary-average" class="mt-1 text-xs font-medium text-base-content/55">
                {gettext("Average score: %{average} / 100", average: summary_average(@history))}
              </p>

              <div id="listening-summary-list" class="mt-5 space-y-2 text-left">
                <div
                  :for={{score, index} <- Enum.with_index(@history)}
                  id={"listening-summary-item-#{index}"}
                  class="flex items-center justify-between gap-3 rounded-2xl border border-base-300/60 bg-base-100/40 px-3 py-2"
                >
                  <span class="text-sm font-medium text-base-content/70">
                    {gettext("Question %{number}", number: index + 1)}
                  </span>
                  <span class="flex items-center gap-2 text-sm font-semibold">
                    <span>{score} / 100</span>
                    <span class={[
                      "rounded-full px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider",
                      if(score >= @passing_score,
                        do: "bg-emerald-500/15 text-emerald-700 dark:text-emerald-300",
                        else: "bg-rose-500/15 text-rose-700 dark:text-rose-300"
                      )
                    ]}>
                      {if score >= @passing_score, do: gettext("Passed"), else: gettext("Not yet")}
                    </span>
                  </span>
                </div>
              </div>

              <div class="mt-6 flex flex-col gap-2 sm:flex-row sm:flex-wrap sm:justify-center">
                <button
                  id="listen-restart"
                  type="button"
                  phx-click="restart"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-arrow-path" class="size-4" />
                  {gettext("Play again")}
                </button>
                <button
                  id="listen-change-level"
                  type="button"
                  phx-click="change_level"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-primary/35 bg-primary/10 px-5 py-2.5 text-sm font-semibold text-primary transition-colors hover:bg-primary/15 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-adjustments-horizontal" class="size-4" />
                  {gettext("Change level")}
                </button>
                <.link
                  id="listening-summary-back-link"
                  navigate={language_path(@language, ~p"/vocab")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
              </div>
            </div>
          <% true -> %>
            <div
              id="listening-question"
              phx-hook=".ListeningSentenceAudio"
              data-question-id={@current && @current.question_key}
              data-answered={to_string(@answer != nil)}
              data-audio-url={@audio_url || ""}
              data-audio-text={@audio_text || ""}
              data-audio-lang={@language.locale()}
              data-audio-start-ms={@audio_start_ms || 0}
              data-audio-end-ms={@audio_end_ms || ""}
              class="space-y-4"
            >
              <audio id="listen-audio" preload="auto" class="hidden"></audio>

              <div
                id="listening-selection"
                class="flex items-center justify-between gap-2 rounded-2xl border border-base-300/60 bg-base-200/40 px-3 py-1.5 text-xs"
              >
                <span class="inline-flex min-w-0 items-center gap-1.5 font-medium text-base-content/70">
                  <.icon name="hero-language" class="size-3.5 shrink-0 text-primary" />
                  <span id="listening-selection-label" class="truncate">
                    {gettext("%{level} · 10 questions", level: level_label(@language, @level))}
                  </span>
                </span>
                <button
                  id="listen-change-level"
                  type="button"
                  phx-click="change_level"
                  class="min-h-8 shrink-0 rounded-full px-2.5 py-1 text-xs font-semibold text-primary transition-colors hover:bg-primary/10 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  {gettext("Change")}
                </button>
              </div>

              <div class="space-y-1.5">
                <div class="flex items-center justify-between gap-3 text-xs font-medium text-base-content/60">
                  <span id="listening-progress">
                    {gettext("Question %{current} of %{total}",
                      current: @q + 1,
                      total: @round_limit
                    )}
                  </span>
                  <span id="listening-score">
                    {gettext("%{passed} passed", passed: @passed_count)} / {@answered_count}
                  </span>
                </div>
                <div
                  class="h-1.5 overflow-hidden rounded-full bg-base-300/60"
                  role="progressbar"
                  aria-valuemin="0"
                  aria-valuemax={@round_limit}
                  aria-valuenow={@answered_count}
                >
                  <div
                    class="h-full rounded-full bg-primary transition-all duration-300"
                    style={"width: #{progress_percent(@answered_count, @round_limit)}%"}
                  >
                  </div>
                </div>
              </div>

              <div class="flex flex-col items-center gap-2 pt-1">
                <button
                  id="listen-replay"
                  type="button"
                  aria-label={gettext("Replay sentence audio")}
                  class="flex size-16 items-center justify-center rounded-full border border-primary/35 bg-primary/10 text-primary shadow-sm transition-all duration-150 hover:bg-primary/20 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-speaker-wave" class="size-8" />
                </button>
                <p class="text-center text-xs text-base-content/50">
                  {gettext("Listen, then write what you understood. Tap to replay.")}
                </p>
              </div>

              <%= if @answer == nil do %>
                <.form
                  for={@form}
                  id="listen-answer-form"
                  phx-submit="submit_answer"
                  class="space-y-3"
                >
                  <.input
                    field={@form[:answer]}
                    type="text"
                    id="listen-answer-input"
                    label={gettext("Your answer")}
                    maxlength={@max_answer_graphemes}
                    autocomplete="off"
                    placeholder={gettext("Type what you heard…")}
                    required
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {listening_answer_hint(@language)}
                  </p>
                  <p
                    :if={@answer_error}
                    id="listen-answer-error"
                    class="text-sm font-medium text-rose-600 dark:text-rose-300"
                  >
                    {@answer_error}
                  </p>
                  <button
                    id="listen-submit-answer"
                    type="submit"
                    class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    {gettext("Check answer")}
                    <.icon name="hero-arrow-right" class="size-4" />
                  </button>
                </.form>
              <% else %>
                <div
                  id="listen-answer-submitted"
                  class="rounded-2xl border border-base-300/60 bg-base-200/40 p-4"
                >
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                    {gettext("Your answer")}
                  </p>
                  <p
                    id="listen-submitted-answer"
                    class="mt-1 break-words text-sm text-base-content/80"
                  >
                    {@answer}
                  </p>
                </div>
              <% end %>

              <%= if @pending? do %>
                <div
                  :if={is_nil(@grade_error)}
                  id="listen-pending"
                  class="rounded-3xl border border-primary/25 bg-primary/5 p-4 text-center shadow-sm"
                >
                  <p class="text-sm font-medium text-base-content/70">
                    {gettext("Checking your answer…")}
                  </p>
                </div>
                <div
                  :if={@grade_error}
                  id="listen-grade-error"
                  class="rounded-3xl border border-amber-500/40 bg-amber-500/10 p-4 shadow-sm"
                >
                  <p class="text-sm font-medium text-base-content/80">
                    {grade_error_message(@grade_error)}
                  </p>
                  <button
                    id="listen-retry-grade"
                    type="button"
                    phx-click="retry_grade"
                    class="mt-3 inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <.icon name="hero-arrow-path" class="size-4" />
                    {gettext("Try again")}
                  </button>
                </div>
              <% end %>

              <%= if @graded? do %>
                <div
                  id="listen-result"
                  data-passed={to_string(@passed?)}
                  class={result_class(@passed?)}
                >
                  <div class="flex items-start gap-3">
                    <span class={[
                      "mt-0.5 flex size-10 shrink-0 items-center justify-center rounded-2xl",
                      if(@passed?,
                        do: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-300",
                        else: "bg-rose-500/15 text-rose-600 dark:text-rose-300"
                      )
                    ]}>
                      <.icon
                        name={if @passed?, do: "hero-check-circle", else: "hero-x-circle"}
                        class="size-6"
                      />
                    </span>
                    <div class="min-w-0 flex-1">
                      <div class="flex flex-wrap items-baseline justify-between gap-2">
                        <p id="listen-result-title" class="text-sm font-semibold">
                          {if @passed?, do: gettext("Passed"), else: gettext("Not yet")}
                        </p>
                        <p id="listen-score" class="text-sm font-semibold tabular-nums">
                          {@score} / 100
                        </p>
                      </div>
                      <p class="mt-0.5 text-xs text-base-content/55">
                        {gettext("80 or above passes.")}
                      </p>

                      <div
                        id="listen-correct-answer"
                        class="mt-3 space-y-1 rounded-2xl border border-base-300/60 bg-base-100/40 p-3 text-sm"
                      >
                        <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                          {gettext("Correct sentence")}
                        </p>
                        <p
                          id="listen-correct-zh"
                          class={[
                            "text-base font-semibold leading-relaxed",
                            zh_language?(@language) && "font-cjk"
                          ]}
                        >
                          {@current && @current.sentence.zh_text}
                        </p>
                        <p
                          :if={
                            @language_features[:reading_aid] && @current &&
                              @current.sentence.pinyin not in [nil, ""]
                          }
                          id="listen-correct-pinyin"
                          class="text-sm font-medium text-primary"
                        >
                          {@current && @current.sentence.pinyin}
                        </p>
                        <p id="listen-correct-en" class="text-sm text-base-content/70">
                          {@current && @current.sentence.en_text}
                        </p>
                      </div>
                    </div>
                  </div>

                  <button
                    id="listen-next"
                    type="button"
                    phx-click="next"
                    class="mt-4 flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    {if last_question?(@q, @round_limit),
                      do: gettext("See results"),
                      else: gettext("Next question")}
                    <.icon name="hero-arrow-right" class="size-4" />
                  </button>
                </div>
              <% end %>
            </div>
        <% end %>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".ListeningSentenceAudio">
        export default {
          mounted() {
            this.audio = this.el.querySelector("#listen-audio");
            this.lastQuestionId = null;
            this.lastAnswered = null;
            this.currentUrl = "";

            this.onClick = (e) => {
              const replay =
                e.target && e.target.closest ? e.target.closest("#listen-replay") : null;
              if (replay) {
                e.preventDefault();
                this.playAudio();
              }
            };

            this.onAudioError = () => {
              const text = this.el.dataset.audioText || "";
              if (text) this.speak(text);
            };

            this.onTimeUpdate = () => {
              if (!this.audio) return;
              const endMs = Number(this.el.dataset.audioEndMs || 0);
              if (endMs > 0 && this.audio.currentTime * 1000 >= endMs) {
                this.stopAudio();
              }
            };

            this.el.addEventListener("click", this.onClick);
            if (this.audio) {
              this.audio.addEventListener("error", this.onAudioError);
              this.audio.addEventListener("timeupdate", this.onTimeUpdate);
            }

            this.sync();
          },

          updated() {
            this.sync();
          },

          destroyed() {
            this.el.removeEventListener("click", this.onClick);
            if (this.audio) {
              this.audio.removeEventListener("error", this.onAudioError);
              this.audio.removeEventListener("timeupdate", this.onTimeUpdate);
            }
            this.stopAudio();
            this.stopSpeech();
          },

          sync() {
            this.audio = this.el.querySelector("#listen-audio");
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
              this.stopAudio();
              this.stopSpeech();
            }
          },

          playAudio() {
            this.stopSpeech();
            const url = this.el.dataset.audioUrl || "";
            const text = this.el.dataset.audioText || "";
            const startMs = Number(this.el.dataset.audioStartMs || 0);
            const endMs = Number(this.el.dataset.audioEndMs || 0);

            if (this.audio && url) {
              if (this.currentUrl !== url) {
                this.currentUrl = url;
                this.audio.src = url;
              }
              const seek = () => {
                try {
                  if (startMs > 0) this.audio.currentTime = startMs / 1000;
                  else this.audio.currentTime = 0;
                } catch (_e) {}
                if (endMs > 0) {
                  try { this.audio.currentTime = Math.min(this.audio.currentTime, endMs / 1000); } catch (_e2) {}
                }
              };
              if (this.audio.readyState >= 1) {
                seek();
              } else {
                this.audio.addEventListener("loadedmetadata", seek, {once: true});
              }
              try {
                const promise = this.audio.play();
                if (promise && promise.catch) promise.catch(() => {});
              } catch (_e) {}
              return;
            }

            this.stopAudio();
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
              const lang = this.el.dataset.audioLang || "en-US";
              utterance.lang = lang;
              utterance.rate = 0.9;
              const voices = window.speechSynthesis.getVoices
                ? window.speechSynthesis.getVoices()
                : [];
              const lowerLang = lang.toLowerCase();
              const baseLang = lowerLang.split("-")[0];
              const match =
                voices.find((voice) => (voice.lang || "").toLowerCase() === lowerLang) ||
                voices.find((voice) =>
                  (voice.lang || "").toLowerCase().startsWith(baseLang)
                );
              if (match) utterance.voice = match;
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
    |> assign(:unavailable?, false)
    |> assign(:summary?, false)
    |> assign(:level, nil)
    |> assign(:seed, nil)
    |> assign(:q, 0)
    |> assign(:focus_ids, [])
    |> assign(:sentence_ids, [])
    |> assign(:missed_counts, %{})
    |> assign(:rounds, [])
    |> assign(:current, nil)
    |> assign(:history, [])
    |> assign(:answer, nil)
    |> assign(:score, nil)
    |> assign(:pending?, false)
    |> assign(:graded?, false)
    |> assign(:passed?, false)
    |> assign(:answered_count, 0)
    |> assign(:passed_count, 0)
    |> assign(:answer_error, nil)
    |> assign(:grade_error, nil)
    |> assign(:grade_error_key, nil)
    |> assign(:grading_key, nil)
    |> assign(:audio_url, nil)
    |> assign(:audio_text, nil)
    |> assign(:audio_start_ms, 0)
    |> assign(:audio_end_ms, nil)
    |> assign(:form, to_form(%{"answer" => ""}))
  end

  defp apply_setup_params(socket, params) do
    user_id = socket.assigns[:current_user] && socket.assigns.current_user.id

    language_code = language_code(socket)

    socket =
      socket
      |> assign_session_defaults()
      |> assign(:available_counts, ListeningRounds.available_counts(language_code))
      |> assign(
        :missed_counts,
        ListeningMisses.missed_counts(user_id, language: language_code)
      )

    if canonical_params_match?(params, %{}) do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to:
           route_language_path(
             socket.assigns.route_prefix,
             socket.assigns.language,
             @session_path
           ),
         replace: true
       )}
    end
  end

  defp apply_session_params(socket, params, level, seed) do
    history =
      case parse_history(params["r"]) do
        {:ok, scores} -> scores
        :error -> []
      end

    q = length(history)
    focus_ids = resolve_focus_ids(socket, params, level, q)
    raw_sentence_ids = params["o"]
    parsed_sentence_ids = parse_sentence_ids(raw_sentence_ids)

    sentence_ids =
      case parsed_sentence_ids do
        {:ok, ids} when ids != [] -> ids
        _ -> fresh_sentence_ids(socket, level, seed, focus_ids)
      end

    rounds =
      ListeningRounds.list_rounds(
        hsk_level: level,
        language: language_code(socket),
        seed: seed,
        limit: @round_limit,
        focus_sentence_ids: focus_ids,
        last_seen_by_sentence_id: load_last_seen(socket, level),
        sentence_ids: sentence_ids
      )

    pending_legacy? =
      is_binary(params["a"]) and String.trim(params["a"]) != "" and
        parse_score(params["s"]) == nil

    expected_sentence_ids =
      cond do
        raw_sentence_ids not in [nil, ""] and match?({:ok, [_ | _]}, parsed_sentence_ids) ->
          sentence_ids

        length(rounds) == @round_limit and not pending_legacy? ->
          sentence_ids

        true ->
          []
      end

    unavailable? = length(rounds) < @round_limit
    summary? = q >= @round_limit

    answer =
      if not unavailable? and not summary? do
        case ListeningGrader.normalize_answer(params["a"]) do
          {:ok, normalized} -> normalized
          {:error, _} -> nil
        end
      end

    score =
      if is_binary(answer) do
        parse_score(params["s"])
      end

    pending? = not unavailable? and not summary? and is_binary(answer) and is_nil(score)
    graded? = not unavailable? and not summary? and is_binary(answer) and is_integer(score)
    passed? = graded? and score >= @passing_score

    current =
      if unavailable? or summary? do
        nil
      else
        Enum.at(rounds, q)
      end

    key =
      if pending? and current != nil do
        {:grading, level, seed, q, current.question_key, answer}
      else
        nil
      end

    grading_key =
      if key != nil and socket.assigns[:grading_key] == key, do: key, else: nil

    grade_error =
      if key != nil and socket.assigns[:grade_error_key] == key,
        do: socket.assigns[:grade_error],
        else: nil

    answered_count = q + if(graded?, do: 1, else: 0)
    passed_count = Enum.count(history, &(&1 >= @passing_score)) + if(passed?, do: 1, else: 0)

    socket =
      socket
      |> assign(:setup?, false)
      |> assign(:unavailable?, unavailable?)
      |> assign(:summary?, summary?)
      |> assign(:level, level)
      |> assign(:seed, seed)
      |> assign(:q, q)
      |> assign(:focus_ids, focus_ids)
      |> assign(:sentence_ids, sentence_ids)
      |> assign(:rounds, rounds)
      |> assign(:current, current)
      |> assign(:history, history)
      |> assign(:answer, answer)
      |> assign(:score, score)
      |> assign(:pending?, pending?)
      |> assign(:graded?, graded?)
      |> assign(:passed?, passed?)
      |> assign(:answered_count, answered_count)
      |> assign(:passed_count, passed_count)
      |> assign(:answer_error, nil)
      |> assign(:grade_error, grade_error)
      |> assign(:grade_error_key, if(key != nil and grade_error != nil, do: key, else: nil))
      |> assign(:grading_key, grading_key)
      |> assign(:form, to_form(%{"answer" => ""}))
      |> assign_current_audio()

    expected =
      expected_params(
        level,
        seed,
        q,
        history,
        answer,
        score,
        focus_ids,
        expected_sentence_ids
      )

    if canonical_params_match?(params, expected) do
      {:noreply, maybe_start_grading(socket)}
    else
      {:noreply,
       push_patch(socket,
         to: listening_path(expected, socket.assigns.route_prefix, socket.assigns.language),
         replace: true
       )}
    end
  end

  defp assign_current_audio(socket) do
    case socket.assigns.current do
      %{sentence: sentence} ->
        audio = Library.get_sentence_audio(sentence.id)

        {audio_url, start_ms, end_ms} =
          case audio do
            %{audio_key: key} = meta when is_binary(key) ->
              {storage_url(key), meta.start_ms || 0, meta.end_ms}

            _ ->
              {nil, 0, nil}
          end

        socket
        |> assign(:audio_url, audio_url)
        |> assign(:audio_text, sentence.zh_text)
        |> assign(:audio_start_ms, start_ms)
        |> assign(:audio_end_ms, end_ms)

      _other ->
        socket
        |> assign(:audio_url, nil)
        |> assign(:audio_text, nil)
        |> assign(:audio_start_ms, 0)
        |> assign(:audio_end_ms, nil)
    end
  end

  defp maybe_start_grading(socket) do
    if socket.assigns.pending? and connected?(socket) and is_nil(socket.assigns.grade_error) do
      case grading_key(socket) do
        nil ->
          socket

        key ->
          if socket.assigns.grading_key == key do
            socket
          else
            case RateLimiter.hit(
                   {:listening_grade, socket.assigns.current_user.id},
                   @rate_limit,
                   @rate_window_ms
                 ) do
              :ok ->
                sentence = socket.assigns.current.sentence
                answer = socket.assigns.answer

                sentence_payload = %{
                  zh_text: sentence.zh_text,
                  pinyin: sentence.pinyin,
                  en_text: sentence.en_text
                }

                language_code = socket.assigns.language_code || "zh"

                start_async(socket, :grade_answer, fn ->
                  result =
                    ListeningGrader.grade(sentence_payload, answer,
                      receive_timeout: @grade_receive_timeout,
                      max_retries: @grade_max_retries,
                      language: language_code
                    )

                  {key, result}
                end)
                |> assign(:grading_key, key)
                |> assign(:grade_error_key, nil)

              {:limited, retry_after_ms} ->
                socket
                |> assign(:grading_key, nil)
                |> assign(:grade_error_key, key)
                |> assign(:grade_error, {:rate_limited, retry_after_ms})
            end
          end
      end
    else
      socket
    end
  end

  defp grading_key(socket) do
    if socket.assigns.pending? and socket.assigns.current != nil do
      {:grading, socket.assigns.level, socket.assigns.seed, socket.assigns.q,
       socket.assigns.current.question_key, socket.assigns.answer}
    else
      nil
    end
  end

  defp current_grading_key?(socket, key), do: grading_key(socket) == key

  defp clear_grading_key(socket, key) do
    if socket.assigns.grading_key == key do
      assign(socket, :grading_key, nil)
    else
      socket
    end
  end

  defp answerable?(socket) do
    not socket.assigns.setup? and not socket.assigns.unavailable? and
      not socket.assigns.summary? and socket.assigns.current != nil
  end

  defp expected_params(level, seed, q, history, answer, score, focus_ids, sentence_ids) do
    session_params(level, seed, q, history, answer, score, focus_ids, sentence_ids)
  end

  defp session_params(
         level,
         seed,
         q,
         history,
         answer,
         score,
         focus_ids,
         sentence_ids
       ) do
    %{
      "level" => Integer.to_string(level),
      "seed" => Integer.to_string(seed),
      "q" => Integer.to_string(q)
    }
    |> maybe_put("r", encode_history(history))
    |> maybe_put("m", encode_focus_ids(focus_ids))
    |> maybe_put("o", encode_sentence_ids(sentence_ids))
    |> maybe_put("a", answer)
    |> maybe_put("s", if(is_integer(score), do: Integer.to_string(score)))
  end

  defp encode_history([]), do: nil
  defp encode_history(scores) when is_list(scores), do: Enum.join(scores, ",")

  defp encode_focus_ids([]), do: nil
  defp encode_focus_ids(ids) when is_list(ids), do: Enum.map_join(ids, ",", &to_string/1)

  defp encode_sentence_ids([]), do: nil
  defp encode_sentence_ids(ids) when is_list(ids), do: Enum.map_join(ids, ",", &to_string/1)

  defp maybe_put(params, _key, nil), do: params
  defp maybe_put(params, _key, ""), do: params
  defp maybe_put(params, key, value), do: Map.put(params, key, value)

  defp listening_path(params, prefix, language) do
    path =
      case URI.encode_query(params) do
        "" -> @session_path
        query -> @session_path <> "?" <> query
      end

    route_language_path(prefix, language, path)
  end

  defp canonical_params_match?(params, expected) do
    only_allowed_keys? = Enum.all?(Map.keys(params), &(&1 in ["language" | @url_param_keys]))

    normalized =
      params
      |> Map.take(@url_param_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    only_allowed_keys? and normalized == expected
  end

  defp parse_level(language, level) do
    Languages.parse_level(language, level)
  end

  defp parse_seed(seed) when is_binary(seed) do
    case Integer.parse(String.trim(seed)) do
      {parsed, ""} when parsed > 0 and parsed <= 999_999_999 -> parsed
      _ -> nil
    end
  end

  defp parse_seed(_seed), do: nil

  defp resolve_focus_ids(socket, params, level, q) do
    raw = params["m"]

    case parse_focus_ids(raw) do
      {:ok, ids} when ids != [] -> ids
      {:ok, []} when is_nil(raw) and q == 0 -> load_focus_ids(socket, level)
      _ -> []
    end
  end

  defp fresh_sentence_ids(socket, level, seed, focus_ids) do
    last_seen = load_last_seen(socket, level)
    miss_ids = load_all_miss_ids(socket, level)

    language_code = language_code(socket)

    rounds =
      ListeningRounds.list_rounds(
        hsk_level: level,
        language: language_code,
        seed: seed,
        limit: @round_limit,
        focus_sentence_ids: focus_ids,
        exclude_sentence_ids: miss_ids,
        last_seen_by_sentence_id: last_seen
      )

    rounds =
      if length(rounds) < @round_limit do
        ListeningRounds.list_rounds(
          hsk_level: level,
          language: language_code,
          seed: seed,
          limit: @round_limit,
          focus_sentence_ids: focus_ids,
          last_seen_by_sentence_id: last_seen
        )
      else
        rounds
      end

    Enum.map(rounds, & &1.sentence.id)
  end

  defp load_all_miss_ids(socket, level) do
    case socket.assigns[:current_user] do
      %{id: user_id} when is_integer(user_id) ->
        ListeningMisses.list_focus_sentence_ids(user_id, level, 200,
          language: language_code(socket)
        )

      _ ->
        []
    end
  end

  defp load_last_seen(socket, level) do
    case socket.assigns[:current_user] do
      %{id: user_id} when is_integer(user_id) ->
        ListeningHistory.last_seen_by_sentence_id(user_id, level, language: language_code(socket))

      _ ->
        %{}
    end
  end

  defp parse_sentence_ids(nil), do: {:ok, []}
  defp parse_sentence_ids(""), do: {:ok, []}

  defp parse_sentence_ids(value) when is_binary(value) do
    parsed =
      value
      |> String.split(",", trim: false)
      |> Enum.map(&parse_sentence_id/1)

    if Enum.all?(parsed, &is_integer/1) do
      {:ok, parsed |> Enum.uniq() |> Enum.take(@round_limit)}
    else
      :error
    end
  end

  defp parse_sentence_ids(_value), do: :error

  defp load_focus_ids(socket, level) do
    case socket.assigns[:current_user] do
      %{id: user_id} when is_integer(user_id) ->
        ListeningMisses.list_focus_sentence_ids(user_id, level, @max_focus_misses,
          language: language_code(socket)
        )

      _ ->
        []
    end
  end

  defp record_listening_result(socket, score) do
    case {socket.assigns[:current_user], socket.assigns[:current]} do
      {%{id: user_id}, %{sentence: %{id: sentence_id}}} when is_integer(user_id) ->
        ListeningMisses.record_result(user_id, sentence_id, score, passing_score: @passing_score)
        ListeningHistory.record_seen(user_id, sentence_id)

      _ ->
        :ok
    end

    :ok
  end

  defp parse_focus_ids(nil), do: {:ok, []}
  defp parse_focus_ids(""), do: {:ok, []}

  defp parse_focus_ids(value) when is_binary(value) do
    parsed =
      value
      |> String.split(",", trim: false)
      |> Enum.map(&parse_sentence_id/1)

    if Enum.all?(parsed, &is_integer/1) do
      {:ok, parsed |> Enum.uniq() |> Enum.take(@max_focus_misses)}
    else
      :error
    end
  end

  defp parse_focus_ids(_value), do: :error

  defp parse_sentence_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_sentence_id(_value), do: nil

  defp parse_history(nil), do: {:ok, []}
  defp parse_history(""), do: {:ok, []}

  defp parse_history(value) when is_binary(value) do
    parsed =
      value
      |> String.split(",", trim: false)
      |> Enum.map(&parse_score/1)

    if Enum.all?(parsed, &is_integer/1) do
      {:ok, parsed |> Enum.take(@round_limit)}
    else
      :error
    end
  end

  defp parse_history(_value), do: :error

  defp parse_score(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed in 0..100 -> parsed
      _ -> nil
    end
  end

  defp parse_score(value) when is_integer(value) and value in 0..100, do: value
  defp parse_score(_value), do: nil

  defp random_seed, do: :rand.uniform(999_999_999)

  defp playable_level?(counts, level) when is_map(counts) and is_integer(level) do
    Map.get(counts, level, 0) >= @round_limit
  end

  defp playable_level?(_counts, _level), do: false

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

  defp answer_error_message(_language, nil),
    do: gettext("Type what you heard before checking your answer.")

  defp answer_error_message(language, _raw) do
    if zh_language?(language) do
      gettext(
        "Your answer must be 1 to %{max} characters. Enter what you heard in English, Chinese, or pinyin.",
        max: @max_answer_graphemes
      )
    else
      gettext(
        "Your answer must be 1 to %{max} characters. Enter what you heard in %{language} or English.",
        max: @max_answer_graphemes,
        language: language_name(language)
      )
    end
  end

  defp language_code(socket) do
    socket.assigns[:language_code] || Languages.code(socket.assigns.language)
  end

  defp zh_language?(language), do: Languages.code(language) == "zh"

  defp language_name(language), do: Languages.get!(language || "zh").name()

  defp level_label(language, level), do: Languages.level_label(language, level)

  defp listening_setup_subtitle(language) do
    if zh_language?(language) do
      gettext("Choose an HSK level, hear ten sentences, and write what you understood.")
    else
      gettext("Choose a level, hear ten sentences, and write what you understood.")
    end
  end

  defp listening_setup_intro(language) do
    if zh_language?(language) do
      gettext(
        "Each game has 10 listening questions. Answer in English, Chinese characters, or pinyin (tones optional). You pass a question with a score of 80 or higher. Only Chinese-character answers can score 100; pinyin and English answers are capped at 90."
      )
    else
      gettext(
        "Each game has 10 listening questions. Answer in %{language} or English. You pass a question with a score of 80 or higher. Only a correct %{language} sentence can score 100; English answers are capped at 90.",
        language: language_name(language)
      )
    end
  end

  defp listening_levels_heading(language) do
    if zh_language?(language), do: gettext("HSK categories"), else: gettext("CEFR levels")
  end

  defp listening_empty_level_copy(language) do
    if zh_language?(language) do
      gettext("A listening game needs at least 10 published sentences at one HSK level.")
    else
      gettext("A listening game needs at least 10 published sentences at one CEFR level.")
    end
  end

  defp listening_answer_hint(language) do
    if zh_language?(language) do
      gettext(
        "Write the sentence in English, Chinese characters, or pinyin. Tone marks are optional. Score 100 requires Chinese characters."
      )
    else
      gettext(
        "Write the sentence in %{language} or English. A score of 100 requires a correct %{language} sentence; English answers are capped at 90.",
        language: language_name(language)
      )
    end
  end

  defp grade_error_message({:rate_limited, retry_after_ms}) do
    seconds = max(div(retry_after_ms, 1000), 1)

    gettext("Too many checks in a row. Try again in %{seconds} seconds.", seconds: seconds)
  end

  defp grade_error_message(:invalid_grade) do
    gettext("The grader returned an unreadable result. Please try again.")
  end

  defp grade_error_message(_reason) do
    gettext("We couldn't check your answer right now. Please try again.")
  end

  defp progress_percent(_answered_count, total) when total <= 0, do: 0

  defp progress_percent(answered_count, total) do
    answered_count
    |> Kernel.*(100)
    |> div(total)
    |> min(100)
    |> max(0)
  end

  defp last_question?(q, total) when is_integer(q) and is_integer(total),
    do: total > 0 and q == total - 1

  defp last_question?(_q, _total), do: false

  defp result_class(true) do
    "rounded-3xl border border-emerald-500/40 bg-emerald-500/10 p-4 shadow-sm"
  end

  defp result_class(_passed?) do
    "rounded-3xl border border-rose-500/40 bg-rose-500/10 p-4 shadow-sm"
  end

  defp summary_passed_count(history), do: Enum.count(history, &(&1 >= @passing_score))

  defp summary_average([]), do: 0

  defp summary_average(history) do
    div(Enum.sum(history), length(history))
  end
end
