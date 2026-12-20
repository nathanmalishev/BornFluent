defmodule LanguageAppWeb.PracticeComponents do
  @moduledoc """
  Presentational components for pronunciation practice results.

  Results are rebuilt from persisted attempts (`Practice.result_for_attempt/1`)
  so the server-rendered feedback matches the stored policy outcomes. Word
  results show score cards (Overall, Pronunciation, Tone, Initial, Final) and
  per-syllable rows; sentence results add Fluency and render per-character chips
  in sentence order, grouped by tokens where available with punctuation as
  plain text. Accepted variants and unclear outcomes are never styled as
  errors.
  """

  use LanguageAppWeb, :html

  alias LanguageApp.Practice.Policy
  alias LanguageAppWeb.ReaderHelpers

  @score_dimensions [
    {"overall", "Overall", "practice-score-overall"},
    {"pronunciation", "Pronunciation", "practice-score-pronunciation"},
    {"tone", "Tone", "practice-score-tone"},
    {"initial", "Initial", "practice-score-initial"},
    {"final", "Final", "practice-score-final"}
  ]

  @sentence_dimensions [
    {"overall", "Overall", "practice-score-overall"},
    {"pronunciation", "Pronunciation", "practice-score-pronunciation"},
    {"fluency", "Fluency", "practice-score-fluency"},
    {"tone", "Tone", "practice-score-tone"},
    {"initial", "Initial", "practice-score-initial"},
    {"final", "Final", "practice-score-final"}
  ]

  @doc """
  Renders the full result panel for a `Practice.result_for_attempt/1` payload.
  """
  attr :result, :map, required: true
  attr :has_next?, :boolean, default: false
  attr :settings, :map, default: nil
  attr :details_open?, :boolean, default: false

  def result(assigns) do
    sentence? = Map.get(assigns.result, :kind) == "sentence"

    assigns =
      assigns
      |> assign(:sentence?, sentence?)
      |> assign(
        :show_test_mode_notice?,
        Map.get(assigns.result, :test?) == true and dev_or_test?()
      )
      |> assign(:dimensions, if(sentence?, do: @sentence_dimensions, else: @score_dimensions))
      |> assign(:tone_colors?, tone_colors?(assigns.settings))
      |> assign(:details_open?, assigns.details_open? == true)
      |> assign(
        :sentence_segments,
        if(sentence?, do: sentence_display_segments(assigns.result), else: [])
      )

    ~H"""
    <section
      id="practice-result"
      data-assessable={to_string(@result.assessable)}
      data-kind={@result[:kind] || "word"}
      data-details-open={to_string(@details_open?)}
      class="rounded-2xl border border-base-300/70 bg-base-200/40 p-2.5 sm:p-4"
    >
      <div
        :if={@show_test_mode_notice?}
        id="practice-test-mode-notice"
        class="mb-2 rounded-lg border border-sky-500/30 bg-sky-500/10 px-2.5 py-1.5 text-[0.7rem] font-medium text-sky-700 dark:text-sky-300"
      >
        {gettext("Test mode: these are fixture scores, not real pronunciation feedback.")}
      </div>

      <div id="practice-result-summary" class="flex flex-wrap items-center gap-1">
        <%= if @result.assessable do %>
          <div
            id="practice-overall-compact"
            class={[
              "flex items-baseline gap-1.5 rounded-xl border px-2.5 py-1",
              score_card_class(dimension_decision(@result, "overall"))
            ]}
          >
            <span class="text-[0.62rem] font-semibold uppercase tracking-[0.14em] text-base-content/55">
              {gettext("Overall")}
            </span>
            <span class="text-lg font-semibold tabular-nums">
              {format_score(score_value(@result.scores, "overall"))}
            </span>
          </div>

          <button
            id="practice-details-toggle"
            type="button"
            phx-click="toggle_details"
            aria-expanded={to_string(@details_open?)}
            aria-controls="practice-result-details"
            class="inline-flex min-h-9 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-2.5 py-1.5 text-xs font-semibold text-base-content/75 transition-colors hover:bg-base-200"
          >
            <.icon
              name={if @details_open?, do: "hero-chevron-up", else: "hero-chevron-down"}
              class="size-3.5"
            />
            {if @details_open?, do: gettext("Hide details"), else: gettext("Details")}
          </button>
        <% else %>
          <div
            id="practice-unassessable-compact"
            class="inline-flex items-center gap-1.5 rounded-xl border border-amber-500/35 bg-amber-500/10 px-2.5 py-1.5 text-amber-800 dark:text-amber-200"
          >
            <.icon name="hero-exclamation-circle" class="size-4" />
            <span class="text-sm font-semibold">{gettext("No score")}</span>
          </div>
        <% end %>

        <div class="ml-auto flex items-center gap-1">
          <button
            id="practice-retry-button"
            type="button"
            phx-click={JS.push("retry") |> JS.dispatch("practice:reset")}
            class="inline-flex min-h-9 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100 px-2.5 py-1.5 text-xs font-semibold text-base-content transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-path" class="size-3.5" />
            {gettext("Retry")}
          </button>
          <button
            id={if @sentence?, do: "practice-next-sentence-button", else: "practice-next-word-button"}
            type="button"
            phx-click={JS.push("next_item") |> JS.dispatch("practice:reset")}
            disabled={!@has_next?}
            aria-label={if @sentence?, do: gettext("Next sentence"), else: gettext("Next word")}
            class="inline-flex min-h-9 items-center justify-center gap-1 rounded-full bg-primary px-3 py-1.5 text-xs font-semibold text-primary-content transition-opacity hover:opacity-90 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            {gettext("Next")}
            <.icon name="hero-arrow-right" class="size-3.5" />
          </button>
        </div>
      </div>

      <%= if @result.assessable do %>
        <div
          id="practice-result-details"
          class={["mt-2.5 min-h-0 space-y-2.5", !@details_open? && "hidden"]}
        >
          <div
            id="practice-score-cards"
            class={[
              "grid grid-cols-2 gap-1.5",
              if(@sentence?, do: "sm:grid-cols-3 lg:grid-cols-6", else: "sm:grid-cols-5")
            ]}
          >
            <div
              :for={{key, label, id} <- @dimensions}
              id={id}
              class={[
                "rounded-xl border px-2.5 py-2",
                score_card_class(dimension_decision(@result, key))
              ]}
            >
              <p class="text-[0.62rem] font-semibold uppercase tracking-[0.14em] text-base-content/55">
                {label}
              </p>
              <p class="mt-0.5 text-lg font-semibold tabular-nums">
                {format_score(score_value(@result.scores, key))}
              </p>
            </div>
          </div>

          <%= if @sentence? do %>
            <div
              :if={@sentence_segments != []}
              id="practice-sentence-characters"
              class="flex flex-wrap items-end gap-x-2 gap-y-2 rounded-xl border border-base-300/60 bg-base-100/70 px-3 py-3"
            >
              <%= for segment <- @sentence_segments do %>
                <%= case segment do %>
                  <% {:plain, text} -> %>
                    <span class="pb-3 text-xl leading-none text-base-content/45">{text}</span>
                  <% {:token, characters} -> %>
                    <span class="inline-flex flex-wrap items-end gap-1">
                      <%= for character <- characters do %>
                        <span
                          id={"practice-char-#{character.syllable.index}"}
                          data-outcome={character.syllable.policy_outcome}
                          data-grapheme-index={character.grapheme_index}
                          data-token-position={character.token_position}
                          title={character.syllable.copy}
                          class={[
                            "inline-flex flex-col items-center rounded-lg border px-1.5 py-1",
                            outcome_border_class(character.syllable.outcome)
                          ]}
                        >
                          <span class="font-cjk text-lg font-semibold leading-none">
                            {character.syllable.hanzi}
                          </span>
                          <span
                            id={"practice-syllable-#{character.syllable.index}"}
                            class={[
                              "mt-0.5 text-[0.65rem] font-semibold leading-none",
                              outcome_text_class(character.syllable.outcome)
                            ]}
                          >
                            {character.syllable.surface_pinyin || character.syllable.pinyin || "—"}
                          </span>
                          <span class="mt-0.5 text-[0.6rem] font-medium leading-none text-base-content/55">
                            {tone_chip_compact(character.syllable)}
                          </span>
                        </span>
                      <% end %>
                    </span>
                <% end %>
              <% end %>
            </div>

            <p
              :if={@sentence_segments == []}
              id="practice-sentence-alignment-message"
              class="rounded-xl border border-base-300/60 bg-base-100/70 px-3 py-2.5 text-sm text-base-content/65"
            >
              {gettext(
                "Per-character feedback is unavailable for this recording; sentence scores are shown above."
              )}
            </p>
          <% else %>
            <div id="practice-syllables" class="space-y-1.5">
              <div
                :for={syllable <- @result.syllables}
                id={"practice-syllable-#{syllable.index}"}
                data-outcome={syllable.policy_outcome}
                class={[
                  "flex items-start gap-2.5 rounded-xl border px-2.5 py-2.5",
                  outcome_border_class(syllable.outcome)
                ]}
              >
                <div class="flex w-14 shrink-0 flex-col items-center gap-0.5">
                  <span class="font-cjk text-2xl font-semibold leading-none">{syllable.hanzi}</span>
                  <span
                    id={"practice-syllable-pinyin-#{syllable.index}"}
                    class={[
                      "text-xs font-medium",
                      pinyin_class(syllable.surface_pinyin || syllable.pinyin, @tone_colors?)
                    ]}
                  >
                    {syllable.surface_pinyin || syllable.pinyin || "—"}
                  </span>
                </div>

                <div class="min-w-0 flex-1 space-y-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <span
                      id={"practice-syllable-chip-#{syllable.index}"}
                      class={[
                        "inline-flex items-center rounded-full border px-2.5 py-0.5 text-xs font-semibold",
                        outcome_badge_class(syllable.outcome)
                      ]}
                    >
                      {syllable.label} · {tone_chip_text(syllable)}
                    </span>
                    <span
                      :if={syllable.surface_tone != syllable.citation_tone}
                      class="text-[0.7rem] font-medium text-base-content/55"
                    >
                      T{syllable.citation_tone} → T{syllable.surface_tone}
                    </span>
                  </div>

                  <p
                    id={"practice-syllable-copy-#{syllable.index}"}
                    class="text-sm leading-snug text-base-content/75"
                  >
                    {syllable.copy}
                  </p>

                  <p :if={syllable.style_note} class="text-xs leading-snug text-base-content/55">
                    {syllable.style_note}
                  </p>

                  <p
                    :if={syllable.coach_hint}
                    class="text-xs font-medium leading-snug text-amber-700 dark:text-amber-300"
                  >
                    {syllable.coach_hint}
                  </p>
                </div>
              </div>
            </div>
          <% end %>

          <div
            :if={@result.sandhi_notes != []}
            id="practice-sandhi-notes"
            class="rounded-xl border border-primary/25 bg-primary/5 px-3 py-2.5"
          >
            <h3 class="text-xs font-semibold uppercase tracking-[0.14em] text-primary/85">
              {gettext("Pronunciation notes")}
            </h3>
            <ul class="mt-1.5 space-y-1">
              <li
                :for={{note, index} <- Enum.with_index(@result.sandhi_notes)}
                id={"practice-sandhi-note-#{index}"}
                class="text-sm leading-snug text-base-content/80"
              >
                {note}
              </li>
            </ul>
          </div>

          <p
            :if={@result.summary && @result.summary.worst_tip}
            id="practice-tip"
            class="flex items-start gap-2 rounded-xl bg-base-200/70 px-3 py-2.5 text-sm leading-snug text-base-content/80"
          >
            <.icon name="hero-sparkles" class="mt-0.5 size-4 shrink-0 text-primary" />
            <span>{@result.summary.worst_tip}</span>
          </p>
        </div>
      <% else %>
        <div
          id="practice-unassessable-message"
          class="mt-2.5 rounded-xl border border-base-300/70 bg-base-200/60 px-3 py-2.5 text-sm leading-relaxed text-base-content/80"
        >
          <p class="font-semibold text-base-content">
            {gettext("No score for this recording")}
          </p>
          <p id="practice-unassessable-copy" class="mt-1 text-xs">
            {@result.message || gettext("We couldn't assess that recording — please try again.")}
          </p>
        </div>
      <% end %>
    </section>
    """
  end

  @doc """
  Renders the recorder hook region (`#practice-recorder`) and its live-patched
  context element (`#practice-recorder-context`) for word or sentence mode.
  The hook itself owns the recorder DOM (`phx-update="ignore"`); the context
  element carries up-to-date target id, kind, max duration and disabled state.
  """
  attr :kind, :string, required: true, values: ["word", "sentence"]
  attr :target_id, :integer, default: nil
  attr :max_duration_ms, :integer, default: 15_000
  attr :assessment_enabled?, :boolean, default: true

  def recorder(assigns) do
    assigns =
      assigns
      |> assign(:disabled_attr, !assigns.assessment_enabled? or is_nil(assigns.target_id))

    ~H"""
    <section class="shrink-0">
      <div
        id="practice-recorder"
        phx-hook="PitchRecorder"
        phx-update="ignore"
        data-assess-url={~p"/practice/assess"}
        data-kind={@kind}
        data-target-id={@target_id}
        data-max-duration-ms={@max_duration_ms}
        data-context-id="practice-recorder-context"
        class="rounded-2xl border border-base-300/70 bg-base-100 p-2 shadow-sm"
      >
        <div class="flex items-center gap-2">
          <button
            id="practice-record-button"
            type="button"
            disabled={@disabled_attr}
            data-state="idle"
            class="inline-flex min-h-12 flex-1 items-center justify-center gap-1.5 rounded-full bg-primary px-4 py-2 text-base font-semibold text-primary-content transition-colors hover:bg-primary/90 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <span id="practice-record-idle-content" class="inline-flex items-center gap-1.5">
              <.icon name="hero-microphone" class="size-5" />
              {gettext("Record")}
            </span>
            <span id="practice-record-stop-content" class="inline-flex items-center gap-1.5" hidden>
              <.icon name="hero-stop" class="size-5" />
              {gettext("Stop")}
            </span>
          </button>
          <button
            id="practice-cancel-button"
            type="button"
            hidden
            class="inline-flex min-h-12 items-center gap-1.5 rounded-full border border-rose-500/35 bg-rose-500/10 px-3 py-2 text-sm font-semibold text-rose-700 transition-colors hover:bg-rose-500/15 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-rose-500 dark:text-rose-300"
          >
            <.icon name="hero-x-mark" class="size-4" />
            {gettext("Cancel")}
          </button>
        </div>
        <div class="mt-1 flex items-center gap-2 px-1">
          <p
            id="practice-recorder-status"
            class="text-xs text-base-content/60"
            aria-live="polite"
          >
            {gettext("Ready")}
          </p>
          <p
            id="practice-recorder-error"
            class="hidden text-xs text-rose-600 dark:text-rose-400"
            role="alert"
          >
          </p>
        </div>
      </div>

      <div
        id="practice-recorder-context"
        hidden
        data-assess-url={~p"/practice/assess"}
        data-kind={@kind}
        data-target-id={@target_id}
        data-max-duration-ms={@max_duration_ms}
        data-disabled={to_string(!@assessment_enabled? or is_nil(@target_id))}
      >
      </div>
    </section>
    """
  end

  @doc """
  Builds display segments for a sentence result: `{:plain, text}` for
  punctuation/whitespace and `{:token, [character]}` grouping consecutive Hanzi
  that belong to the same token.
  """
  def sentence_display_segments(result) do
    characters = Map.get(result, :characters) || []
    by_grapheme = Map.new(characters, fn character -> {character.grapheme_index, character} end)
    graphemes = String.graphemes(Map.get(result, :text) || "")

    graphemes
    |> Enum.with_index()
    |> Enum.map(fn {grapheme, index} ->
      case Map.get(by_grapheme, index) do
        nil ->
          {:plain, grapheme}

        character ->
          token_key =
            cond do
              is_integer(Map.get(character, :token_id)) ->
                {:token, Map.get(character, :token_id)}

              is_integer(Map.get(character, :token_position)) ->
                {:token_position, Map.get(character, :token_position)}

              true ->
                {:solo, index}
            end

          {:char, character, token_key}
      end
    end)
    |> Enum.chunk_by(fn
      {:plain, _grapheme} -> :plain
      {:char, _character, token_key} -> token_key
    end)
    |> Enum.map(fn chunk ->
      case hd(chunk) do
        {:plain, _} ->
          {:plain, Enum.map_join(chunk, fn {:plain, grapheme} -> grapheme end)}

        {:char, _character, _key} ->
          {:token, Enum.map(chunk, fn {:char, character, _key} -> character end)}
      end
    end)
  end

  @doc "Reads a score value from either string-keyed or atom-keyed score maps."
  def score_value(scores, key) when is_map(scores) do
    cond do
      Map.has_key?(scores, key) -> Map.get(scores, key)
      Map.has_key?(scores, to_string(key)) -> Map.get(scores, to_string(key))
      true -> nil
    end
  end

  def score_value(_, _), do: nil

  @doc "Decision band for a dimension score on a result payload."
  def dimension_decision(result, key) do
    score = score_value(result.scores, key)

    dimensions = result[:summary] && result.summary[:dimensions]

    decision =
      case dimensions do
        %{} = map ->
          atom_key = safe_existing_atom(key)
          entry = Map.get(map, key) || (atom_key && Map.get(map, atom_key))

          case entry do
            %{decision: decision} -> decision
            _ -> nil
          end

        _ ->
          nil
      end

    decision || Policy.decision_for_score(score)
  end

  @doc "Formats a score for display (em dash when nil)."
  def format_score(nil), do: "—"
  def format_score(score) when is_float(score), do: :erlang.float_to_binary(score, decimals: 0)
  def format_score(score) when is_integer(score), do: Integer.to_string(score)
  def format_score(_), do: "—"

  @doc "Tailwind classes for a score card border/background."
  def score_card_class("no_correction"), do: "border-emerald-500/35 bg-emerald-500/10"
  def score_card_class("uncertain"), do: "border-amber-500/35 bg-amber-500/10"
  def score_card_class("review"), do: "border-rose-500/35 bg-rose-500/10"
  def score_card_class(_), do: "border-base-300/70 bg-base-200/40"

  @doc "Tailwind border/background classes for a syllable outcome row."
  def outcome_border_class(outcome) do
    case outcome_key(outcome) do
      "exact" -> "border-emerald-500/30 bg-emerald-500/[0.04]"
      "accepted_variant" -> "border-emerald-500/35 bg-emerald-500/[0.06]"
      "unclear" -> "border-amber-500/35 bg-amber-500/[0.06]"
      "wrong" -> "border-rose-500/40 bg-rose-500/[0.06]"
      _ -> "border-base-300/70 bg-base-200/40"
    end
  end

  @doc "Tailwind badge classes for a syllable outcome (never red for accepted/unclear)."
  def outcome_badge_class(outcome) do
    case outcome_key(outcome) do
      "exact" ->
        "border-emerald-500/40 bg-emerald-500/15 text-emerald-700 dark:text-emerald-300"

      "accepted_variant" ->
        "border-emerald-500/40 bg-emerald-500/15 text-emerald-700 dark:text-emerald-300"

      "unclear" ->
        "border-amber-500/40 bg-amber-500/15 text-amber-700 dark:text-amber-300"

      "wrong" ->
        "border-rose-500/40 bg-rose-500/15 text-rose-700 dark:text-rose-300"

      _ ->
        "border-base-300/70 bg-base-200/60 text-base-content/70"
    end
  end

  @doc "Text color class for a syllable outcome (never red for accepted/unclear)."
  def outcome_text_class(outcome) do
    case outcome_key(outcome) do
      "exact" -> "text-emerald-700 dark:text-emerald-300"
      "accepted_variant" -> "text-emerald-700 dark:text-emerald-300"
      "unclear" -> "text-amber-700 dark:text-amber-300"
      "wrong" -> "text-rose-700 dark:text-rose-300"
      _ -> "text-base-content/65"
    end
  end

  @doc "Expected/heard tone chip text for a syllable result."
  def tone_chip_text(syllable) do
    expected = syllable.citation_tone || syllable.expected_tone || "—"
    heard = if is_integer(syllable.heard_tone), do: syllable.heard_tone, else: "—"
    "expected #{expected} → heard #{heard}"
  end

  @doc "Compact expected→heard tone marker for sentence character chips."
  def tone_chip_compact(syllable) do
    expected = syllable.citation_tone || syllable.expected_tone || "—"
    heard = if is_integer(syllable.heard_tone), do: syllable.heard_tone, else: "?"
    "#{expected}→#{heard}"
  end

  @doc "Tone color class for a pinyin string when tone colors are enabled."
  def pinyin_class(_pinyin, false), do: nil

  def pinyin_class(pinyin, true) when is_binary(pinyin) and pinyin != "" do
    ReaderHelpers.tone_class(ReaderHelpers.tone_of(pinyin))
  end

  def pinyin_class(_, _), do: nil

  defp dev_or_test? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and Mix.env() in [:dev, :test]
  end

  defp tone_colors?(%{tone_colors: value}), do: value == true
  defp tone_colors?(_), do: true

  defp safe_existing_atom(value) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> nil
  end

  defp safe_existing_atom(value) when is_atom(value), do: value
  defp safe_existing_atom(_), do: nil

  defp outcome_key(outcome) when is_atom(outcome), do: Atom.to_string(outcome)
  defp outcome_key(outcome) when is_binary(outcome), do: outcome
  defp outcome_key(_), do: nil
end
