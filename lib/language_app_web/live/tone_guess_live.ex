defmodule LanguageAppWeb.ToneGuessLive do
  @moduledoc """
  Tone guesser (`/vocab/tone-guess`), requires authentication.

  Before each session the learner picks a word set: a single HSK level (1..9)
  or their own vocabulary words. The game then presents two dictionary words
  that share the same segmental pronunciation but differ in tone. The target
  word's audio plays automatically (falling back to browser speech synthesis
  when no stored word clip exists), and the learner swipes left/right — or taps
  a card — to choose the word they heard. A speaker button below the cards
  replays the audio.

  A session contains up to 20 rounds built by
  `LanguageApp.Vocabulary.TonePairs.list_rounds/1`, filtered by the chosen HSK
  level or the user's saved dictionary entry ids. Answers are tracked in
  LiveView state only; results show the correct word's pinyin and definition,
  then advance to the next round.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents, only: [format_definitions: 2]

  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.TonePairs

  @round_limit 20
  @levels Enum.to_list(1..9)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Tone guess")
      |> assign(:noindex, true)
      |> assign(:levels, @levels)
      |> assign(:setup?, true)
      |> assign(:source, nil)
      |> assign(:hsk_level, nil)
      |> reset_session()
      |> load_setup_counts()

    {:ok, socket}
  end

  @impl true
  def handle_event("choose_level", %{"level" => level}, socket) do
    case parse_level(level) do
      nil ->
        {:noreply, socket}

      level ->
        socket =
          socket
          |> assign(:setup?, false)
          |> assign(:source, :hsk)
          |> assign(:hsk_level, level)

        {:noreply, start_session(socket, hsk_level: level)}
    end
  end

  def handle_event("choose_my_words", _params, socket) do
    entry_ids = user_entry_ids(socket.assigns.current_user.id)

    socket =
      socket
      |> assign(:setup?, false)
      |> assign(:source, :my_words)
      |> assign(:hsk_level, nil)

    {:noreply, start_session(socket, entry_ids: entry_ids)}
  end

  def handle_event("change_set", _params, socket) do
    socket =
      socket
      |> reset_session()
      |> assign(:setup?, true)
      |> assign(:source, nil)
      |> assign(:hsk_level, nil)
      |> load_setup_counts()

    {:noreply, socket}
  end

  @impl true
  def handle_event("answer", %{"side" => side, "question-id" => question_id}, socket)
      when side in ["left", "right"] do
    current = socket.assigns.current

    if current != nil and not socket.assigns.answered? and
         current.question_id == question_id do
      correct? = side == Atom.to_string(current.target_side)
      answered_count = socket.assigns.answered_count + 1
      correct_count = socket.assigns.correct_count + if(correct?, do: 1, else: 0)

      {:noreply,
       socket
       |> assign(:answered?, true)
       |> assign(:selected_side, side)
       |> assign(:correct?, correct?)
       |> assign(:answered_count, answered_count)
       |> assign(:correct_count, correct_count)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("answer", _params, socket), do: {:noreply, socket}

  def handle_event("next", _params, socket) do
    if socket.assigns.answered? and socket.assigns.current != nil do
      case socket.assigns.rounds do
        [_current | rest] when rest == [] ->
          {:noreply,
           socket
           |> assign(:rounds, [])
           |> assign(:answered?, false)
           |> assign(:selected_side, nil)
           |> assign(:correct?, nil)
           |> assign(:finished?, true)
           |> assign_current()}

        [_current | rest] ->
          {:noreply,
           socket
           |> assign(:rounds, rest)
           |> assign(:answered?, false)
           |> assign(:selected_side, nil)
           |> assign(:correct?, nil)
           |> assign_current()}

        [] ->
          {:noreply, assign(socket, :finished?, true)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("restart", _params, socket) do
    {:noreply, start_session(socket, current_source_opts(socket))}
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
                do:
                  gettext(
                    "Pick an HSK level or your own words, then swipe toward the tone you heard."
                  ),
                else: gettext("Hear a word, then swipe toward the tone you heard.")}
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
                      {gettext("Practice a single HSK level or use words from your own vocabulary.")}
                    </p>
                  </div>
                </div>
              </section>

              <section id="tone-guess-levels" class="space-y-2">
                <h2 class="px-0.5 text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("HSK level")}
                </h2>
                <div class="grid grid-cols-3 gap-2">
                  <button
                    :for={level <- @levels}
                    id={"tone-guess-level-#{level}"}
                    type="button"
                    phx-click="choose_level"
                    phx-value-level={level}
                    class="flex min-h-20 flex-col items-center justify-center gap-0.5 rounded-2xl border border-base-300/70 bg-base-200/50 px-3 py-3 text-center shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-base-200 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <span class="text-lg font-semibold tracking-tight">
                      {gettext("HSK %{level}", level: level)}
                    </span>
                    <span class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
                      {gettext("Tone pairs")}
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

            <div
              id="tone-guess-arena"
              phx-hook=".ToneSwipe"
              data-question-id={@current.question_id}
              data-answered={to_string(@answered?)}
              data-audio-url={@audio_url || ""}
              data-audio-text={@target_entry.simplified}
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

                <button
                  id="tone-guess-next"
                  type="button"
                  phx-click="next"
                  class="mt-4 flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  {if last_round?(@rounds), do: gettext("See results"), else: gettext("Next word")}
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
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".ToneSwipe">
        export default {
          mounted() {
            this.audio = this.el.querySelector("#tone-guess-audio");
            this.cards = this.el.querySelector("#tone-guess-cards");
            this.leftCard = this.el.querySelector("#tone-guess-left");
            this.rightCard = this.el.querySelector("#tone-guess-right");
            this.lastQuestionId = null;
            this.currentUrl = "";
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
              if (Date.now() - this.swipedAt < 400) {
                e.preventDefault();
                e.stopPropagation();
                return;
              }

              const replay =
                e.target && e.target.closest ? e.target.closest("#tone-guess-replay") : null;
              if (replay) {
                e.preventDefault();
                e.stopPropagation();
                this.playAudio();
              }
            };

            this.onAudioError = () => {
              const text = this.el.dataset.audioText || "";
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
              this.drag = null;
              this.resetCardStyles();
              this.currentUrl = "";
              this.stopSpeech();
              if (this.audio) {
                try { this.audio.pause(); } catch (_e) {}
              }
              if (questionId && !answered) this.playAudio();
            } else if (answered) {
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

  defp reset_session(socket) do
    socket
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
  end

  defp load_setup_counts(socket) do
    user_id = socket.assigns.current_user.id
    words = Vocabulary.list_saved_words(user_id, status: :all)
    assign(socket, :my_words_count, length(words))
  end

  defp start_session(socket, opts) do
    rounds =
      opts
      |> Keyword.put_new(:limit, @round_limit)
      |> TonePairs.list_rounds()
      |> Enum.with_index()
      |> Enum.map(fn {round, index} ->
        Map.put(
          round,
          :question_id,
          "#{index}-#{round.left.id}-#{round.right.id}"
        )
      end)

    socket
    |> assign(:rounds, rounds)
    |> assign(:total, length(rounds))
    |> assign(:answered_count, 0)
    |> assign(:correct_count, 0)
    |> assign(:answered?, false)
    |> assign(:selected_side, nil)
    |> assign(:correct?, nil)
    |> assign(:finished?, rounds == [])
    |> assign_current()
  end

  defp current_source_opts(%{assigns: %{source: :hsk, hsk_level: level}})
       when is_integer(level) do
    [hsk_level: level]
  end

  defp current_source_opts(%{assigns: %{source: :my_words}} = socket) do
    [entry_ids: user_entry_ids(socket.assigns.current_user.id)]
  end

  defp current_source_opts(_socket), do: []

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

  defp selection_label(:hsk, level) when is_integer(level) do
    gettext("HSK %{level}", level: level)
  end

  defp selection_label(:my_words, _level), do: gettext("My words")
  defp selection_label(_source, _level), do: gettext("Words")

  defp empty_title(:hsk, level) when is_integer(level) do
    gettext("No tone pairs at HSK %{level}", level: level)
  end

  defp empty_title(:my_words, _level), do: gettext("No tone pairs in your words")
  defp empty_title(_source, _level), do: gettext("No tone pairs yet")

  defp empty_description(:hsk, level) when is_integer(level) do
    gettext(
      "HSK %{level} doesn't have two words with the same sound and different tones yet. Try another level or your own words.",
      level: level
    )
  end

  defp empty_description(:my_words, _level) do
    gettext("Save at least two words that share a sound with different tones, then come back.")
  end

  defp empty_description(_source, _level) do
    gettext("Tone guess needs dictionary words with the same sound and different tones.")
  end

  defp assign_current(socket) do
    case List.first(socket.assigns.rounds) do
      nil ->
        socket
        |> assign(:current, nil)
        |> assign(:target_entry, nil)
        |> assign(:audio_url, nil)

      round ->
        target = target_entry(round)

        socket
        |> assign(:current, round)
        |> assign(:target_entry, target)
        |> assign(:audio_url, word_audio_url(target))
    end
  end

  defp target_entry(%{target_side: :left, left: left}), do: left
  defp target_entry(%{target_side: :right, right: right}), do: right

  defp word_audio_url(%{audio_url: key}) when is_binary(key) do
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

  defp word_audio_url(_entry), do: nil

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

  defp last_round?([_]), do: true
  defp last_round?(_rounds), do: false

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
end
