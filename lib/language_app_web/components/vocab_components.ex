defmodule LanguageAppWeb.VocabComponents do
  @moduledoc """
  Presentational components and formatting helpers shared by the vocabulary
  (`/vocab`) and flashcard review (`/vocab/review`) screens.
  """

  use LanguageAppWeb, :html

  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Languages
  alias LanguageApp.Vocabulary.SRS

  @tag_tones [
    "bg-violet-500/12 text-violet-700 ring-1 ring-violet-500/20 dark:text-violet-300",
    "bg-sky-500/12 text-sky-700 ring-1 ring-sky-500/20 dark:text-sky-300",
    "bg-emerald-500/12 text-emerald-700 ring-1 ring-emerald-500/20 dark:text-emerald-300",
    "bg-amber-500/12 text-amber-700 ring-1 ring-amber-500/20 dark:text-amber-300",
    "bg-rose-500/12 text-rose-700 ring-1 ring-rose-500/20 dark:text-rose-300",
    "bg-teal-500/12 text-teal-700 ring-1 ring-teal-500/20 dark:text-teal-300",
    "bg-fuchsia-500/12 text-fuchsia-700 ring-1 ring-fuchsia-500/20 dark:text-fuchsia-300",
    "bg-indigo-500/12 text-indigo-700 ring-1 ring-indigo-500/20 dark:text-indigo-300"
  ]

  @doc """
  Renders a saved-word card for a `LanguageApp.Vocabulary.UserWordProgress`
  struct whose `dictionary_entry` association is preloaded.

  `id` is the DOM id for the card (also used as the LiveView stream id).
  """
  attr :progress, :map, required: true
  attr :id, :string, required: true
  attr :all_tags, :list, default: []
  attr :tag_editor_open?, :boolean, default: false
  attr :audio_pending?, :boolean, default: false
  attr :definition_pending?, :boolean, default: false

  def vocab_word_card(assigns) do
    assigns =
      assigns
      |> assign(:entry, assigns.progress.dictionary_entry)
      |> assign(:progress_tags, sorted_progress_tags(assigns.progress))
      |> assign(:new_tag_form, to_form(%{"name" => ""}, as: :tag))

    ~H"""
    <article
      id={@id}
      class="group rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm transition-colors duration-150 hover:border-primary/35 hover:bg-base-200/80"
    >
      <div class="flex items-start justify-between gap-3">
        <div class="min-w-0 flex-1 space-y-1">
          <div class="flex flex-wrap items-baseline gap-x-3 gap-y-0.5">
            <h3 class="font-cjk text-2xl font-semibold leading-tight tracking-tight">
              {@entry.simplified}
            </h3>
            <span
              :if={
                @entry.pinyin not in [nil, ""] and
                  Languages.feature?(@entry.language_code || "zh", :reading_aid)
              }
              id={"vocab-word-pinyin-#{@entry.id}"}
              class="text-sm font-medium text-primary/90"
            >
              {@entry.pinyin}
            </span>
          </div>
          <div
            :if={@definition_pending?}
            id={"vocab-definition-loading-#{@entry.id}"}
            role="status"
            class="inline-flex items-center gap-1.5 text-sm leading-relaxed text-base-content/60"
          >
            <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
            {gettext("Looking up definition…")}
          </div>
          <p
            :if={not @definition_pending? and WordLookup.missing_definition?(@entry)}
            id={"vocab-definition-unavailable-#{@entry.id}"}
            class="line-clamp-2 text-sm leading-relaxed text-base-content/50"
          >
            {gettext("Definition unavailable")}
          </p>
          <p
            :if={not @definition_pending? and not WordLookup.missing_definition?(@entry)}
            class="line-clamp-2 text-sm leading-relaxed text-base-content/75"
          >
            {format_definitions(@entry.definitions)}
          </p>
          <div
            :if={@audio_pending?}
            id={"vocab-audio-loading-#{@entry.id}"}
            role="status"
            class="inline-flex items-center gap-1.5 text-xs font-medium text-base-content/55"
          >
            <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
            {gettext("Preparing audio…")}
          </div>
        </div>
        <div class="flex shrink-0 flex-col items-end gap-1.5">
          <.hsk_badge level={@entry.hsk_level} language={Map.get(@entry, :language_code)} />
          <.status_badge status={@progress.status} />
        </div>
      </div>

      <div
        :if={@progress_tags != []}
        id={"vocab-tags-#{@entry.id}"}
        class="mt-3 flex flex-wrap items-center gap-1.5"
      >
        <span
          :for={tag <- @progress_tags}
          id={"vocab-tag-#{@entry.id}-#{tag.id}"}
          class={[
            "inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[0.68rem] font-semibold",
            tag_chip_class(tag)
          ]}
        >
          <.icon name="hero-tag" class="size-3" />
          {tag.name}
        </span>
      </div>

      <div class="mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-base-300/50 pt-3">
        <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-base-content/60">
          <span class="inline-flex items-center gap-1">
            <.icon name="hero-clock" class="size-3.5" />
            {due_label(@progress)}
          </span>
          <span :if={interval_label(@progress)} class="inline-flex items-center gap-1">
            <.icon name="hero-arrow-path" class="size-3.5" />
            {interval_label(@progress)}
          </span>
        </div>
        <div class="flex items-center gap-1.5">
          <button
            id={"vocab-edit-tags-#{@entry.id}"}
            type="button"
            phx-click="toggle_tag_editor"
            phx-value-entry-id={@entry.id}
            aria-expanded={to_string(@tag_editor_open?)}
            class={[
              "inline-flex min-h-11 items-center gap-1 rounded-full border px-3 py-1.5 text-xs font-semibold transition-colors focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
              if(@tag_editor_open?,
                do: "border-violet-500/40 bg-violet-500/15 text-violet-700 dark:text-violet-300",
                else:
                  "border-base-300/70 bg-base-100/50 text-base-content/70 hover:border-violet-500/35 hover:bg-violet-500/10"
              ),
              "phx-click-loading:pointer-events-none phx-click-loading:opacity-60"
            ]}
          >
            <.icon name="hero-tag" class="size-3.5" />
            {gettext("Tags")}
          </button>
          <button
            :if={@progress.status != "known"}
            id={"mark-known-#{@entry.id}"}
            type="button"
            phx-click="mark_word"
            phx-value-entry-id={@entry.id}
            phx-value-status="known"
            class="inline-flex min-h-11 items-center gap-1 rounded-full border border-emerald-500/30 bg-emerald-500/10 px-3 py-1.5 text-xs font-semibold text-emerald-700 transition-colors hover:bg-emerald-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-500 disabled:cursor-wait phx-click-loading:pointer-events-none phx-click-loading:opacity-60 dark:text-emerald-300"
          >
            <.icon name="hero-check" class="size-3.5" />
            {gettext("Known")}
          </button>
          <button
            :if={@progress.status != "needs_practice"}
            id={"mark-practice-#{@entry.id}"}
            type="button"
            phx-click="mark_word"
            phx-value-entry-id={@entry.id}
            phx-value-status="needs_practice"
            class="inline-flex min-h-11 items-center gap-1 rounded-full border border-amber-500/30 bg-amber-500/10 px-3 py-1.5 text-xs font-semibold text-amber-700 transition-colors hover:bg-amber-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-amber-500 disabled:cursor-wait phx-click-loading:pointer-events-none phx-click-loading:opacity-60 dark:text-amber-300"
          >
            <.icon name="hero-arrow-path" class="size-3.5" />
            {gettext("Practice")}
          </button>
        </div>
      </div>

      <div
        :if={@tag_editor_open?}
        id={"vocab-tag-editor-#{@entry.id}"}
        class="mt-3 space-y-3 rounded-2xl border border-violet-500/25 bg-violet-500/5 p-3"
      >
        <div class="space-y-2">
          <p class="text-[0.68rem] font-semibold uppercase tracking-[0.14em] text-base-content/50">
            {gettext("Tags for this word")}
          </p>
          <p :if={@all_tags == []} class="text-xs text-base-content/55">
            {gettext("No tags yet. Create your first tag below.")}
          </p>
          <div class="flex flex-wrap gap-1.5">
            <button
              :for={tag <- @all_tags}
              id={"vocab-tag-toggle-#{@entry.id}-#{tag.id}"}
              type="button"
              phx-click="toggle_word_tag"
              phx-value-entry-id={@entry.id}
              phx-value-tag-id={tag.id}
              aria-pressed={to_string(Enum.any?(@progress_tags, &(&1.id == tag.id)))}
              class={[
                "inline-flex min-h-9 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-semibold transition-all duration-150 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60",
                if(Enum.any?(@progress_tags, &(&1.id == tag.id)),
                  do: tag_chip_class(tag) <> " border-transparent shadow-sm",
                  else:
                    "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-violet-500/35 hover:bg-violet-500/10"
                )
              ]}
            >
              <.icon
                name={
                  if Enum.any?(@progress_tags, &(&1.id == tag.id)),
                    do: "hero-check",
                    else: "hero-plus"
                }
                class="size-3"
              />
              {tag.name}
            </button>
          </div>
        </div>

        <.form
          for={@new_tag_form}
          id={"vocab-new-tag-form-#{@entry.id}"}
          phx-submit="create_tag_for_word"
          class="flex flex-col gap-2 sm:flex-row sm:items-end"
        >
          <input type="hidden" name="entry_id" value={@entry.id} />
          <div class="min-w-0 flex-1">
            <.input
              field={@new_tag_form[:name]}
              type="text"
              id={"vocab-new-tag-name-#{@entry.id}"}
              label={gettext("New tag")}
              placeholder={gettext("e.g. Class 5")}
              maxlength="40"
              autocomplete="off"
              class="w-full input input-sm bg-base-100/60"
            />
          </div>
          <button
            id={"vocab-new-tag-submit-#{@entry.id}"}
            type="submit"
            class="inline-flex min-h-10 shrink-0 items-center justify-center gap-1.5 rounded-xl bg-primary px-3.5 py-2 text-xs font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-submit-loading:pointer-events-none phx-submit-loading:opacity-60"
          >
            <.icon name="hero-plus" class="size-4" />
            {gettext("Add")}
          </button>
        </.form>
      </div>
    </article>
    """
  end

  @doc "Returns a deterministic, accessible color chip class for a tag."
  def tag_chip_class(%{id: id}), do: tag_chip_class(id)
  def tag_chip_class(id) when is_integer(id), do: Enum.at(@tag_tones, rem(id, length(@tag_tones)))
  def tag_chip_class(_tag), do: Enum.at(@tag_tones, 0)

  @doc "Returns the sorted tags loaded on a word-progress struct."
  def sorted_progress_tags(%{tags: tags}) when is_list(tags) do
    Enum.sort_by(tags, &{String.downcase(&1.name), &1.id})
  end

  def sorted_progress_tags(_progress), do: []

  @doc "Renders a colored level pill (HSK or CEFR). Unranked entries show a muted badge."
  attr :level, :integer, default: nil
  attr :language, :any, default: nil

  def hsk_badge(assigns) do
    ~H"""
    <span class={[
      "inline-flex shrink-0 items-center rounded-full px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider",
      hsk_level_class(@level)
    ]}>
      {level_label(@level, @language)}
    </span>
    """
  end

  @doc "Renders a colored word-progress status pill."
  attr :status, :string, required: true

  def status_badge(assigns) do
    ~H"""
    <span class={[
      "inline-flex shrink-0 items-center gap-1.5 rounded-full px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider",
      status_class(@status)
    ]}>
      <span class="size-1.5 rounded-full bg-current" aria-hidden="true"></span>
      {status_label(@status)}
    </span>
    """
  end

  @doc """
  Formats a dictionary entry's definitions for compact display.

  Accepts a list of gloss strings, maps with `"en"`/`"pos"` keys, or a single
  map. Shows at most `limit` senses separated by a middle dot.
  """
  def format_definitions(definitions, limit \\ 2)

  def format_definitions(definitions, limit) when is_list(definitions) do
    definitions
    |> Enum.map(&definition_text/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.take(limit)
    |> case do
      [] -> "No definition yet"
      parts -> Enum.join(parts, " · ")
    end
  end

  def format_definitions(%{} = definition, limit), do: format_definitions([definition], limit)
  def format_definitions(_definitions, _limit), do: "No definition yet"

  @doc "Human-readable due label for a word-progress map."
  def due_label(%{status: status}) when status in ["known", "new", "saved"],
    do: "Not scheduled"

  def due_label(%{due_at: nil}), do: "No due date"

  def due_label(%{due_at: %DateTime{} = due_at}) do
    diff = DateTime.diff(due_at, DateTime.utc_now(), :second)

    cond do
      diff <= 0 -> "Due now"
      diff < 60 -> "Due in <1m"
      diff < 3600 -> "Due in #{div(diff, 60)}m"
      diff < 86_400 -> "Due in #{div(diff, 3600)}h"
      diff < 86_400 * 7 -> "Due in #{div(diff, 86_400)}d"
      true -> "Due " <> Calendar.strftime(due_at, "%b %-d")
    end
  end

  def due_label(_progress), do: "No due date"

  @doc "Human-readable review interval label, or nil when the word has no schedule."
  def interval_label(%{reps: reps, interval_days: interval})
      when is_integer(reps) and reps > 0 and is_number(interval) and interval > 0 do
    "#{format_interval(interval)} interval"
  end

  def interval_label(_progress), do: nil

  @doc """
  Formats the next interval (e.g. `"10m"`, `"12h"`, `"1d"`, `"4d"`) that the
  SRS scheduler would assign for `rating`. Purely for button previews.
  """
  def rating_interval_label(progress, rating) do
    result = SRS.review(progress, rating, now: DateTime.utc_now())
    format_interval(result.interval_days)
  end

  @doc "Formats a number of days as a short interval string."
  def format_interval(days) when is_number(days) and days >= 1 do
    if days >= 30 do
      "#{trim_float(days / 30)}mo"
    else
      "#{trim_float(days)}d"
    end
  end

  def format_interval(days) when is_number(days) and days > 0 do
    hours = days * 24

    if hours >= 1 do
      "#{trim_float(hours)}h"
    else
      "#{max(round(days * 24 * 60), 1)}m"
    end
  end

  def format_interval(_days), do: "0m"

  defp trim_float(number) do
    rounded = Float.round(number * 1.0, 1)

    if rounded == Float.round(rounded) do
      Integer.to_string(trunc(rounded))
    else
      :erlang.float_to_binary(rounded, decimals: 1)
    end
  end

  defp definition_text(text) when is_binary(text), do: String.trim(text)

  defp definition_text(%{} = sense) do
    pos = Map.get(sense, "pos") || Map.get(sense, :pos)
    en = Map.get(sense, "en") || Map.get(sense, :en)

    text =
      cond do
        is_binary(en) -> String.trim(en)
        is_list(en) -> en |> Enum.filter(&is_binary/1) |> Enum.join("; ")
        true -> ""
      end

    cond do
      text == "" -> ""
      is_binary(pos) and pos != "" -> "#{pos}. #{text}"
      true -> text
    end
  end

  defp definition_text(_other), do: ""

  defp level_label(nil, _language), do: "–"

  defp level_label(level, language) when is_integer(level) do
    Languages.level_label(language || "zh", level)
  end

  defp level_label(level, _language), do: to_string(level)

  defp hsk_level_class(1), do: "bg-emerald-500/15 text-emerald-700 dark:text-emerald-300"

  defp hsk_level_class(2),
    do: "bg-teal-500/15 text-teal-700 dark:text-teal-300"

  defp hsk_level_class(3), do: "bg-sky-500/15 text-sky-700 dark:text-sky-300"
  defp hsk_level_class(4), do: "bg-violet-500/15 text-violet-700 dark:text-violet-300"
  defp hsk_level_class(5), do: "bg-amber-500/15 text-amber-700 dark:text-amber-300"
  defp hsk_level_class(6), do: "bg-rose-500/15 text-rose-700 dark:text-rose-300"
  defp hsk_level_class(7), do: "bg-fuchsia-500/15 text-fuchsia-700 dark:text-fuchsia-300"
  defp hsk_level_class(8), do: "bg-indigo-500/15 text-indigo-700 dark:text-indigo-300"
  defp hsk_level_class(9), do: "bg-orange-500/15 text-orange-700 dark:text-orange-300"
  defp hsk_level_class(_level), do: "bg-base-300/60 text-base-content/60"

  defp status_label("saved"), do: gettext("Saved")
  defp status_label("learning"), do: gettext("Learning")
  defp status_label("needs_practice"), do: gettext("Needs practice")
  defp status_label("known"), do: gettext("Known")
  defp status_label("new"), do: gettext("New")
  defp status_label(status), do: status

  defp status_class("saved"), do: "bg-primary/15 text-primary"
  defp status_class("learning"), do: "bg-sky-500/15 text-sky-700 dark:text-sky-300"

  defp status_class("needs_practice"),
    do: "bg-amber-500/15 text-amber-700 dark:text-amber-300"

  defp status_class("known"), do: "bg-emerald-500/15 text-emerald-700 dark:text-emerald-300"
  defp status_class(_status), do: "bg-base-300/60 text-base-content/60"
end
