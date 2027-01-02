defmodule LanguageAppWeb.NumberSpotLive do
  @moduledoc """
  Spot Your Number (`/vocab/listen/numbers/spot`), requires auth.

  A food-hall bingo-style number game: the learner is shown a target number,
  then hears a deterministic randomized sequence of numbers in the current
  language (Mandarin, Spanish, or French) and must tap only while their target
  number is playing. Wrong taps and slow/missed taps cost a life; 3 lives, 5
  rounds per run. All state (`level`, `seed`, `r`, `lives`, `phase`, `result`)
  is URL-driven.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.Content.NumberAudio
  alias LanguageApp.Languages
  alias LanguageApp.Numbers

  @round_limit 5
  @max_lives 3
  @levels Numbers.levels()
  @path "/vocab/listen/numbers/spot"
  @url_keys ~w(level seed r lives phase result)
  @results ~w(correct wrong slow timeout)

  @impl true
  def mount(_params, _session, %{assigns: %{language_features: %{number_games: false}}} = socket) do
    {:ok,
     socket
     |> put_flash(:error, gettext("Number games are not available for this language yet."))
     |> redirect(to: language_home_path(socket.assigns.language))}
  end

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Spot Your Number")
      |> assign(:noindex, true)
      |> assign(:levels, @levels)
      |> assign(:round_limit, @round_limit)
      |> assign(:max_lives, @max_lives)
      |> assign(:setup?, true)
      |> assign(:completed?, false)
      |> assign(:game_over?, false)
      |> assign(:level, nil)
      |> assign(:seed, nil)
      |> assign(:r, 0)
      |> assign(:lives, @max_lives)
      |> assign(:phase, "ready")
      |> assign(:result, nil)
      |> assign(:sequence, nil)
      |> assign(:clips_json, "[]")

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    with raw_level when is_binary(raw_level) <- params["level"],
         seed when not is_nil(seed) <- parse_seed(params["seed"]) do
      apply_session_params(socket, params, Numbers.normalize_level(raw_level), seed)
    else
      _ -> apply_setup_params(socket, params)
    end
  end

  @impl true
  def handle_event("choose_level", %{"level" => raw_level}, socket) do
    level = Numbers.normalize_level(raw_level)
    params = session_params(level, random_seed(), 0, @max_lives, "ready", nil)
    {:noreply, push_patch(socket, to: spot_path(params))}
  end

  def handle_event("start", _params, socket) do
    if (socket.assigns.level && socket.assigns.phase in ["ready", "audio_error"]) and
         not socket.assigns.completed? and not socket.assigns.game_over? do
      socket =
        if socket.assigns.sequence do
          assign(
            socket,
            :clips_json,
            build_clips_json(socket.assigns.sequence, language_code(socket))
          )
        else
          socket
        end

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.r,
          socket.assigns.lives,
          "playing",
          nil
        )

      {:noreply, push_patch(socket, to: spot_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("replay", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("tap", payload, socket) when is_map(payload) do
    if socket.assigns.phase == "playing" and socket.assigns.sequence do
      case Numbers.judge_spot(socket.assigns.sequence, payload) do
        :correct ->
          params =
            session_params(
              socket.assigns.level,
              socket.assigns.seed,
              socket.assigns.r,
              socket.assigns.lives,
              "result",
              "correct"
            )

          {:noreply, push_patch(socket, to: spot_path(params))}

        outcome when outcome in [:wrong_number, :too_slow] ->
          lives = max(socket.assigns.lives - 1, 0)
          result = if outcome == :wrong_number, do: "wrong", else: "slow"

          params =
            session_params(
              socket.assigns.level,
              socket.assigns.seed,
              socket.assigns.r,
              lives,
              "result",
              result
            )

          {:noreply, push_patch(socket, to: spot_path(params))}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("audio_error", _params, socket) do
    if socket.assigns.phase == "playing" do
      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.r,
          socket.assigns.lives,
          "audio_error",
          nil
        )

      {:noreply, push_patch(socket, to: spot_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("timeout", _params, socket) do
    if socket.assigns.phase == "playing" do
      lives = max(socket.assigns.lives - 1, 0)

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.r,
          lives,
          "result",
          "timeout"
        )

      {:noreply, push_patch(socket, to: spot_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("next", _params, socket) do
    if socket.assigns.phase == "result" and socket.assigns.lives > 0 do
      next_r = socket.assigns.r + 1

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          next_r,
          socket.assigns.lives,
          "ready",
          nil
        )

      {:noreply, push_patch(socket, to: spot_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("restart", _params, socket) do
    if socket.assigns.level do
      params = session_params(socket.assigns.level, random_seed(), 0, @max_lives, "ready", nil)
      {:noreply, push_patch(socket, to: spot_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("change_level", _params, socket) do
    {:noreply, push_patch(socket, to: scoped_path(@path))}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
      <div id="number-spot-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Listening · Numbers")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Spot Your Number")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext("Wait for your number — tap only when you hear it.")}
            </p>
          </div>
          <.link
            id="spot-back-link"
            navigate={language_path(@language, ~p"/vocab/listen/numbers")}
            class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            aria-label={gettext("Back to number games")}
          >
            <.icon name="hero-arrow-left" class="size-5" />
          </.link>
        </header>

        <%= cond do %>
          <% @setup? -> %>
            <div id="spot-setup" class="space-y-4">
              <section class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-5 shadow-sm">
                <h2 class="text-base font-semibold tracking-tight">
                  {gettext("Choose a number range")}
                </h2>
                <p class="mt-1 text-sm text-base-content/65">
                  {gettext(
                    "You get a target number, then hear a stream of random numbers. Tap when you hear yours — wrong or late taps cost a life."
                  )}
                </p>
              </section>
              <div id="spot-levels" class="grid gap-2 sm:grid-cols-3">
                <button
                  :for={level <- @levels}
                  id={"spot-level-#{level}"}
                  type="button"
                  phx-click="choose_level"
                  phx-value-level={level}
                  class="flex min-h-24 flex-col items-center justify-center gap-1 rounded-2xl border border-primary/25 bg-primary/5 px-3 py-3 text-center shadow-sm transition-all hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10"
                >
                  <span class="text-lg font-semibold capitalize tracking-tight">{level}</span>
                  <span class="text-xs font-medium text-base-content/55">{Numbers.level_label(level)}</span>
                </button>
              </div>
            </div>
          <% @completed? -> %>
            <div
              id="spot-complete"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <h2 class="text-xl font-semibold tracking-tight">{gettext("Run complete!")}</h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("You finished %{count} rounds with %{lives} %{word} left.",
                  count: @round_limit,
                  lives: @lives,
                  word: if(@lives == 1, do: "life", else: "lives")
                )}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <button
                  id="spot-restart"
                  type="button"
                  phx-click="restart"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm"
                >
                  {gettext("Play again")}
                </button>
                <button
                  id="spot-change-level"
                  type="button"
                  phx-click="change_level"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-primary/35 bg-primary/10 px-5 py-2.5 text-sm font-semibold text-primary"
                >
                  {gettext("Change range")}
                </button>
              </div>
            </div>
          <% @game_over? -> %>
            <div
              id="spot-game-over"
              class="rounded-3xl border border-rose-500/30 bg-rose-500/10 p-6 text-center shadow-sm"
            >
              <h2 class="text-xl font-semibold tracking-tight">{gettext("Out of lives")}</h2>
              <p class="mt-1 text-sm text-base-content/70">
                {gettext("You made it to round %{round}.", round: @r + 1)}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <button
                  id="spot-restart"
                  type="button"
                  phx-click="restart"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm"
                >
                  {gettext("Try again")}
                </button>
                <button
                  id="spot-change-level"
                  type="button"
                  phx-click="change_level"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-primary/35 bg-primary/10 px-5 py-2.5 text-sm font-semibold text-primary"
                >
                  {gettext("Change range")}
                </button>
              </div>
            </div>
          <% true -> %>
            <div
              id="spot-game"
              phx-hook=".SpotNumberAudio"
              data-phase={@phase}
              data-sequence-key={"#{@level}-#{@seed}-#{@r}"}
              data-clips={@clips_json}
              data-audio-lang={@language.locale()}
              class="space-y-4"
            >
              <div class="flex items-center justify-between gap-2 rounded-2xl border border-base-300/60 bg-base-200/40 px-3 py-1.5 text-xs">
                <span id="spot-round" class="font-medium text-base-content/70">
                  {gettext("%{level} · Round %{current} of %{total}",
                    level: @level,
                    current: min(@r + 1, @round_limit),
                    total: @round_limit
                  )}
                </span>
                <div class="flex items-center gap-2">
                  <span id="spot-lives" class="font-semibold text-primary">
                    {String.duplicate("❤ ", @lives) |> String.trim()}
                  </span>
                  <button
                    id="spot-change-level"
                    type="button"
                    phx-click="change_level"
                    class="rounded-full px-2.5 py-1 text-xs font-semibold text-primary hover:bg-primary/10"
                  >
                    {gettext("Change")}
                  </button>
                </div>
              </div>

              <section class="rounded-3xl border border-primary/30 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm">
                <p class="text-xs font-semibold uppercase tracking-[0.18em] text-base-content/55">
                  {gettext("Your number")}
                </p>
                <p
                  id="spot-target"
                  class={[
                    "mt-2 text-5xl font-bold tracking-tight text-primary",
                    zh_language?(@language) && "font-cjk"
                  ]}
                >
                  {@sequence && @sequence.target}
                </p>
                <p id="spot-target-chinese" class="mt-1 text-sm text-base-content/60">
                  {@sequence && @sequence.target_chinese}
                </p>
              </section>

              <%= cond do %>
                <% @phase == "ready" -> %>
                  <button
                    id="spot-start"
                    type="button"
                    phx-click="start"
                    class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm"
                  >
                    <.icon name="hero-play" class="size-4" />
                    {gettext("Start listening")}
                  </button>
                <% @phase == "playing" -> %>
                  <div class="space-y-3">
                    <button
                      id="spot-tap"
                      type="button"
                      phx-click="tap"
                      class="flex min-h-24 w-full items-center justify-center gap-3 rounded-3xl border-2 border-primary bg-primary/15 px-4 py-5 text-xl font-bold text-primary shadow-sm transition-all hover:bg-primary/25 active:scale-[0.98]"
                    >
                      <.icon name="hero-hand-raised" class="size-8" />
                      {gettext("That's my number!")}
                    </button>
                    <p id="spot-listening-hint" class="text-center text-xs text-base-content/55">
                      {gettext("Listen… tap only when you hear %{number}.",
                        number: spot_target_text(@sequence, @language)
                      )}
                    </p>
                    <button
                      id="spot-replay"
                      type="button"
                      data-spot-replay
                      phx-click="replay"
                      class="mx-auto flex min-h-10 items-center justify-center gap-2 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-xs font-semibold text-base-content/75 hover:bg-base-200"
                    >
                      <.icon name="hero-arrow-path" class="size-4" />
                      {gettext("Replay sequence")}
                    </button>
                  </div>
                <% @phase == "audio_error" -> %>
                  <div
                    id="spot-audio-error"
                    class="rounded-3xl border border-amber-500/40 bg-amber-500/10 p-4 text-center shadow-sm"
                  >
                    <p class="text-sm font-semibold">
                      {gettext("We couldn't play the numbers.")}
                    </p>
                    <p class="mt-1 text-xs text-base-content/65">
                      {gettext("No life was lost. Try again.")}
                    </p>
                    <button
                      id="spot-retry-audio"
                      type="button"
                      phx-click="start"
                      class="mt-3 inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm"
                    >
                      {gettext("Retry audio")}
                    </button>
                  </div>
                <% true -> %>
                  <div
                    id="spot-result"
                    data-result={@result}
                    class={[
                      "rounded-3xl border p-4 text-center shadow-sm",
                      if(@result == "correct",
                        do: "border-emerald-500/40 bg-emerald-500/10",
                        else: "border-rose-500/40 bg-rose-500/10"
                      )
                    ]}
                  >
                    <p id="spot-result-title" class="text-base font-semibold">
                      {result_title(@result)}
                    </p>
                    <p id="spot-result-detail" class="mt-1 text-sm text-base-content/65">
                      {result_detail(@result, @sequence, @language)}
                    </p>
                    <div class="mt-4 flex flex-col gap-2 sm:flex-row sm:justify-center">
                      <button
                        id="spot-next"
                        type="button"
                        phx-click="next"
                        class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm"
                      >
                        {if @r + 1 >= @round_limit,
                          do: gettext("See results"),
                          else: gettext("Next round")}
                      </button>
                      <button
                        id="spot-replay-result"
                        type="button"
                        data-spot-replay
                        phx-click="replay"
                        class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80"
                      >
                        {gettext("Replay sequence")}
                      </button>
                    </div>
                  </div>
              <% end %>
            </div>
        <% end %>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".SpotNumberAudio">
        export default {
          mounted() {
            this.audio = new Audio();
            this.timers = [];
            this.currentIndex = -1;
            this.clipStart = null;
            this.startedKey = null;
            this.lastPhase = null;
            this.generation = 0;
            this.errorSent = false;
            this.onTap = (e) => {
              const btn = e.target && e.target.closest ? e.target.closest("#spot-tap") : null;
              if (btn) this.tap();
            };
            this.onKey = (e) => {
              if ((e.code === "Space" || e.code === "Enter") && this.el.dataset.phase === "playing") {
                const target = e.target;
                if (target && (target.tagName === "BUTTON" || target.tagName === "INPUT" || target.tagName === "TEXTAREA")) return;
                e.preventDefault();
                this.tap();
              }
            };
            this.onReplayClick = (e) => {
              const btn = e.target && e.target.closest ? e.target.closest("[data-spot-replay]") : null;
              if (btn) { e.preventDefault(); this.playSequence(0); }
            };
            this.el.addEventListener("click", this.onTap);
            this.el.addEventListener("click", this.onReplayClick);
            window.addEventListener("keydown", this.onKey);
            this.audio.addEventListener("ended", () => {
              if (this.currentIndex >= 0) this.onClipEnd(this.currentIndex, this.generation);
            });
            this.audio.addEventListener("error", () => {
              if (this.el.dataset.phase === "playing" && this.currentIndex >= 0) {
                this.pushAudioError(this.currentIndex, this.generation);
              }
            });
            this.sync();
          },
          updated() { this.sync(); },
          destroyed() {
            this.stop();
            this.el.removeEventListener("click", this.onTap);
            this.el.removeEventListener("click", this.onReplayClick);
            window.removeEventListener("keydown", this.onKey);
          },
          clips() {
            try { return JSON.parse(this.el.dataset.clips || "[]"); } catch (_e) { return []; }
          },
          sync() {
            const phase = this.el.dataset.phase || "";
            const key = this.el.dataset.sequenceKey || "";
            if (phase === "playing") {
              if (this.startedKey !== key) {
                this.startedKey = key;
                this.playSequence(0);
              }
            } else if (phase === "result") {
              if (this.lastPhase !== "result") this.stop();
              this.startedKey = null;
            } else {
              this.stop();
              this.startedKey = null;
            }
            this.lastPhase = phase;
          },
          playSequence(start) {
            this.generation++;
            const gen = this.generation;
            this.stopTimers();
            this.stopAudio();
            this.currentIndex = -1;
            this.clipStart = null;
            this.errorSent = false;
            const clips = this.clips();
            if (!clips.length) { this.pushTimeout(); return; }
            this.playClip(Math.max(0, Math.min(start, clips.length - 1)), gen);
          },
          playClip(index, gen) {
            if (gen !== this.generation) return;
            const clips = this.clips();
            if (index >= clips.length) { this.currentIndex = -1; this.pushTimeout(); return; }
            const clip = clips[index];
            this.currentIndex = index;
            this.clipStart = null;
            this.errorSent = false;
            if (!clip.url) {
              this.pushAudioError(index, gen);
              return;
            }
            this.audio.src = clip.url;
            try {
              this.audio.currentTime = 0;
              const p = this.audio.play();
              if (p && p.then) {
                p.then(() => {
                  if (gen === this.generation) this.clipStart = Date.now();
                }).catch(() => {
                  if (gen === this.generation) this.pushAudioError(index, gen);
                });
              } else {
                this.clipStart = Date.now();
              }
            } catch (_e) {
              this.pushAudioError(index, gen);
            }
          },
          pushAudioError(index, gen) {
            if (gen !== this.generation || this.errorSent) return;
            if (this.el.dataset.phase !== "playing") return;
            this.errorSent = true;
            this.stopTimers();
            this.stopAudio();
            this.currentIndex = -1;
            this.clipStart = null;
            this.pushEvent("audio_error", { clip_index: index });
          },
          onClipEnd(index, gen) {
            if (gen !== undefined && gen !== this.generation) return;
            const phase = this.el.dataset.phase;
            if (phase !== "playing" && phase !== "result") return;
            const clips = this.clips();
            const idx = typeof index === "number" ? index : this.currentIndex;
            if (idx < 0 || idx >= clips.length) return;
            const gap = Number(clips[idx].gap_ms || 1000);
            const timer = setTimeout(() => {
              if (gen === undefined || gen === this.generation) this.playClip(idx + 1, this.generation);
            }, gap);
            this.timers.push(timer);
          },
          tap() {
            if (this.el.dataset.phase !== "playing" || this.currentIndex < 0 || this.clipStart === null) return;
            const offset = Math.max(0, Date.now() - this.clipStart);
            this.pushEvent("tap", { clip_index: this.currentIndex, offset_ms: offset });
          },
          pushTimeout() {
            if (this.el.dataset.phase === "playing") this.pushEvent("timeout", {});
          },
          stopTimers() {
            this.timers.forEach((t) => clearTimeout(t));
            this.timers = [];
          },
          stopAudio() {
            try { this.audio.pause(); } catch (_e) {}
          },
          stop() {
            this.generation++;
            this.stopTimers();
            this.stopAudio();
            this.currentIndex = -1;
            this.clipStart = null;
          }
        };
      </script>
    </Layouts.app>
    """
  end

  defp apply_setup_params(socket, params) do
    socket = reset_session(socket)

    if canonical_params_match?(params, %{}) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: scoped_path(@path), replace: true)}
    end
  end

  defp apply_session_params(socket, params, level, seed) do
    language = language_code(socket)
    r = parse_non_neg_int(params["r"], 0)
    lives = parse_lives(params["lives"])
    phase = parse_phase(params["phase"])
    result = parse_result(params["result"])

    completed? = r >= @round_limit
    game_over? = lives <= 0 and not completed?
    round_index = if completed?, do: @round_limit - 1, else: r
    round_seed = round_seed(seed, round_index)

    sequence =
      Numbers.spot_round(level, round_seed,
        total: 8,
        target_count: 1,
        language: language
      )

    phase =
      cond do
        completed? or game_over? -> "done"
        phase == "playing" -> "playing"
        phase == "audio_error" -> "audio_error"
        phase == "result" and result in @results -> "result"
        true -> "ready"
      end

    result = if phase == "result", do: result, else: nil
    clips_json = build_clips_json(sequence, language)

    socket =
      socket
      |> assign(:setup?, false)
      |> assign(:completed?, completed?)
      |> assign(:game_over?, game_over?)
      |> assign(:level, level)
      |> assign(:seed, seed)
      |> assign(:r, r)
      |> assign(:lives, lives)
      |> assign(:phase, phase)
      |> assign(:result, result)
      |> assign(:sequence, sequence)
      |> assign(:clips_json, clips_json)

    expected =
      expected_params(level, seed, r, lives, phase_for_url(completed?, game_over?, phase), result)

    if canonical_params_match?(params, expected) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: spot_path(expected), replace: true)}
    end
  end

  defp reset_session(socket) do
    socket
    |> assign(:setup?, true)
    |> assign(:completed?, false)
    |> assign(:game_over?, false)
    |> assign(:level, nil)
    |> assign(:seed, nil)
    |> assign(:r, 0)
    |> assign(:lives, @max_lives)
    |> assign(:phase, "ready")
    |> assign(:result, nil)
    |> assign(:sequence, nil)
    |> assign(:clips_json, "[]")
  end

  defp round_seed(seed, round_index) do
    rem(seed + round_index * 7919, 999_999_999)
  end

  defp build_clips_json(sequence, language) do
    clips =
      Enum.map(sequence.items, fn item ->
        url =
          case NumberAudio.ensure_url(item.zh_text,
                 language: language,
                 assume_remote_exists: true
               ) do
            {:ok, %{url: url}} -> url
            {:error, _} -> ""
          end

        %{
          index: item.index,
          text: item.zh_text,
          url: url,
          duration_ms: item.duration_ms,
          gap_ms: item.gap_ms
        }
      end)

    Jason.encode!(clips)
  end

  defp result_title("correct"), do: gettext("Correct! That's your number.")
  defp result_title("wrong"), do: gettext("That was a different number.")
  defp result_title("slow"), do: gettext("Too slow — that was your number.")
  defp result_title("timeout"), do: gettext("Too slow — you missed your number.")
  defp result_title(_), do: gettext("Round over")

  defp result_detail(_result, nil, _language), do: ""

  defp result_detail("correct", sequence, language),
    do: gettext("You heard %{number}.", number: spot_target_text(sequence, language))

  defp result_detail("wrong", sequence, language),
    do:
      gettext("You tapped at the wrong time. Your number was %{number}.",
        number: spot_target_text(sequence, language)
      )

  defp result_detail("slow", sequence, language),
    do:
      gettext("You tapped after the window closed. Your number was %{number}.",
        number: spot_target_text(sequence, language)
      )

  defp result_detail("timeout", sequence, language),
    do: gettext("Your number was %{number}.", number: spot_target_text(sequence, language))

  defp result_detail(_result, sequence, language),
    do: gettext("Your number was %{number}.", number: spot_target_text(sequence, language))

  defp expected_params(level, seed, r, lives, phase, result) do
    session_params(level, seed, r, lives, phase, result)
  end

  defp session_params(level, seed, r, lives, phase, result) do
    %{
      "level" => Atom.to_string(level),
      "seed" => Integer.to_string(seed),
      "r" => Integer.to_string(r),
      "lives" => Integer.to_string(lives),
      "phase" => phase
    }
    |> maybe_put("result", result)
  end

  defp phase_for_url(_completed?, _game_over?, "done"), do: "done"
  defp phase_for_url(_completed?, _game_over?, phase), do: phase

  defp spot_path(params) do
    path =
      case URI.encode_query(params) do
        "" -> @path
        query -> @path <> "?" <> query
      end

    scoped_path(path)
  end

  defp maybe_put(params, _key, nil), do: params
  defp maybe_put(params, _key, ""), do: params
  defp maybe_put(params, key, value), do: Map.put(params, key, value)

  defp canonical_params_match?(params, expected) do
    only_allowed? = Enum.all?(Map.keys(params), &(&1 in ["language" | @url_keys]))

    normalized =
      params
      |> Map.take(@url_keys)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()

    only_allowed? and normalized == expected
  end

  defp parse_seed(seed) when is_binary(seed) do
    case Integer.parse(String.trim(seed)) do
      {parsed, ""} when parsed > 0 and parsed <= 999_999_999 -> parsed
      _ -> nil
    end
  end

  defp parse_seed(_), do: nil

  defp parse_non_neg_int(value, default) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed >= 0 -> parsed
      _ -> default
    end
  end

  defp parse_non_neg_int(_value, default), do: default

  defp parse_lives(value) do
    parse_non_neg_int(value, @max_lives) |> min(@max_lives)
  end

  defp parse_phase(value) when value in ["ready", "playing", "result", "audio_error", "done"],
    do: value

  defp parse_phase(_), do: "ready"

  defp parse_result(value) when value in @results, do: value
  defp parse_result(_), do: nil

  defp random_seed, do: :rand.uniform(999_999_999)

  defp language_code(socket) do
    socket.assigns[:language_code] || Languages.code(socket.assigns.language)
  end

  defp zh_language?(language), do: Languages.code(language) == "zh"

  defp spot_target_text(nil, _language), do: ""

  defp spot_target_text(sequence, language) do
    if zh_language?(language), do: sequence.target, else: sequence.target_chinese
  end
end
