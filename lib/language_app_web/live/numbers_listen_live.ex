defmodule LanguageAppWeb.NumbersListenLive do
  @moduledoc """
  Numbers-only listening practice (`/vocab/listen/numbers`), requires auth.

  The learner picks a number difficulty (`easy` 1–99, `medium` 100–999,
  `hard` 1,000–99,999), hears a spoken number in the current language
  (Mandarin, Spanish, or French), and types digits or number words. Grading is
  deterministic via `LanguageApp.Numbers.matches?/3`, and all resumable state
  (`level`, `seed`, `q`, `a`, `s`, `r`, `o`) lives in URL query params so
  reload, reconnect, and browser back/forward restore the exact question and
  progress.
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.Content.NumberAudio
  alias LanguageApp.Languages
  alias LanguageApp.Numbers

  @round_limit 10
  @levels Numbers.levels()
  @path "/vocab/listen/numbers"
  @url_keys ~w(level seed q a s r o e)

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
      |> assign(:page_title, "Number listening")
      |> assign(:noindex, true)
      |> assign(:levels, @levels)
      |> assign(:round_limit, @round_limit)
      |> assign_defaults()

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
    seed = random_seed()
    language = language_code(socket)

    values =
      Numbers.list_rounds(level, seed, @round_limit, language) |> Enum.map(& &1.value)

    params = session_params(level, seed, [], nil, nil, values)
    {:noreply, push_patch(socket, to: numbers_path(params))}
  end

  def handle_event("submit_answer", %{"answer" => raw}, socket)
      when is_binary(raw) and not socket.assigns.unavailable? and not socket.assigns.summary? do
    if socket.assigns.answer == nil and socket.assigns.current != nil and
         not socket.assigns.audio_blocked? do
      normalized = String.trim(raw)

      cond do
        normalized == "" ->
          {:noreply, assign(socket, :answer_error, gettext("Type the number you heard."))}

        String.length(normalized) > 60 ->
          {:noreply, assign(socket, :answer_error, gettext("That answer is too long."))}

        true ->
          score =
            if Numbers.matches?(socket.assigns.current.value, normalized, language_code(socket)),
              do: 100,
              else: 0

          params =
            session_params(
              socket.assigns.level,
              socket.assigns.seed,
              socket.assigns.history,
              normalized,
              score,
              socket.assigns.round_values
            )

          {:noreply, socket |> assign(:answer_error, nil) |> push_patch(to: numbers_path(params))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("submit_answer", _params, socket) do
    {:noreply, assign(socket, :answer_error, gettext("Type the number you heard."))}
  end

  def handle_event("next", _params, socket) do
    if socket.assigns.graded? and socket.assigns.q < @round_limit do
      history = socket.assigns.history ++ [socket.assigns.score]

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          history,
          nil,
          nil,
          socket.assigns.round_values
        )

      {:noreply, push_patch(socket, to: numbers_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("restart", _params, socket) do
    if is_atom(socket.assigns.level) and socket.assigns.level in @levels do
      seed = random_seed()

      language = language_code(socket)

      values =
        Numbers.list_rounds(socket.assigns.level, seed, @round_limit, language)
        |> Enum.map(& &1.value)

      params = session_params(socket.assigns.level, seed, [], nil, nil, values)
      {:noreply, push_patch(socket, to: numbers_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("audio_error", _params, socket) do
    if socket.assigns.current != nil and socket.assigns.answer == nil and
         not socket.assigns.unavailable? and not socket.assigns.summary? and
         not socket.assigns.playback_failed? do
      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.history,
          socket.assigns.answer,
          socket.assigns.score,
          socket.assigns.round_values,
          true
        )

      {:noreply, push_patch(socket, to: numbers_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("retry_audio", _params, socket) do
    if socket.assigns.current != nil and not socket.assigns.unavailable? and
         not socket.assigns.summary? do
      audio_url = audio_url_for(socket.assigns.current, language_code(socket))
      previous_url = socket.assigns.audio_url

      params =
        session_params(
          socket.assigns.level,
          socket.assigns.seed,
          socket.assigns.history,
          socket.assigns.answer,
          socket.assigns.score,
          socket.assigns.round_values,
          false
        )

      socket =
        cond do
          is_nil(audio_url) -> socket
          audio_url == previous_url -> push_event(socket, "audio_retry", %{})
          true -> socket
        end

      if socket.assigns.playback_failed? or audio_url != previous_url do
        {:noreply, push_patch(socket, to: numbers_path(params))}
      else
        {:noreply, assign(socket, :audio_url, audio_url)}
      end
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
      <div id="numbers-listen-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Listening · Numbers")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Number listening")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext(
                "Hear a number and write what you heard — like catching your order in a food hall."
              )}
            </p>
          </div>
          <.link
            id="numbers-back-link"
            navigate={language_path(@language, ~p"/vocab/listen")}
            class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            aria-label={gettext("Back to listening games")}
          >
            <.icon name="hero-arrow-left" class="size-5" />
          </.link>
        </header>

        <%= cond do %>
          <% @setup? -> %>
            <div id="numbers-setup" class="space-y-4">
              <section class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-5 shadow-sm">
                <h2 class="text-base font-semibold tracking-tight">
                  {gettext("Choose a number range")}
                </h2>
                <p class="mt-1 text-sm text-base-content/65">
                  {numbers_setup_copy(@language)}
                </p>
              </section>

              <div id="numbers-levels" class="grid gap-2 sm:grid-cols-3">
                <button
                  :for={level <- @levels}
                  id={"numbers-level-#{level}"}
                  type="button"
                  phx-click="choose_level"
                  phx-value-level={level}
                  class="flex min-h-24 flex-col items-center justify-center gap-1 rounded-2xl border border-primary/25 bg-primary/5 px-3 py-3 text-center shadow-sm transition-all duration-150 hover:-translate-y-0.5 hover:border-primary/50 hover:bg-primary/10 active:scale-[0.98]"
                >
                  <span class="text-lg font-semibold capitalize tracking-tight">{level}</span>
                  <span class="text-xs font-medium text-base-content/55">{Numbers.level_label(level)}</span>
                </button>
              </div>
            </div>
          <% @summary? -> %>
            <div
              id="numbers-summary"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <h2 class="text-xl font-semibold tracking-tight">
                {gettext("Number session complete")}
              </h2>
              <p id="numbers-summary-score" class="mt-1 text-sm text-base-content/65">
                {gettext("You got %{passed} of %{total} numbers right.",
                  passed: Enum.count(@history, &(&1 >= 80)),
                  total: @round_limit
                )}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <button
                  id="numbers-restart"
                  type="button"
                  phx-click="restart"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all hover:brightness-110"
                >
                  {gettext("Play again")}
                </button>
                <button
                  id="numbers-change-level"
                  type="button"
                  phx-click="change_level"
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-primary/35 bg-primary/10 px-5 py-2.5 text-sm font-semibold text-primary"
                >
                  {gettext("Change range")}
                </button>
              </div>
            </div>
          <% @unavailable? -> %>
            <div
              id="numbers-unavailable"
              class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
            >
              <p class="text-sm text-base-content/65">
                {gettext("That number game is not available. Choose another range.")}
              </p>
              <button
                id="numbers-change-level"
                type="button"
                phx-click="change_level"
                class="mt-4 rounded-2xl bg-primary px-4 py-2 text-sm font-semibold text-primary-content"
              >
                {gettext("Choose a range")}
              </button>
            </div>
          <% true -> %>
            <div
              id="numbers-question"
              phx-hook=".NumberListeningAudio"
              data-question-id={@current && @current.id}
              data-audio-url={@audio_url || ""}
              data-audio-text={@current && @current.zh_text}
              data-audio-lang={@language.locale()}
              data-audio-blocked={to_string(@audio_blocked?)}
              data-answered={to_string(@answer != nil)}
              class="space-y-4"
            >
              <audio id="numbers-audio" preload="auto" class="hidden"></audio>

              <div class="flex items-center justify-between gap-2 rounded-2xl border border-base-300/60 bg-base-200/40 px-3 py-1.5 text-xs">
                <span id="numbers-progress">
                  {gettext("%{level} · Question %{current} of %{total}",
                    level: @level,
                    current: @q + 1,
                    total: @round_limit
                  )}
                </span>
                <button
                  id="numbers-change"
                  type="button"
                  phx-click="change_level"
                  class="rounded-full px-2.5 py-1 text-xs font-semibold text-primary hover:bg-primary/10"
                >
                  {gettext("Change")}
                </button>
              </div>

              <div class="flex flex-col items-center gap-2 pt-2">
                <button
                  id="numbers-replay"
                  type="button"
                  aria-label={gettext("Replay number audio")}
                  class="flex size-16 items-center justify-center rounded-full border border-primary/35 bg-primary/10 text-primary shadow-sm hover:bg-primary/20 active:scale-95"
                >
                  <.icon name="hero-speaker-wave" class="size-8" />
                </button>
                <p class="text-center text-xs text-base-content/50">
                  {gettext("Listen, then type the number.")}
                </p>
                <div
                  :if={@audio_blocked?}
                  id="numbers-audio-error"
                  class="rounded-2xl border border-amber-500/40 bg-amber-500/10 px-3 py-2 text-center text-xs text-base-content/80"
                >
                  <p>{gettext("Audio unavailable for this number.")}</p>
                  <button
                    id="numbers-audio-retry"
                    type="button"
                    phx-click="retry_audio"
                    class="mt-2 rounded-full border border-primary/40 bg-primary/10 px-3 py-1 font-semibold text-primary"
                  >
                    {gettext("Retry audio")}
                  </button>
                </div>
              </div>

              <%= if @answer == nil and not @audio_blocked? do %>
                <.form
                  for={@form}
                  id="numbers-answer-form"
                  phx-submit="submit_answer"
                  class="space-y-3"
                >
                  <.input
                    field={@form[:answer]}
                    type="text"
                    id="numbers-answer-input"
                    label={gettext("Your answer")}
                    maxlength="60"
                    autocomplete="off"
                    placeholder={numbers_placeholder(@language)}
                    required
                  />
                  <p
                    :if={@answer_error}
                    id="numbers-answer-error"
                    class="text-sm font-medium text-rose-600"
                  >
                    {@answer_error}
                  </p>
                  <button
                    id="numbers-submit"
                    type="submit"
                    class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm"
                  >
                    {gettext("Check answer")}
                  </button>
                </.form>
              <% else %>
                <div
                  id="numbers-answer-submitted"
                  class="rounded-2xl border border-base-300/60 bg-base-200/40 p-4"
                >
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                    {gettext("Your answer")}
                  </p>
                  <p id="numbers-submitted-answer" class="mt-1 text-sm text-base-content/80">
                    {@answer}
                  </p>
                </div>
              <% end %>

              <%= if @graded? do %>
                <div
                  id="numbers-result"
                  data-correct={to_string(@score >= 80)}
                  class={[
                    "rounded-3xl border p-4 shadow-sm",
                    if(@score >= 80,
                      do: "border-emerald-500/40 bg-emerald-500/10",
                      else: "border-rose-500/40 bg-rose-500/10"
                    )
                  ]}
                >
                  <div class="flex items-center justify-between gap-2">
                    <p id="numbers-result-title" class="text-sm font-semibold">
                      {if @score >= 80, do: gettext("Correct"), else: gettext("Not quite")}
                    </p>
                    <p id="numbers-score" class="text-sm font-semibold tabular-nums">
                      {@score} / 100
                    </p>
                  </div>
                  <div
                    id="numbers-correct-answer"
                    class="mt-3 space-y-1 rounded-2xl border border-base-300/60 bg-base-100/40 p-3 text-sm"
                  >
                    <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/50">
                      {gettext("Correct number")}
                    </p>
                    <p
                      id="numbers-correct-value"
                      class={["text-base font-semibold", zh_language?(@language) && "font-cjk"]}
                    >
                      {@current.value}
                    </p>
                    <p id="numbers-correct-zh" class="text-sm font-medium text-primary">
                      {@current.zh_text}
                    </p>
                    <p
                      :if={@language_features[:reading_aid] && @current.pinyin not in [nil, ""]}
                      id="numbers-correct-pinyin"
                      class="text-sm text-base-content/70"
                    >
                      {@current.pinyin}
                    </p>
                    <p id="numbers-correct-variants" class="text-xs text-base-content/55">
                      {Enum.join(@current.variants, " · ")}
                    </p>
                  </div>
                  <button
                    id="numbers-next"
                    type="button"
                    phx-click="next"
                    class="mt-4 flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm"
                  >
                    {if @q == @round_limit - 1,
                      do: gettext("See results"),
                      else: gettext("Next number")}
                  </button>
                </div>
              <% end %>
            </div>
        <% end %>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".NumberListeningAudio">
        export default {
          mounted() {
            this.audio = null;
            this.lastQuestionId = null;
            this.currentUrl = "";
            this.errorSent = false;
            this.onClick = (e) => {
              const replay = e.target && e.target.closest ? e.target.closest("#numbers-replay") : null;
              if (replay) { e.preventDefault(); this.play(); }
            };
            this.onAudioError = () => this.reportAudioError();
            this.el.addEventListener("click", this.onClick);
            this.sync();
          },
          updated() { this.sync(); },
          destroyed() {
            this.el.removeEventListener("click", this.onClick);
            if (this.audio) this.audio.removeEventListener("error", this.onAudioError);
            this.stop();
          },
          handleEvent(event, _payload) {
            if (event === "audio_retry") {
              this.currentUrl = "";
              this.errorSent = false;
              this.play();
            }
          },
          reportAudioError() {
            if (this.el.dataset.answered === "true") return;
            if (this.el.dataset.audioBlocked === "true") return;
            if (this.errorSent) return;
            this.errorSent = true;
            this.pushEvent("audio_error", {});
          },
          sync() {
            const audio = this.el.querySelector("#numbers-audio");
            if (audio !== this.audio) {
              if (this.audio) this.audio.removeEventListener("error", this.onAudioError);
              this.audio = audio;
              if (this.audio) this.audio.addEventListener("error", this.onAudioError);
            }
            const id = this.el.dataset.questionId || "";
            const url = this.el.dataset.audioUrl || "";
            const answered = this.el.dataset.answered === "true";
            const blocked = this.el.dataset.audioBlocked === "true";
            if (!id) return;
            if (id !== this.lastQuestionId) {
              this.lastQuestionId = id;
              this.currentUrl = "";
              this.errorSent = false;
              this.stop();
              if (answered || blocked) return;
              this.play();
              return;
            }
            if (answered || blocked) {
              this.stop();
              return;
            }
            if (url && url !== this.currentUrl) {
              this.errorSent = false;
              this.play();
            }
          },
          play() {
            if (this.el.dataset.answered === "true") return;
            if (this.el.dataset.audioBlocked === "true") return;
            const url = this.el.dataset.audioUrl || "";
            if (this.audio && url) {
              if (this.currentUrl !== url) { this.currentUrl = url; this.audio.src = url; }
              this.errorSent = false;
              try {
                this.audio.currentTime = 0;
                const p = this.audio.play();
                if (p && p.catch) p.catch(() => { this.reportAudioError(); });
              } catch (_e) { this.reportAudioError(); }
            }
          },
          stop() {
            if (this.audio) { try { this.audio.pause(); } catch (_e) {} }
          }
        };
      </script>
    </Layouts.app>
    """
  end

  defp assign_defaults(socket) do
    socket
    |> assign(:setup?, true)
    |> assign(:summary?, false)
    |> assign(:unavailable?, false)
    |> assign(:level, nil)
    |> assign(:seed, nil)
    |> assign(:q, 0)
    |> assign(:history, [])
    |> assign(:round_values, [])
    |> assign(:rounds, [])
    |> assign(:current, nil)
    |> assign(:answer, nil)
    |> assign(:score, nil)
    |> assign(:graded?, false)
    |> assign(:answer_error, nil)
    |> assign(:audio_url, nil)
    |> assign(:audio_blocked?, false)
    |> assign(:playback_failed?, false)
    |> assign(:form, to_form(%{"answer" => ""}))
  end

  defp apply_setup_params(socket, params) do
    socket = assign_defaults(socket)

    if canonical_params_match?(params, %{}) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: scoped_path(@path), replace: true)}
    end
  end

  defp apply_session_params(socket, params, level, seed) do
    language = language_code(socket)

    history =
      case parse_history(params["r"]) do
        {:ok, scores} -> scores
        :error -> []
      end

    q = length(history)
    raw_o = params["o"]
    parsed_o = parse_values(raw_o)

    round_values =
      case parsed_o do
        {:ok, values} when values != [] ->
          values

        _ ->
          Numbers.list_rounds(level, seed, @round_limit, language)
          |> Enum.map(& &1.value)
          |> Enum.take(@round_limit)
      end

    expected_o =
      if raw_o not in [nil, ""] and match?({:ok, [_ | _]}, parsed_o), do: round_values, else: []

    rounds =
      round_values
      |> Enum.with_index()
      |> Enum.map(fn {value, index} -> Numbers.build_round(value, seed, index, language) end)

    unavailable? = length(rounds) < @round_limit
    summary? = q >= @round_limit

    answer =
      if not unavailable? and not summary? do
        case params["a"] do
          value when is_binary(value) ->
            trimmed = String.trim(value)
            if trimmed != "" and String.length(trimmed) <= 60, do: trimmed, else: nil

          _ ->
            nil
        end
      end

    current = if unavailable? or summary?, do: nil, else: Enum.at(rounds, q)

    score =
      cond do
        not is_binary(answer) ->
          nil

        is_integer(parsed = parse_score(params["s"])) ->
          parsed

        current != nil ->
          if Numbers.matches?(current.value, answer, language), do: 100, else: 0

        true ->
          0
      end

    graded? = is_binary(answer) and is_integer(score)
    audio_url = audio_url_for(current, language)

    playback_failed? =
      params["e"] == "1" and is_binary(audio_url) and not unavailable? and not summary?

    audio_blocked? =
      not unavailable? and not summary? and current != nil and
        (is_nil(audio_url) or playback_failed?)

    socket =
      socket
      |> assign(:setup?, false)
      |> assign(:summary?, summary?)
      |> assign(:unavailable?, unavailable?)
      |> assign(:level, level)
      |> assign(:seed, seed)
      |> assign(:q, q)
      |> assign(:history, history)
      |> assign(:round_values, round_values)
      |> assign(:rounds, rounds)
      |> assign(:current, current)
      |> assign(:answer, answer)
      |> assign(:score, score)
      |> assign(:graded?, graded?)
      |> assign(:answer_error, nil)
      |> assign(:audio_url, audio_url)
      |> assign(:audio_blocked?, audio_blocked?)
      |> assign(:playback_failed?, playback_failed?)
      |> assign(:form, to_form(%{"answer" => ""}))

    expected = session_params(level, seed, history, answer, score, expected_o, playback_failed?)

    if canonical_params_match?(params, expected) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: numbers_path(expected), replace: true)}
    end
  end

  defp audio_url_for(nil, _language), do: nil

  defp audio_url_for(%{zh_text: zh_text}, language) do
    case NumberAudio.ensure_url(zh_text, language: language, assume_remote_exists: true) do
      {:ok, %{url: url}} -> url
      {:error, _reason} -> nil
    end
  end

  defp session_params(level, seed, history, answer, score, values, playback_failed? \\ false) do
    %{
      "level" => Atom.to_string(level),
      "seed" => Integer.to_string(seed),
      "q" => Integer.to_string(length(history))
    }
    |> maybe_put("r", encode_history(history))
    |> maybe_put("o", encode_values(values))
    |> maybe_put("a", answer)
    |> maybe_put("s", if(is_integer(score), do: Integer.to_string(score)))
    |> maybe_put("e", if(playback_failed?, do: "1"))
  end

  defp numbers_path(params) do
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

  defp encode_history([]), do: nil
  defp encode_history(scores), do: Enum.join(scores, ",")

  defp encode_values([]), do: nil
  defp encode_values(values), do: Enum.map_join(values, ",", &to_string/1)

  defp parse_seed(seed) when is_binary(seed) do
    case Integer.parse(String.trim(seed)) do
      {parsed, ""} when parsed > 0 and parsed <= 999_999_999 -> parsed
      _ -> nil
    end
  end

  defp parse_seed(_seed), do: nil

  defp parse_history(nil), do: {:ok, []}
  defp parse_history(""), do: {:ok, []}

  defp parse_history(value) when is_binary(value) do
    parsed = value |> String.split(",") |> Enum.map(&parse_score/1)

    if Enum.all?(parsed, &is_integer/1) do
      {:ok, Enum.take(parsed, @round_limit)}
    else
      :error
    end
  end

  defp parse_history(_), do: :error

  defp parse_score(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed in 0..100 -> parsed
      _ -> nil
    end
  end

  defp parse_score(value) when is_integer(value) and value in 0..100, do: value
  defp parse_score(_), do: nil

  defp parse_values(nil), do: {:ok, []}
  defp parse_values(""), do: {:ok, []}

  defp parse_values(value) when is_binary(value) do
    parsed =
      value
      |> String.split(",")
      |> Enum.map(fn part ->
        case Integer.parse(String.trim(part)) do
          {int, ""} when int in 0..99_999 -> int
          _ -> nil
        end
      end)

    if Enum.all?(parsed, &is_integer/1) do
      {:ok, Enum.take(parsed, @round_limit)}
    else
      :error
    end
  end

  defp parse_values(_), do: :error

  defp canonical_params_match?(params, expected) do
    only_allowed? = Enum.all?(Map.keys(params), &(&1 in ["language" | @url_keys]))

    normalized =
      params
      |> Map.take(@url_keys)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()

    only_allowed? and normalized == expected
  end

  defp random_seed, do: :rand.uniform(999_999_999)

  defp language_code(socket) do
    socket.assigns[:language_code] || Languages.code(socket.assigns.language)
  end

  defp zh_language?(language), do: Languages.code(language) == "zh"

  defp numbers_setup_copy(language) do
    if zh_language?(language) do
      gettext(
        "10 rounds. Numbers may be read in several valid ways; digits, Chinese characters, or pinyin are accepted."
      )
    else
      gettext(
        "10 rounds. Type the number you heard in digits or %{language} words (accents optional).",
        language: Languages.get!(language).name()
      )
    end
  end

  defp numbers_placeholder(language) do
    if zh_language?(language) do
      gettext("e.g. 105, 一百零五, or yi bai ling wu")
    else
      gettext("e.g. 105 or %{example}", example: numbers_example(language))
    end
  end

  defp numbers_example(language) do
    case Languages.code(language) do
      "fr" -> "cent cinq"
      "es" -> "ciento cinco"
      _ -> Numbers.to_words(105, language)
    end
  end
end
