defmodule LanguageAppWeb.VocabLive do
  @moduledoc """
  Vocabulary (`/vocab`), requires authentication.

  Shows due-word stats and a review call-to-action, then the signed-in user's
  saved words with status filters and search. The word list is rendered with a
  LiveView stream (reset on filter/search changes) and each card can mark a
  word as known or needs practice via `LanguageApp.Vocabulary.mark_word/3`.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents

  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker
  alias LanguageApp.Vocabulary

  @filters ~w(all needs_practice learning known)

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Vocabulary")
      |> assign(:noindex, true)
      |> assign(:filter, "all")
      |> assign(:query, "")
      |> assign(:category_filter, "all")
      |> assign(:import_open?, false)
      |> assign(:import_form, import_form(%{}))
      |> load_vocab()

    if connected?(socket) do
      _ = WordLookup.subscribe()
      _ = WordLookup.enqueue_for_user(socket.assigns.current_user.id)
    end

    {:ok, socket}
  end

  def handle_info({:word_definitions_updated, _entry_ids}, socket) do
    {:noreply, load_vocab(socket)}
  end

  def handle_event("filter", %{"filter" => filter}, socket) when filter in @filters do
    {:noreply, load_vocab(socket, filter: filter)}
  end

  def handle_event("filter", _params, socket), do: {:noreply, socket}

  def handle_event("search", %{"query" => query}, socket) when is_binary(query) do
    {:noreply, load_vocab(socket, query: String.slice(query, 0, 80))}
  end

  def handle_event("search", _params, socket), do: {:noreply, socket}

  def handle_event("reset_filters", _params, socket) do
    {:noreply, load_vocab(socket, filter: "all", query: "", category_filter: "all")}
  end

  def handle_event(
        "category_filter",
        %{"category_filter" => %{"value" => value}},
        socket
      ) do
    {:noreply, load_vocab(socket, category_filter: value)}
  end

  def handle_event("category_filter", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_import", _params, socket) do
    {:noreply, assign(socket, :import_open?, not socket.assigns.import_open?)}
  end

  def handle_event("validate_import", %{"import" => params}, socket) when is_map(params) do
    {:noreply, assign(socket, :import_form, import_form(params))}
  end

  def handle_event("validate_import", _params, socket), do: {:noreply, socket}

  def handle_event("import_words", %{"import" => params}, socket) when is_map(params) do
    user = socket.assigns.current_user
    words = Map.get(params, "words", "")
    new_category = params |> Map.get("new_category", "") |> to_string() |> String.trim()
    category_id = normalize_optional_id(Map.get(params, "category_id"))
    status = normalize_import_status(Map.get(params, "status"))

    fill_category_first =
      truthy_import_flag(Map.get(params, "fill_category_first"))

    opts = [
      category_id: category_id,
      category_name: new_category,
      status: status,
      fill_category_first: fill_category_first,
      language: socket.assigns.language_code
    ]

    case Vocabulary.import_words(user.id, words, opts) do
      {:ok, %{imported: imported} = report} ->
        _ = enqueue_missing_word_audio(report)
        _ = WordLookup.enqueue_entries(report.entry_ids)

        socket =
          socket
          |> assign(:import_form, import_form(%{}))
          |> load_vocab(filter: "all", query: "", category_filter: "all")

        moved = Map.get(report, :moved, 0)

        socket =
          cond do
            imported > 0 or moved > 0 ->
              put_flash(socket, :info, import_success_message(report))

            report.duplicates != [] and report.invalid == [] ->
              put_flash(
                socket,
                :info,
                gettext("Those words are already in your vocabulary.")
              )

            report.invalid != [] ->
              put_flash(
                socket,
                :error,
                import_copy(socket.assigns.language_code).invalid
              )

            true ->
              put_flash(socket, :error, gettext("No words were imported."))
          end

        {:noreply, socket}

      {:error, :empty} ->
        {:noreply,
         socket
         |> assign(:import_form, import_form(params))
         |> put_flash(:error, import_copy(socket.assigns.language_code).empty)}

      {:error, :too_many} ->
        {:noreply,
         socket
         |> assign(:import_form, import_form(params))
         |> put_flash(:error, gettext("Import at most 500 words at a time."))}

      {:error, :invalid_category} ->
        {:noreply,
         socket
         |> assign(:import_form, import_form(params))
         |> put_flash(:error, gettext("That category is not available. Please choose another."))}

      {:error, :invalid_status} ->
        {:noreply,
         socket
         |> assign(:import_form, import_form(params))
         |> put_flash(:error, gettext("Choose a valid status: Saved, Learning, or Known."))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:import_form, import_form(params))
         |> put_flash(:error, gettext("Could not import those words. Please try again."))}
    end
  end

  def handle_event("import_words", _params, socket), do: {:noreply, socket}

  def handle_event("mark_word", %{"entry-id" => entry_id, "status" => status}, socket)
      when status in ["known", "needs_practice", "learning"] do
    with {id, ""} <- Integer.parse(to_string(entry_id)),
         {:ok, _progress} <-
           Vocabulary.mark_word(socket.assigns.current_user.id, id, status) do
      {:noreply, load_vocab(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("mark_word", _params, socket), do: {:noreply, socket}

  defp load_vocab(socket, opts \\ []) do
    user = socket.assigns.current_user
    filter = Keyword.get(opts, :filter, socket.assigns.filter)
    query = Keyword.get(opts, :query, socket.assigns.query)

    category_filter =
      opts
      |> Keyword.get(:category_filter, Map.get(socket.assigns, :category_filter, "all"))
      |> normalize_category_filter()

    language_code = socket.assigns.language_code
    all = Vocabulary.list_saved_words(user.id, status: :all, language: language_code)
    categories = Vocabulary.list_categories(user.id)

    counts = %{
      all: length(all),
      needs_practice: Enum.count(all, &(&1.status == "needs_practice")),
      learning: Enum.count(all, &(&1.status == "learning")),
      known: Enum.count(all, &(&1.status == "known"))
    }

    words =
      all
      |> Enum.filter(&matches_filter?(&1, filter))
      |> Enum.filter(&matches_query?(&1, query))
      |> Enum.filter(&matches_category?(&1, category_filter))

    socket
    |> assign(:filter, filter)
    |> assign(:query, query)
    |> assign(:category_filter, category_filter)
    |> assign(:categories, categories)
    |> assign(:search_form, to_form(%{"query" => query}))
    |> assign(:category_filter_form, to_form(%{"value" => category_filter}, as: :category_filter))
    |> assign(:due_count, due_count_for(user.id, category_filter, language_code))
    |> assign(:review_path, review_path(category_filter, socket.assigns.language_code))
    |> assign(:counts, counts)
    |> assign(:words_empty?, words == [])
    |> assign(:has_saved_words?, counts.all > 0)
    |> stream(:words, words, reset: true, dom_id: &word_dom_id/1)
  end

  defp enqueue_missing_word_audio(%{imported_entry_ids: entry_ids}) do
    Enum.each(entry_ids, fn entry_id ->
      case Vocabulary.get_dictionary_entry(entry_id) do
        %{audio_url: url} when is_binary(url) and url != "" -> :ok
        %{} -> GenerateWordAudioWorker.enqueue(entry_id)
        _ -> :ok
      end
    end)
  end

  defp enqueue_missing_word_audio(_report), do: :ok

  defp import_form(params) do
    defaults = %{
      "words" => "",
      "status" => "learning",
      "category_id" => "",
      "new_category" => "",
      "fill_category_first" => false
    }

    values =
      params
      |> Map.take(["words", "status", "category_id", "new_category", "fill_category_first"])
      |> Map.new(fn {key, value} -> {key, value} end)

    values =
      defaults
      |> Map.merge(values)
      |> Map.update!("fill_category_first", &truthy_import_flag/1)

    to_form(values, as: :import)
  end

  defp truthy_import_flag(value) when value in [true, "true", "on", "1", 1], do: true
  defp truthy_import_flag(_value), do: false

  defp normalize_import_status(status) when status in [nil, ""], do: "learning"
  defp normalize_import_status(status) when is_binary(status), do: String.trim(status)
  defp normalize_import_status(_status), do: "learning"

  defp import_status_options do
    [
      {gettext("Saved"), "saved"},
      {gettext("Learning"), "learning"},
      {gettext("Known"), "known"}
    ]
  end

  defp normalize_optional_id(nil), do: nil
  defp normalize_optional_id(""), do: nil

  defp normalize_optional_id(value) when is_integer(value), do: value

  defp normalize_optional_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp normalize_optional_id(_value), do: nil

  defp normalize_category_filter(value) when is_integer(value), do: to_string(value)

  defp normalize_category_filter(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed in ["", "all"] ->
        "all"

      trimmed == "uncategorized" ->
        "uncategorized"

      true ->
        case Integer.parse(trimmed) do
          {parsed, ""} -> to_string(parsed)
          _ -> "all"
        end
    end
  end

  defp normalize_category_filter(_value), do: "all"

  defp import_success_message(report) do
    imported = report.imported
    moved = Map.get(report, :moved, 0)
    total = imported + moved
    word_label = if total == 1, do: "word", else: "words"

    message =
      cond do
        moved > 0 and imported == 0 and report.category ->
          gettext("Moved %{count} %{words} into %{category}",
            count: moved,
            words: if(moved == 1, do: "word", else: "words"),
            category: report.category.name
          )

        report.category ->
          gettext("Imported %{count} %{words} into %{category}",
            count: total,
            words: word_label,
            category: report.category.name
          )

        true ->
          gettext("Imported %{count} %{words}", count: total, words: word_label)
      end

    message =
      case report.invalid do
        [] -> message
        invalid -> message <> " · " <> gettext("skipped %{count} invalid", count: length(invalid))
      end

    case Map.get(report, :duplicates, []) do
      [] ->
        message

      duplicates ->
        message <>
          " · " <>
          gettext("skipped %{count} already saved", count: length(duplicates))
    end
  end

  defp due_count_for(user_id, "all", language),
    do: Vocabulary.count_due_words(user_id, language: language)

  defp due_count_for(user_id, "uncategorized", language),
    do: Vocabulary.count_due_words(user_id, category: :uncategorized, language: language)

  defp due_count_for(user_id, category_filter, language) do
    case Integer.parse(category_filter) do
      {category_id, ""} ->
        Vocabulary.count_due_words(user_id, category: category_id, language: language)

      _ ->
        Vocabulary.count_due_words(user_id, language: language)
    end
  end

  defp review_path("all", language_code), do: language_path(language_code, "/vocab/review")

  defp review_path(category_filter, language_code),
    do: language_path(language_code, "/vocab/review?category=#{category_filter}")

  defp category_options(categories) do
    Enum.map(categories, &{&1.name, to_string(&1.id)})
  end

  defp category_filter_options(categories) do
    [
      {gettext("All categories"), "all"},
      {gettext("Uncategorized"), "uncategorized"}
      | category_options(categories)
    ]
  end

  defp matches_category?(_progress, "all"), do: true
  defp matches_category?(%{category_id: nil}, "uncategorized"), do: true
  defp matches_category?(_progress, "uncategorized"), do: false

  defp matches_category?(progress, category_filter) do
    progress.category_id != nil and to_string(progress.category_id) == category_filter
  end

  defp word_dom_id(%{dictionary_entry_id: entry_id}), do: "vocab-word-#{entry_id}"

  defp matches_filter?(_progress, "all"), do: true
  defp matches_filter?(progress, status), do: progress.status == status

  defp matches_query?(_progress, query) when query in [nil, ""], do: true

  defp matches_query?(progress, query) do
    needle = query |> String.trim() |> String.downcase()

    if needle == "" do
      true
    else
      entry = progress.dictionary_entry

      haystack =
        [
          entry.simplified,
          entry.traditional,
          entry.pinyin,
          format_definitions(entry.definitions, 10)
        ]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(haystack, needle)
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:vocab}
    >
      <div id="vocab-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="min-w-0 space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Review")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Vocabulary")}</h1>
            <p class="text-sm text-base-content/70">
              {gettext("Words you've saved and marked while reading. Review them before they slip.")}
            </p>
          </div>
          <div class="flex shrink-0 flex-wrap items-center justify-end gap-2">
            <.link
              id="vocab-manage-categories-link"
              navigate={language_path(@language, ~p"/vocab/categories")}
              class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-base-300 bg-base-200/60 px-3.5 py-2 text-sm font-semibold text-base-content/80 transition-all duration-150 hover:border-primary/40 hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-folder" class="size-4" />
              {gettext("Categories")}
            </.link>
            <button
              id="vocab-import-toggle"
              type="button"
              phx-click="toggle_import"
              aria-expanded={to_string(@import_open?)}
              class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-primary/40 bg-primary/10 px-3.5 py-2 text-sm font-semibold text-primary transition-all duration-150 hover:bg-primary/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name={if @import_open?, do: "hero-x-mark", else: "hero-plus"} class="size-4" />
              {if @import_open?, do: gettext("Close"), else: gettext("Import")}
            </button>
          </div>
        </header>

        <section
          :if={@import_open?}
          id="vocab-import-panel"
          class="rounded-3xl border border-primary/25 bg-base-200/60 p-5 shadow-sm"
        >
          <div class="flex items-start gap-3">
            <div class="flex size-10 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-arrow-up-tray" class="size-5" />
            </div>
            <div class="min-w-0">
              <h2 class="text-base font-semibold tracking-tight">{gettext("Import words")}</h2>
              <p class="mt-0.5 text-sm text-base-content/65">
                {import_copy(@language_code).instruction}
              </p>
            </div>
          </div>

          <.form
            for={@import_form}
            id="vocab-import-form"
            phx-change="validate_import"
            phx-submit="import_words"
            class="mt-4 space-y-3"
          >
            <.input
              field={@import_form[:words]}
              type="textarea"
              id="vocab-import-words"
              label={import_copy(@language_code).label}
              placeholder={import_copy(@language_code).placeholder}
              rows="3"
              autocomplete="off"
              class="w-full textarea bg-base-100/60"
            />

            <div class="grid gap-3 sm:grid-cols-2">
              <.input
                field={@import_form[:status]}
                type="select"
                id="vocab-import-status"
                label={gettext("Status")}
                options={import_status_options()}
                class="w-full select bg-base-100/60"
              />
              <.input
                field={@import_form[:category_id]}
                type="select"
                id="vocab-import-category"
                label={gettext("Category")}
                prompt={gettext("No category")}
                options={category_options(@categories)}
                class="w-full select bg-base-100/60"
              />
            </div>

            <.input
              field={@import_form[:new_category]}
              type="text"
              id="vocab-import-new-category"
              label={gettext("Or create a new category")}
              placeholder={gettext("e.g. Lesson 1")}
              maxlength="40"
              autocomplete="off"
              class="w-full input bg-base-100/60"
            />

            <.input
              field={@import_form[:fill_category_first]}
              type="checkbox"
              id="vocab-import-fill-category"
              label={gettext("Fill Category First")}
              class="checkbox checkbox-sm"
            />

            <button
              id="vocab-import-submit"
              type="submit"
              class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-arrow-up-tray" class="size-5" />
              {gettext("Import words")}
            </button>
          </.form>
        </section>

        <section
          id="vocab-due-summary"
          class="relative overflow-hidden rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/20 via-base-200/80 to-base-200/50 p-5 shadow-sm"
        >
          <div class="flex items-start justify-between gap-4">
            <div class="min-w-0">
              <p class="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                {gettext("Due today")}
              </p>
              <p id="due-count" class="mt-1 text-4xl font-semibold tabular-nums">
                {@due_count}
              </p>
              <p class="mt-1 text-sm text-base-content/65">
                {if @due_count > 0,
                  do: gettext("Ready when you are — a quick session keeps your streak alive."),
                  else: gettext("Nothing due right now. Nice work!")}
              </p>
            </div>
            <div class="flex size-12 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-fire" class="size-6" />
            </div>
          </div>

          <div class="mt-4">
            <%= if @due_count > 0 do %>
              <.link
                id="start-review-link"
                navigate={@review_path}
                class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                <.icon name="hero-bolt" class="size-5" />
                {gettext("Start review")}
                <span class="rounded-full bg-primary-content/20 px-2 py-0.5 text-xs font-semibold tabular-nums">
                  {@due_count} {gettext("due")}
                </span>
              </.link>
            <% else %>
              <button
                id="start-review-link"
                type="button"
                disabled
                class="flex min-h-12 w-full cursor-not-allowed items-center justify-center gap-2 rounded-2xl border border-dashed border-base-300 bg-base-100/30 px-4 py-3 text-sm font-medium text-base-content/50"
              >
                <.icon name="hero-check-circle" class="size-5" />
                {gettext("All caught up — nothing due")}
              </button>
            <% end %>
          </div>
        </section>

        <.link
          :if={@language_features[:tone_guesser]}
          id="tone-guess-link"
          navigate={language_path(@language, ~p"/vocab/tone-guess")}
          class="flex items-center justify-between gap-3 rounded-2xl border border-primary/30 bg-primary/10 p-4 shadow-sm transition-all duration-150 hover:border-primary/50 hover:bg-primary/15 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
        >
          <div class="flex min-w-0 items-center gap-3">
            <span class="flex size-11 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-speaker-wave" class="size-5" />
            </span>
            <div class="min-w-0">
              <p class="text-sm font-semibold tracking-tight">{gettext("Tone guess")}</p>
              <p class="text-xs text-base-content/65">
                {gettext("Hear a word and swipe toward the tone you heard.")}
              </p>
            </div>
          </div>
          <.icon name="hero-chevron-right" class="size-5 shrink-0 text-primary" />
        </.link>

        <.link
          :if={@language_features[:listening_game]}
          id="listening-game-link"
          navigate={language_path(@language, ~p"/vocab/listen")}
          class="flex items-center justify-between gap-3 rounded-2xl border border-primary/30 bg-primary/10 p-4 shadow-sm transition-all duration-150 hover:border-primary/50 hover:bg-primary/15 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
        >
          <div class="flex min-w-0 items-center gap-3">
            <span class="flex size-11 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
              <.icon name="hero-language" class="size-5" />
            </span>
            <div class="min-w-0">
              <p class="text-sm font-semibold tracking-tight">{gettext("Listening game")}</p>
              <p class="text-xs text-base-content/65">
                {gettext("Hear a sentence and write what you understood.")}
              </p>
            </div>
          </div>
          <.icon name="hero-chevron-right" class="size-5 shrink-0 text-primary" />
        </.link>

        <section id="vocab-stats" class="grid grid-cols-3 gap-3">
          <div
            id="vocab-saved-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-bookmark" class="size-3.5" />
              {gettext("Saved")}
            </p>
            <p id="saved-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.all}
            </p>
          </div>
          <div
            id="vocab-learning-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-arrow-path" class="size-3.5" />
              {gettext("Learning")}
            </p>
            <p id="learning-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.learning}
            </p>
          </div>
          <div
            id="vocab-known-summary"
            class="rounded-2xl border border-base-300/70 bg-base-200/50 p-3.5 shadow-sm"
          >
            <p class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
              <.icon name="hero-check-circle" class="size-3.5" />
              {gettext("Known")}
            </p>
            <p id="known-count" class="mt-1 text-2xl font-semibold tabular-nums">
              {@counts.known}
            </p>
          </div>
        </section>

        <div id="vocab-filters" class="space-y-3">
          <div
            role="group"
            aria-label={gettext("Filter saved words")}
            class="flex flex-wrap gap-2"
          >
            <%= for {key, label, count} <- [
                  {"all", gettext("All"), @counts.all},
                  {"needs_practice", gettext("Needs practice"), @counts.needs_practice},
                  {"learning", gettext("Learning"), @counts.learning},
                  {"known", gettext("Known"), @counts.known}
                ] do %>
              <button
                id={"vocab-filter-#{key}"}
                type="button"
                phx-click="filter"
                phx-value-filter={key}
                aria-pressed={to_string(@filter == key)}
                class={[
                  "inline-flex min-h-11 items-center gap-1.5 rounded-full border px-3.5 py-2 text-sm font-medium transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                  if(@filter == key,
                    do: "border-primary/60 bg-primary/15 text-primary shadow-sm",
                    else:
                      "border-base-300/70 bg-base-200/40 text-base-content/65 hover:border-primary/30 hover:bg-base-200/80 hover:text-base-content"
                  )
                ]}
              >
                <span>{label}</span>
                <span class={[
                  "rounded-full px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums",
                  if(@filter == key,
                    do: "bg-primary/20 text-primary",
                    else: "bg-base-300/60 text-base-content/60"
                  )
                ]}>
                  {count}
                </span>
              </button>
            <% end %>
          </div>

          <.form
            :if={@categories != []}
            for={@category_filter_form}
            id="vocab-category-filter-form"
            phx-change="category_filter"
          >
            <.input
              field={@category_filter_form[:value]}
              type="select"
              id="vocab-category-filter"
              label={gettext("Filter by category")}
              options={category_filter_options(@categories)}
              class="w-full select bg-base-100/60"
            />
          </.form>

          <.form
            for={@search_form}
            id="vocab-search-form"
            phx-change="search"
            phx-submit="search"
          >
            <.input
              field={@search_form[:query]}
              type="search"
              id="vocab-search"
              label={gettext("Search saved words")}
              placeholder={gettext("Hanzi, pinyin, or English")}
              phx-debounce="200"
              autocomplete="off"
              class="w-full input bg-base-100/60"
            />
          </.form>
        </div>

        <div id="vocab-list" phx-update="stream" class="space-y-3">
          <.vocab_word_card
            :for={{dom_id, progress} <- @streams.words}
            id={dom_id}
            progress={progress}
          />
        </div>

        <div
          :if={@words_empty?}
          id="vocab-empty"
          class="rounded-2xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
        >
          <div class="mx-auto flex size-12 items-center justify-center rounded-2xl bg-base-300/50 text-base-content/50">
            <.icon
              name={if @has_saved_words?, do: "hero-magnifying-glass", else: "hero-rectangle-stack"}
              class="size-6"
            />
          </div>
          <p class="mt-3 text-sm font-medium text-base-content/80">
            {if @has_saved_words?,
              do: gettext("No matching words"),
              else: gettext("No saved words yet")}
          </p>
          <p class="mt-1 text-sm text-base-content/60">
            {if @has_saved_words?,
              do: gettext("Try a different search or filter."),
              else: gettext("Tap a word while reading a story to save it for review.")}
          </p>
          <button
            :if={@has_saved_words?}
            id="vocab-reset-filters"
            type="button"
            phx-click="reset_filters"
            class="mt-4 inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-path" class="size-4" />
            {gettext("Show all words")}
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp import_copy("ru") do
    %{
      instruction: gettext("Paste Russian words separated by commas and choose a category."),
      label: gettext("Russian words"),
      placeholder: "мама, папа, книга",
      invalid: gettext("No words were imported. Make sure each entry contains Cyrillic letters."),
      empty: gettext("Enter at least one Russian word separated by commas.")
    }
  end

  defp import_copy(_language_code) do
    %{
      instruction: gettext("Paste Chinese words separated by commas and choose a category."),
      label: gettext("Chinese words"),
      placeholder: "苹果, 香蕉, 书",
      invalid:
        gettext("No words were imported. Make sure each entry contains Chinese characters."),
      empty: gettext("Enter at least one Chinese word separated by commas.")
    }
  end
end
