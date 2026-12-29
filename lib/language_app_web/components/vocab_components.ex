defmodule LanguageAppWeb.VocabComponents do
  @moduledoc """
  Presentational components and formatting helpers shared by the vocabulary
  (`/vocab`) and flashcard review (`/vocab/review`) screens.
  """

  use LanguageAppWeb, :html

  alias LanguageApp.Languages
  alias LanguageApp.Vocabulary.SRS

  @doc """
  Renders a saved-word card for a `LanguageApp.Vocabulary.UserWordProgress`
  struct whose `dictionary_entry` association is preloaded.

  `id` is the DOM id for the card (also used as the LiveView stream id).
  """
  attr :progress, :map, required: true
  attr :id, :string, required: true

  def vocab_word_card(assigns) do
    assigns = assign(assigns, :entry, assigns.progress.dictionary_entry)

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
            <span :if={@entry.pinyin not in [nil, ""]} class="text-sm font-medium text-primary/90">
              {@entry.pinyin}
            </span>
          </div>
          <p class="line-clamp-2 text-sm leading-relaxed text-base-content/75">
            {format_definitions(@entry.definitions)}
          </p>
        </div>
        <div class="flex shrink-0 flex-col items-end gap-1.5">
          <.hsk_badge level={@entry.hsk_level} language={Map.get(@entry, :language_code)} />
          <.status_badge status={@progress.status} />
        </div>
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
          <span
            :if={category_name(@progress)}
            id={"vocab-category-#{@entry.id}"}
            class="inline-flex items-center gap-1 rounded-full bg-violet-500/10 px-2 py-0.5 text-[0.65rem] font-semibold text-violet-700 dark:text-violet-300"
          >
            <.icon name="hero-folder" class="size-3" />
            {category_name(@progress)}
          </span>
        </div>
        <div class="flex items-center gap-1.5">
          <button
            :if={@progress.status != "known"}
            id={"mark-known-#{@entry.id}"}
            type="button"
            phx-click="mark_word"
            phx-value-entry-id={@entry.id}
            phx-value-status="known"
            class="inline-flex min-h-11 items-center gap-1 rounded-full border border-emerald-500/30 bg-emerald-500/10 px-3 py-1.5 text-xs font-semibold text-emerald-700 transition-colors hover:bg-emerald-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-500 dark:text-emerald-300"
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
            class="inline-flex min-h-11 items-center gap-1 rounded-full border border-amber-500/30 bg-amber-500/10 px-3 py-1.5 text-xs font-semibold text-amber-700 transition-colors hover:bg-amber-500/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-amber-500 dark:text-amber-300"
          >
            <.icon name="hero-arrow-path" class="size-3.5" />
            {gettext("Practice")}
          </button>
        </div>
      </div>
    </article>
    """
  end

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

  defp category_name(%{category: %{name: name}}) when is_binary(name), do: name
  defp category_name(_progress), do: nil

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
