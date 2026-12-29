defmodule LanguageAppWeb.FlashcardsLive do
  @moduledoc """
  Flashcard review (`/vocab/review`), requires authentication.

  Builds a session queue from `LanguageApp.Vocabulary.due_words/2` (up to 50
  due `learning`/`needs_practice` words), deterministically shuffled per session
  seed. Cards reveal pinyin and definitions
  and rating buttons call `LanguageApp.Vocabulary.review_word/4`, advancing to
  the next card until the queue is complete. Rating `again` feeds the card back
  into the remaining session queue 4–10 cards later when enough cards remain;
  `hard`, `good`, and `easy` remove the card and schedule it for its next review
  via SRS. The review finishes once every card is removed.

  The session can be scoped to one vocabulary category via the `category`
  query param (`all`/omitted, `uncategorized`, or a user-owned category id)
  and optionally narrowed to one HSK level via the `level` query param (1..9).
  Invalid or foreign filter values canonicalize back to unfiltered, and
  changing either filter starts a fresh session.

  The review UI is URL/query-param driven so reloading or reconnecting restores
  the exact place in the session: `mode`, `category`, `level`, `seed` (shuffle
  seed for the session), `card` (current dictionary entry id or `"done"`), `revealed`,
  `completed`, `total`, rating counts (`again`, `hard`, `good`, `easy`),
  `requeue` (ids of pending retry cards), and `order` (the exact remaining queue
  order while retries are pending). State changes patch the URL
  (`push_patch/2`) and `handle_params/3` rebuilds assigns from the URL plus the
  due queue.

  The card prompt supports three persisted study modes (`user_settings.flashcard_mode`):
  `"read"` shows the Mandarin characters, `"listen"` plays the word audio
  without showing the characters until reveal, and `"both"` shows the
  characters and plays the audio.

  Word audio prefers the standalone per-word clip stored on
  `dictionary_entries.audio_url` (`LanguageApp.Library.get_word_audio/1`),
  falling back to legacy sentence-clip timings and then browser speech
  synthesis. When the word was saved from a sentence, the card also exposes a
  "play sentence" control that replays the sentence where the learner heard
  the word; imported words without a reference sentence simply omit it.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents

  alias LanguageApp.{Library, Settings, Storage, Vocabulary}

  @session_limit 50
  @rating_keys ~w(again hard good easy)
  @completed_rating_keys ~w(good easy)
  @requeue_rating_keys ~w(again)
  @again_requeue_min_gap 4
  @again_requeue_max_gap 10
  @modes ~w(read listen both)
  @url_param_keys ~w(mode category level seed card revealed completed total again hard good easy requeue order)

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Review")
      |> assign(:noindex, true)
      |> assign(:rating_options, rating_options())
      |> assign(:mode_options, mode_options())
      |> assign(:mode, "read")
      |> assign(:category, "all")
      |> assign(:selected_level, nil)
      |> assign(:levels, [])
      |> assign(:level_counts, %{all: 0, levels: %{}})
      |> assign(:seed, nil)
      |> assign(:categories, [])
      |> assign(:selected_category, nil)
      |> assign(:category_label, nil)
      |> assign(:category_options, [])
      |> assign(:category_form, to_form(%{"value" => "all"}, as: :category))
      |> assign(:has_category_picker?, false)
      |> assign(:show_settings?, false)
      |> assign(:mobile_category_open?, false)
      |> assign(:queue, [])
      |> assign(:total, 0)
      |> assign(:completed, 0)
      |> assign(:reviewed_count, 0)
      |> assign(:remaining, 0)
      |> assign(:revealed?, false)
      |> assign(:finished?, false)
      |> assign(:ratings, empty_ratings())
      |> assign(:requeued_ids, [])
      |> assign_current()

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code || "zh"
    settings = Settings.get_user_settings(user.id)
    mode = normalize_mode(params["mode"] || settings.flashcard_mode)

    categories = Vocabulary.list_categories(user.id)
    has_uncategorized? = Vocabulary.has_uncategorized_words?(user.id)
    category = normalize_category(params["category"], categories, has_uncategorized?)
    category_scope = category_scope(category)
    selected_category = Enum.find(categories, &(to_string(&1.id) == category))
    category_label = category_label(category, selected_category)
    selected_level = normalize_level(params["level"])
    now = DateTime.utc_now()

    counts =
      Vocabulary.due_category_counts(user.id,
        now: now,
        hsk_level: selected_level,
        language: language_code
      )

    level_counts =
      Vocabulary.due_level_counts(user.id,
        now: now,
        category: category_scope,
        language: language_code
      )

    levels = level_options(level_counts, selected_level)

    ratings = parse_rating_counts(params)

    completed_total =
      @completed_rating_keys
      |> Enum.map(&Map.get(ratings, &1, 0))
      |> Enum.sum()

    completed = max(parse_non_negative_int(params["completed"]) || 0, completed_total)

    seed = parse_seed(params["seed"]) || random_seed()
    card_param = parse_card_param(params["card"])
    requeued_ids = parse_id_list(params["requeue"])
    order_ids = parse_id_list(params["order"])

    due =
      Vocabulary.due_words(
        user.id,
        limit: @session_limit,
        category: category_scope,
        hsk_level: selected_level,
        now: now,
        language: language_code
      )

    requeued_entries =
      load_entries(user.id, requeued_ids, category_scope, selected_level, language_code)

    effective_requeued_ids = Enum.map(requeued_entries, & &1.dictionary_entry_id)

    queue_entries =
      resolve_session_queue(
        due,
        seed,
        requeued_entries,
        effective_requeued_ids,
        order_ids,
        completed,
        user.id,
        category_scope,
        selected_level,
        language_code
      )

    {queue, card_matched?, finished?} =
      resolve_queue(queue_entries, card_param, completed)

    queue_ids = Enum.map(queue, & &1.dictionary_entry_id)
    effective_requeued_ids = Enum.filter(effective_requeued_ids, &(&1 in queue_ids))
    ordered_queue_ids = if effective_requeued_ids != [], do: queue_ids, else: []
    reviewed_count = completed + length(effective_requeued_ids)

    current = List.first(queue)
    remaining = if finished?, do: 0, else: length(queue)
    requested_total = parse_non_negative_int(params["total"]) || 0
    total = max(requested_total, completed + remaining)

    revealed? =
      not finished? and current != nil and card_matched? and truthy?(params["revealed"])

    socket =
      socket
      |> assign(:mode, mode)
      |> assign(:category, category)
      |> assign(:selected_level, selected_level)
      |> assign(:levels, levels)
      |> assign(:level_counts, level_counts)
      |> assign(:seed, seed)
      |> assign(:categories, categories)
      |> assign(:selected_category, selected_category)
      |> assign(:category_label, category_label)
      |> assign(:has_category_picker?, categories != [])
      |> assign(:category_options, category_options(categories, counts, has_uncategorized?))
      |> assign(:category_form, to_form(%{"value" => category}, as: :category))
      |> assign(:queue, queue)
      |> assign(:total, total)
      |> assign(:completed, completed)
      |> assign(:reviewed_count, reviewed_count)
      |> assign(:remaining, remaining)
      |> assign(:revealed?, revealed?)
      |> assign(:finished?, finished?)
      |> assign(:ratings, ratings)
      |> assign(:requeued_ids, effective_requeued_ids)
      |> assign_current()

    expected =
      build_review_params(
        mode,
        category,
        selected_level,
        card_param_value(current, finished?),
        revealed?,
        completed,
        total,
        ratings,
        effective_requeued_ids,
        ordered_queue_ids,
        seed
      )

    if canonical_params_match?(params, expected) or not connected?(socket) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: review_path(expected), replace: true)}
    end
  end

  def handle_event("reveal", _params, socket) do
    if socket.assigns.current != nil and not socket.assigns.finished? do
      params = review_params(socket.assigns, revealed?: true)
      {:noreply, push_patch(socket, to: review_path(params))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_mode", %{"mode" => mode}, socket) when mode in @modes do
    case Settings.update_user_settings(socket.assigns.current_user.id, %{flashcard_mode: mode}) do
      {:ok, _settings} ->
        params = review_params(socket.assigns, mode: mode)
        {:noreply, push_patch(socket, to: review_path(params))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, gettext("Could not save your flashcard mode."))}
    end
  end

  def handle_event("set_mode", _params, socket), do: {:noreply, socket}

  def handle_event("set_category", %{"category" => %{"value" => category}}, socket)
      when is_binary(category) do
    set_category(category, socket)
  end

  def handle_event("set_category", %{"category" => category}, socket)
      when is_binary(category) do
    set_category(category, socket)
  end

  def handle_event("set_category", _params, socket), do: {:noreply, socket}

  def handle_event("set_level", %{"level" => level}, socket) when is_binary(level) do
    level = normalize_level(level)

    if level == socket.assigns.selected_level do
      {:noreply, socket}
    else
      start_fresh_session(socket, socket.assigns.category, level)
    end
  end

  def handle_event("clear_flashcard_filters", _params, socket) do
    socket = assign(socket, :mobile_category_open?, false)

    if socket.assigns.category == "all" and socket.assigns.selected_level == nil do
      {:noreply, socket}
    else
      start_fresh_session(socket, "all", nil)
    end
  end

  def handle_event("open_settings", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_settings?, true)
     |> assign(:mobile_category_open?, false)}
  end

  def handle_event("close_settings", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_settings?, false)
     |> assign(:mobile_category_open?, false)}
  end

  def handle_event("toggle_category_dropdown", _params, socket) do
    {:noreply, assign(socket, :mobile_category_open?, not socket.assigns.mobile_category_open?)}
  end

  def handle_event("rate", %{"rating" => rating} = params, socket)
      when rating in @rating_keys do
    current = socket.assigns.current

    # Ignore ratings for unrevealed cards or stale events (e.g. a mobile
    # double-tap that lands after the queue has already advanced).
    if socket.assigns.revealed? and current != nil and
         entry_matches?(params["entry-id"], current.dictionary_entry_id) do
      case Vocabulary.review_word(
             socket.assigns.current_user.id,
             current.dictionary_entry_id,
             rating
           ) do
        {:ok, _progress} ->
          [_rated | rest] = socket.assigns.queue
          entry_id = current.dictionary_entry_id

          ratings =
            Map.update!(socket.assigns.ratings, rating, &(&1 + 1))

          {queue, completed, requeued_ids} =
            if rating in @requeue_rating_keys do
              next_requeued =
                if entry_id in socket.assigns.requeued_ids do
                  socket.assigns.requeued_ids
                else
                  socket.assigns.requeued_ids ++ [entry_id]
                end

              queue =
                insert_requeued(
                  rest,
                  current,
                  requeue_gap(socket.assigns.seed, entry_id)
                )

              {queue, socket.assigns.completed, next_requeued}
            else
              next_requeued = List.delete(socket.assigns.requeued_ids, entry_id)
              {rest, socket.assigns.completed + 1, next_requeued}
            end

          total = max(socket.assigns.total, completed + length(queue))
          reviewed_count = completed + length(requeued_ids)
          queue_ids = Enum.map(queue, & &1.dictionary_entry_id)
          ordered_queue_ids = if requeued_ids != [], do: queue_ids, else: []

          {card_value, finished?} =
            case queue do
              [next | _] -> {next.dictionary_entry_id, false}
              [] -> {"done", true}
            end

          params =
            build_review_params(
              socket.assigns.mode,
              socket.assigns.category,
              socket.assigns.selected_level,
              card_value,
              false,
              completed,
              total,
              ratings,
              requeued_ids,
              ordered_queue_ids,
              socket.assigns.seed
            )

          {:noreply,
           socket
           |> assign(:queue, queue)
           |> assign(:completed, completed)
           |> assign(:reviewed_count, reviewed_count)
           |> assign(:remaining, length(queue))
           |> assign(:ratings, ratings)
           |> assign(:requeued_ids, requeued_ids)
           |> assign(:revealed?, false)
           |> assign(:finished?, finished?)
           |> assign_current()
           |> push_patch(to: review_path(params))}

        {:error, _changeset} ->
          {:noreply,
           put_flash(socket, :error, gettext("Could not save your review. Please try again."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("rate", _params, socket), do: {:noreply, socket}

  defp set_category(category, socket) do
    socket = assign(socket, :mobile_category_open?, false)
    user = socket.assigns.current_user

    canonical =
      normalize_category(
        category,
        socket.assigns.categories,
        Vocabulary.has_uncategorized_words?(user.id)
      )

    if canonical == socket.assigns.category do
      {:noreply, socket}
    else
      start_fresh_session(socket, canonical, socket.assigns.selected_level)
    end
  end

  defp start_fresh_session(socket, category, level) do
    user = socket.assigns.current_user
    scope = category_scope(category)
    now = DateTime.utc_now()
    seed = random_seed()

    due =
      Vocabulary.due_words(
        user.id,
        limit: @session_limit,
        category: scope,
        hsk_level: level,
        now: now,
        language: socket.assigns.language_code || "zh"
      )

    shuffled = shuffle_entries(due, seed)

    card_id =
      case shuffled do
        [first | _] -> first.dictionary_entry_id
        [] -> nil
      end

    params =
      build_review_params(
        socket.assigns.mode,
        category,
        level,
        card_id,
        false,
        0,
        length(shuffled),
        empty_ratings(),
        [],
        [],
        seed
      )

    {:noreply, push_patch(socket, to: review_path(params))}
  end

  defp entry_matches?(value, entry_id) when is_integer(entry_id) do
    value == entry_id or value == Integer.to_string(entry_id)
  end

  defp entry_matches?(_value, _entry_id), do: false

  defp resolve_session_queue(
         due,
         seed,
         requeued_entries,
         effective_requeued_ids,
         order_ids,
         completed,
         user_id,
         scope,
         level,
         language_code
       ) do
    if effective_requeued_ids != [] and order_ids != [] do
      ordered_entries = load_entries(user_id, order_ids, scope, level, language_code)
      ordered_ids = Enum.map(ordered_entries, & &1.dictionary_entry_id)

      if ordered_entries != [] and
           length(ordered_entries) <= session_capacity(completed, requeued_entries) and
           Enum.all?(effective_requeued_ids, &(&1 in ordered_ids)) do
        ordered_entries
      else
        build_session_queue(due, seed, requeued_entries, completed)
      end
    else
      build_session_queue(due, seed, requeued_entries, completed)
    end
  end

  defp session_capacity(completed, requeued_entries) do
    max(@session_limit - min(completed, @session_limit), length(requeued_entries))
  end

  defp build_session_queue(due, seed, requeued_entries, completed) do
    requeued_ids = Enum.map(requeued_entries, & &1.dictionary_entry_id)
    due = Enum.reject(due, &(&1.dictionary_entry_id in requeued_ids))

    remaining_capacity =
      max(session_capacity(completed, requeued_entries) - length(requeued_entries), 0)

    queue =
      due
      |> Enum.take(remaining_capacity)
      |> shuffle_entries(seed)

    Enum.reduce(requeued_entries, queue, fn entry, acc ->
      insert_requeued(acc, entry, requeue_gap(seed, entry.dictionary_entry_id))
    end)
  end

  defp shuffle_entries(entries, seed) do
    Enum.sort_by(entries, fn entry ->
      {:erlang.phash2({seed, entry.dictionary_entry_id}), entry.dictionary_entry_id}
    end)
  end

  defp parse_seed(value) do
    case parse_non_negative_int(value) do
      seed when is_integer(seed) and seed > 0 -> seed
      _ -> nil
    end
  end

  defp random_seed, do: :rand.uniform(2_147_483_647)

  defp insert_requeued(rest, card, gap) do
    List.insert_at(rest, min(gap, length(rest)), card)
  end

  defp requeue_gap(seed, entry_id) do
    span = @again_requeue_max_gap - @again_requeue_min_gap + 1
    @again_requeue_min_gap + rem(:erlang.phash2({seed, entry_id}), span)
  end

  defp load_entries(_user_id, [], _scope, _level, _language_code), do: []

  defp load_entries(user_id, entry_ids, scope, level, language_code) do
    entry_ids
    |> Enum.map(&Vocabulary.get_user_progress(user_id, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(&in_category_scope?(&1, scope))
    |> Enum.filter(&in_hsk_scope?(&1, level))
    |> Enum.filter(&in_language_scope?(&1, language_code))
  end

  defp in_language_scope?(_progress, language) when language in [nil, :all], do: true

  defp in_language_scope?(%{dictionary_entry: %{language_code: code}}, language),
    do: code == language

  defp in_language_scope?(_progress, _language), do: false

  defp in_category_scope?(_progress, :all), do: true
  defp in_category_scope?(%{category_id: nil}, :uncategorized), do: true
  defp in_category_scope?(%{category_id: _id}, :uncategorized), do: false

  defp in_category_scope?(%{category_id: category_id}, scope) when is_integer(scope) do
    category_id == scope
  end

  defp in_category_scope?(_progress, _scope), do: false

  defp in_hsk_scope?(_progress, nil), do: true

  defp in_hsk_scope?(%{dictionary_entry: %{hsk_level: hsk_level}}, level)
       when is_integer(level) do
    hsk_level == level
  end

  defp in_hsk_scope?(_progress, _level), do: false

  defp parse_id_list(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&parse_non_negative_int/1)
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> Enum.uniq()
  end

  defp parse_id_list(value) when is_list(value) do
    value
    |> Enum.map(&parse_non_negative_int/1)
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> Enum.uniq()
  end

  defp parse_id_list(_value), do: []

  defp resolve_queue(_due, :done, _completed), do: {[], false, true}

  defp resolve_queue(due, {:id, entry_id}, completed) do
    case Enum.find_index(due, &(&1.dictionary_entry_id == entry_id)) do
      nil when due == [] and completed > 0 ->
        {[], false, true}

      nil ->
        {due, false, false}

      index ->
        {Enum.drop(due, index), true, false}
    end
  end

  defp resolve_queue(due, nil, _completed), do: {due, false, false}

  defp normalize_category(value, categories, has_uncategorized?) do
    trimmed = value |> to_string() |> String.trim()

    cond do
      trimmed in ["", "all"] ->
        "all"

      trimmed == "uncategorized" ->
        if has_uncategorized?, do: "uncategorized", else: "all"

      true ->
        case Integer.parse(trimmed) do
          {id, ""} ->
            if Enum.any?(categories, &(&1.id == id)), do: to_string(id), else: "all"

          _ ->
            "all"
        end
    end
  end

  defp normalize_level(value) when is_integer(value) and value >= 1 and value <= 9, do: value

  defp normalize_level(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {level, ""} when level >= 1 and level <= 9 -> level
      _ -> nil
    end
  end

  defp normalize_level(_value), do: nil

  defp level_options(level_counts, selected_level) do
    levels =
      level_counts.levels
      |> Map.keys()
      |> Enum.filter(&(is_integer(&1) and &1 >= 1 and &1 <= 9))

    levels = if selected_level, do: Enum.uniq(levels ++ [selected_level]), else: levels
    Enum.sort(levels)
  end

  defp category_scope("all"), do: :all
  defp category_scope("uncategorized"), do: :uncategorized

  defp category_scope(category) when is_binary(category) do
    case Integer.parse(category) do
      {id, ""} -> id
      _ -> :all
    end
  end

  defp category_label("all", _category), do: nil
  defp category_label("uncategorized", _category), do: gettext("Uncategorized")
  defp category_label(_category, %{name: name}), do: name
  defp category_label(_category, _selected), do: nil

  defp empty_state_title(category, category_label, level, language) do
    level_label = if is_integer(level), do: LanguageApp.Languages.level_label(language, level)

    cond do
      is_integer(level) and category != "all" and is_binary(category_label) ->
        gettext("No %{level} words due in %{category}",
          level: level_label,
          category: category_label
        )

      is_integer(level) ->
        gettext("No %{level} words due", level: level_label)

      category != "all" and is_binary(category_label) ->
        gettext("No words due in %{category}", category: category_label)

      true ->
        gettext("No words due")
    end
  end

  defp level_dot_class(1), do: "bg-sky-400"
  defp level_dot_class(2), do: "bg-emerald-400"
  defp level_dot_class(3), do: "bg-amber-400"
  defp level_dot_class(4), do: "bg-rose-400"
  defp level_dot_class(5), do: "bg-violet-400"
  defp level_dot_class(6), do: "bg-fuchsia-400"
  defp level_dot_class(7), do: "bg-teal-400"
  defp level_dot_class(8), do: "bg-indigo-400"
  defp level_dot_class(9), do: "bg-red-400"
  defp level_dot_class(_), do: "bg-primary"

  defp category_option_label(options, category) do
    case Enum.find(options, &(&1.id == category)) do
      %{label: label} -> label
      nil -> gettext("All categories")
    end
  end

  defp category_option_count(options, category) do
    case Enum.find(options, &(&1.id == category)) do
      %{count: count} -> count
      nil -> 0
    end
  end

  defp category_dropdown_option_class(true) do
    "flex min-h-10 w-full items-center justify-between gap-2 rounded-lg bg-primary/10 px-2.5 py-2 text-left text-xs font-semibold text-primary"
  end

  defp category_dropdown_option_class(false) do
    "flex min-h-10 w-full items-center justify-between gap-2 rounded-lg px-2.5 py-2 text-left text-xs font-medium text-base-content/75 transition-colors hover:bg-base-200 hover:text-base-content"
  end

  defp level_pill_class(true) do
    "inline-flex min-h-8 shrink-0 items-center gap-1 rounded-full bg-primary px-2.5 py-1 text-[0.68rem] font-semibold text-primary-content shadow-sm transition-all duration-200 sm:min-h-9 sm:gap-1.5 sm:px-3 sm:py-1.5 sm:text-xs"
  end

  defp level_pill_class(false) do
    "inline-flex min-h-8 shrink-0 items-center gap-1 rounded-full border border-base-300/70 bg-base-100/60 px-2.5 py-1 text-[0.68rem] font-medium text-base-content/70 transition-all duration-200 hover:border-primary/30 hover:bg-base-200/70 hover:text-base-content active:scale-95 sm:min-h-9 sm:gap-1.5 sm:px-3 sm:py-1.5 sm:text-xs"
  end

  defp category_options(categories, counts, has_uncategorized?) do
    all = [%{id: "all", label: gettext("All categories"), count: counts.all}]

    uncategorized =
      if has_uncategorized? do
        [%{id: "uncategorized", label: gettext("Uncategorized"), count: counts.uncategorized}]
      else
        []
      end

    categories =
      Enum.map(categories, fn category ->
        %{
          id: to_string(category.id),
          label: category.name,
          count: Map.get(counts.categories, category.id, 0)
        }
      end)

    all ++ uncategorized ++ categories
  end

  defp category_select_options(options) do
    Enum.map(options, fn option -> {"#{option.label} (#{option.count})", option.id} end)
  end

  defp parse_card_param("done"), do: :done

  defp parse_card_param(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {entry_id, ""} when entry_id > 0 -> {:id, entry_id}
      _ -> nil
    end
  end

  defp parse_card_param(_), do: nil

  defp card_param_value(_current, true), do: "done"
  defp card_param_value(nil, false), do: nil
  defp card_param_value(current, false), do: current.dictionary_entry_id

  defp empty_ratings, do: Map.new(@rating_keys, &{&1, 0})

  defp parse_rating_counts(params) do
    Map.new(@rating_keys, fn key ->
      {key, parse_non_negative_int(params[key]) || 0}
    end)
  end

  defp parse_non_negative_int(value) when is_integer(value) and value >= 0, do: value

  defp parse_non_negative_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed >= 0 -> parsed
      _ -> nil
    end
  end

  defp parse_non_negative_int(_value), do: nil

  defp truthy?(value) when value in [true, "true", "1", "on", 1], do: true
  defp truthy?(_value), do: false

  defp review_params(assigns, overrides) do
    mode = Keyword.get(overrides, :mode, assigns.mode)
    revealed? = Keyword.get(overrides, :revealed?, assigns.revealed?)
    completed = assigns.completed
    total = assigns.total
    ratings = Keyword.get(overrides, :ratings, assigns.ratings)
    requeued_ids = Keyword.get(overrides, :requeued_ids, assigns.requeued_ids)
    category = Keyword.get(overrides, :category, assigns.category)
    level = Keyword.get(overrides, :level, assigns.selected_level)
    seed = Keyword.get(overrides, :seed, assigns.seed)
    queue_ids = Enum.map(assigns.queue, & &1.dictionary_entry_id)
    ordered_queue_ids = if requeued_ids != [], do: queue_ids, else: []

    card_value =
      cond do
        assigns.finished? -> "done"
        assigns.current != nil -> assigns.current.dictionary_entry_id
        true -> nil
      end

    build_review_params(
      mode,
      category,
      level,
      card_value,
      revealed?,
      completed,
      total,
      ratings,
      requeued_ids,
      ordered_queue_ids,
      seed
    )
  end

  defp build_review_params(
         mode,
         category,
         level,
         card_value,
         revealed?,
         completed,
         total,
         ratings,
         requeued_ids,
         queue_ids,
         seed
       ) do
    params =
      %{
        "mode" => mode,
        "completed" => Integer.to_string(completed),
        "total" => Integer.to_string(total)
      }
      |> maybe_put("category", if(category not in ["all", nil], do: category))
      |> maybe_put("level", if(is_integer(level), do: Integer.to_string(level)))
      |> maybe_put("seed", seed && Integer.to_string(seed))
      |> maybe_put("card", card_value && to_string(card_value))
      |> maybe_put("revealed", if(revealed?, do: "true"))
      |> maybe_put(
        "requeue",
        if(requeued_ids != [], do: Enum.join(requeued_ids, ","))
      )
      |> maybe_put(
        "order",
        if(requeued_ids != [] and queue_ids != [], do: Enum.join(queue_ids, ","))
      )

    Enum.reduce(@rating_keys, params, fn key, acc ->
      count = Map.get(ratings, key, 0)
      maybe_put(acc, key, if(count > 0, do: Integer.to_string(count)))
    end)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp review_path(params), do: scoped_path("/vocab/review?" <> URI.encode_query(params))

  defp canonical_params_match?(params, expected) do
    normalized =
      params
      |> Map.take(@url_param_keys)
      |> Enum.reject(fn {key, value} ->
        value in [nil, ""] or (key in @rating_keys and value in ["0", 0])
      end)
      |> Map.new()

    normalized == expected
  end

  defp assign_current(socket) do
    current = List.first(socket.assigns.queue)
    entry = current && current.dictionary_entry

    socket
    |> assign(:current, current)
    |> assign(:current_entry, entry)
    |> assign(:current_audio, word_audio(entry))
    |> assign(:current_sentence_audio, sentence_audio(current))
  end

  defp word_audio(%{id: entry_id}) when is_integer(entry_id) do
    case Library.get_word_audio(entry_id) do
      %{audio_key: key, start_ms: start_ms, end_ms: end_ms} ->
        case resolve_audio_url(key) do
          nil -> nil
          url -> %{url: url, start_ms: start_ms, end_ms: end_ms}
        end

      _ ->
        nil
    end
  end

  defp word_audio(_entry), do: nil

  defp sentence_audio(%{reference_sentence_id: sentence_id}) when is_integer(sentence_id) do
    case Library.get_sentence_audio(sentence_id) do
      %{audio_key: key} = info ->
        case resolve_audio_url(key) do
          nil ->
            nil

          url ->
            %{
              url: url,
              start_ms: info.start_ms || 0,
              end_ms: info.end_ms || 0,
              text: info.zh_text,
              sentence_id: sentence_id
            }
        end

      _ ->
        nil
    end
  end

  defp sentence_audio(_current), do: nil

  defp resolve_audio_url(key) when is_binary(key) do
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

  defp resolve_audio_url(_key), do: nil

  defp normalize_mode(mode) when mode in @modes, do: mode
  defp normalize_mode(_mode), do: "read"

  defp progress_percent(_completed, total) when total <= 0, do: 0

  defp progress_percent(completed, total) do
    completed
    |> Kernel.*(100)
    |> div(total)
    |> min(100)
    |> max(0)
  end

  defp mode_options do
    [
      %{
        key: "read",
        label: gettext("Read"),
        icon: "hero-book-open",
        description: gettext("Show the Mandarin characters")
      },
      %{
        key: "listen",
        label: gettext("Listen"),
        icon: "hero-speaker-wave",
        description: gettext("Play the audio and hide the characters until reveal")
      },
      %{
        key: "both",
        label: gettext("Both"),
        icon: "hero-sparkles",
        description: gettext("Show the characters and play the audio")
      }
    ]
  end

  defp mode_button_class(true), do: "border-primary/50 bg-primary/15 text-primary shadow-sm"

  defp mode_button_class(false),
    do: "border-transparent text-base-content/65 hover:bg-base-200/70 hover:text-base-content"

  defp rating_options do
    [
      %{
        key: "again",
        label: gettext("Again"),
        class:
          "border-rose-500/30 bg-rose-500/10 text-rose-700 hover:bg-rose-500/20 dark:text-rose-300"
      },
      %{
        key: "hard",
        label: gettext("Hard"),
        class:
          "border-amber-500/30 bg-amber-500/10 text-amber-700 hover:bg-amber-500/20 dark:text-amber-300"
      },
      %{
        key: "good",
        label: gettext("Good"),
        class:
          "border-sky-500/30 bg-sky-500/10 text-sky-700 hover:bg-sky-500/20 dark:text-sky-300"
      },
      %{
        key: "easy",
        label: gettext("Easy"),
        class:
          "border-emerald-500/30 bg-emerald-500/10 text-emerald-700 hover:bg-emerald-500/20 dark:text-emerald-300"
      }
    ]
  end

  attr :category_form, :any, required: true
  attr :category_options, :list, required: true
  attr :category, :string, required: true
  attr :has_category_picker?, :boolean, required: true
  attr :levels, :list, required: true
  attr :selected_level, :any, required: true
  attr :level_counts, :map, required: true
  attr :language, :any, default: nil
  attr :id_prefix, :string, default: "flashcard-"
  attr :stacked?, :boolean, default: false
  attr :category_open?, :boolean, default: false

  defp flashcard_filter_fields(assigns) do
    ~H"""
    <div class={[
      "flex gap-2 sm:items-end sm:gap-3",
      if(@stacked?, do: "flex-col", else: "items-center")
    ]}>
      <%= if @has_category_picker? do %>
        <%= if @stacked? do %>
          <div id={"#{@id_prefix}category-picker"} class="relative w-full space-y-1.5">
            <p class="text-[0.68rem] font-semibold uppercase tracking-[0.14em] text-base-content/45">
              {gettext("Category")}
            </p>
            <button
              type="button"
              id={"#{@id_prefix}category-button"}
              phx-click="toggle_category_dropdown"
              aria-haspopup="listbox"
              aria-expanded={to_string(@category_open?)}
              class="flex min-h-11 w-full items-center justify-between gap-2 rounded-xl border border-base-300/70 bg-base-100 px-3 py-2 text-left text-sm font-semibold text-base-content transition-colors hover:border-primary/35 focus:border-primary focus:outline-none focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <span class="truncate">{category_option_label(@category_options, @category)}</span>
              <span class="flex shrink-0 items-center gap-1.5 text-base-content/45">
                <span class="text-xs font-medium tabular-nums">
                  {category_option_count(@category_options, @category)}
                </span>
                <.icon
                  name="hero-chevron-down"
                  class={["size-4 transition-transform", @category_open? && "rotate-180"]}
                />
              </span>
            </button>
            <div
              :if={@category_open?}
              id={"#{@id_prefix}category-menu"}
              role="listbox"
              aria-label={gettext("Review category")}
              class="absolute inset-x-0 top-full z-30 mt-1 max-h-[min(18rem,45vh)] overflow-y-auto rounded-xl border border-base-300/70 bg-base-100 p-1 shadow-2xl"
            >
              <button
                :for={option <- @category_options}
                type="button"
                id={"#{@id_prefix}category-option-#{option.id}"}
                role="option"
                phx-click="set_category"
                phx-value-category={option.id}
                aria-selected={to_string(@category == option.id)}
                class={category_dropdown_option_class(@category == option.id)}
              >
                <span class="flex min-w-0 items-center gap-2">
                  <.icon
                    :if={@category == option.id}
                    name="hero-check"
                    class="size-4 shrink-0 text-primary"
                  />
                  <span class="truncate">{option.label}</span>
                </span>
                <span class="shrink-0 text-xs font-medium tabular-nums text-base-content/45">
                  {option.count}
                </span>
              </button>
            </div>
          </div>
        <% else %>
          <.form
            for={@category_form}
            id={"#{@id_prefix}category-picker"}
            phx-change="set_category"
            class="w-[38%] max-w-[9rem] shrink-0 [&_.fieldset]:mb-0 sm:w-auto sm:max-w-xs"
          >
            <.input
              field={@category_form[:value]}
              type="select"
              id={"#{@id_prefix}category-select"}
              options={category_select_options(@category_options)}
              aria-label={gettext("Review category")}
              class="min-h-9 w-full rounded-xl border border-base-300/70 bg-base-200/40 px-2.5 py-1.5 text-xs font-semibold text-base-content focus:border-primary focus:outline-none sm:min-h-11 sm:px-3 sm:py-2 sm:text-sm"
            />
          </.form>
        <% end %>
      <% end %>

      <div
        :if={@levels != []}
        class={[
          "min-w-0 flex-1",
          if(@stacked?, do: "w-full space-y-1.5", else: "sm:space-y-1.5")
        ]}
      >
        <p class={[
          "text-[0.68rem] font-semibold uppercase tracking-[0.14em] text-base-content/45",
          if(@stacked?, do: "", else: "sr-only sm:not-sr-only sm:block")
        ]}>
          {gettext("Level")}
        </p>
        <nav
          id={"#{@id_prefix}level-filters"}
          aria-label={gettext("Filter by level")}
          class={[
            "flex gap-1 overflow-x-auto [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden sm:gap-1.5 sm:pb-0.5",
            @stacked? && "flex-wrap overflow-visible"
          ]}
        >
          <button
            type="button"
            id={"#{@id_prefix}level-all"}
            phx-click="set_level"
            phx-value-level="all"
            aria-pressed={to_string(@selected_level == nil)}
            class={level_pill_class(@selected_level == nil)}
          >
            {gettext("All")}
            <span class="tabular-nums opacity-70">{@level_counts.all}</span>
          </button>
          <button
            :for={level <- @levels}
            type="button"
            id={"#{@id_prefix}level-#{level}"}
            phx-click="set_level"
            phx-value-level={level}
            aria-pressed={to_string(@selected_level == level)}
            class={level_pill_class(@selected_level == level)}
          >
            <span class={["size-1.5 rounded-full", level_dot_class(level)]}></span>
            {LanguageApp.Languages.level_label(@language || "zh", level)}
            <span class="tabular-nums opacity-70">
              {Map.get(@level_counts.levels, level, 0)}
            </span>
          </button>
        </nav>
      </div>
    </div>
    """
  end

  attr :mode, :string, required: true
  attr :mode_options, :list, required: true
  attr :id_prefix, :string, default: "flashcard-"

  defp flashcard_mode_selector(assigns) do
    ~H"""
    <div
      id={"#{@id_prefix}mode"}
      role="group"
      aria-label={gettext("Card mode")}
      class="grid grid-cols-3 gap-1 rounded-2xl border border-base-300/60 bg-base-200/40 p-1"
    >
      <button
        :for={option <- @mode_options}
        id={"#{@id_prefix}mode-#{option.key}"}
        type="button"
        phx-click="set_mode"
        phx-value-mode={option.key}
        aria-pressed={to_string(@mode == option.key)}
        title={option.description}
        class={[
          "flex min-h-11 items-center justify-center gap-1.5 rounded-xl border px-2 py-2 text-xs font-semibold transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
          mode_button_class(@mode == option.key)
        ]}
      >
        <.icon name={option.icon} class="size-4" />
        {option.label}
      </button>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:vocab}
    >
      <div id="flashcards-page" class="space-y-5 py-2">
        <header class="flex items-start justify-between gap-3">
          <div class="space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Review")}
            </p>
            <div class="flex flex-wrap items-center gap-2">
              <h1 class="text-2xl font-semibold tracking-tight">{gettext("Flashcards")}</h1>
              <span
                :if={@category_label}
                id="flashcard-category-label"
                class="inline-flex items-center gap-1 rounded-full bg-violet-500/10 px-2.5 py-0.5 text-xs font-semibold text-violet-700 dark:text-violet-300"
              >
                <.icon name="hero-folder" class="size-3.5" />
                {@category_label}
              </span>
              <span
                :if={@selected_level}
                id="flashcard-level-label"
                class="inline-flex items-center gap-1 rounded-full bg-sky-500/10 px-2.5 py-0.5 text-xs font-semibold text-sky-700 dark:text-sky-300"
              >
                <.icon name="hero-academic-cap" class="size-3.5" /> {LanguageApp.Languages.level_label(
                  @language,
                  @selected_level
                )}
              </span>
            </div>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={
                @has_category_picker? or @levels != [] or
                  (@current != nil and not @finished?)
              }
              type="button"
              id="flashcard-mobile-settings-button"
              phx-click="open_settings"
              aria-label={gettext("Deck settings")}
              class="relative flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary sm:hidden"
            >
              <.icon name="hero-cog-6-tooth" class="size-5" />
              <span
                :if={@category != "all" or @selected_level != nil}
                class="absolute right-2 top-2 size-2 rounded-full bg-primary ring-2 ring-base-100"
              ></span>
            </button>
            <.link
              id="flashcards-back-link"
              navigate={language_path(@language, ~p"/vocab")}
              aria-label={gettext("Back to vocabulary")}
              class="flex size-11 shrink-0 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-arrow-left" class="size-5" />
            </.link>
          </div>
        </header>

        <section
          :if={@has_category_picker? or @levels != []}
          id="flashcard-filters"
          class="hidden space-y-3 rounded-3xl border border-base-300/60 bg-base-100/50 p-4 shadow-sm sm:block"
        >
          <div class="flex items-center justify-between gap-2">
            <div class="flex min-w-0 items-center gap-2">
              <span class="flex size-7 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary sm:size-9 sm:rounded-2xl">
                <.icon name="hero-adjustments-horizontal" class="size-3.5 sm:size-4" />
              </span>
              <div class="min-w-0">
                <p class="text-[0.62rem] font-semibold uppercase tracking-[0.16em] text-base-content/45 sm:text-[0.65rem] sm:tracking-[0.18em]">
                  {gettext("Deck filters")}
                </p>
                <p class="hidden truncate text-xs text-base-content/60 sm:block">
                  {gettext("Focus your review by category and level")}
                </p>
              </div>
            </div>
            <button
              :if={@category != "all" or @selected_level != nil}
              type="button"
              id="flashcard-filter-reset"
              phx-click="clear_flashcard_filters"
              class="inline-flex min-h-8 shrink-0 items-center gap-1 rounded-full border border-base-300/70 bg-base-200/50 px-2.5 py-1 text-[0.68rem] font-semibold text-base-content/65 transition-colors hover:bg-base-200 hover:text-base-content sm:min-h-9 sm:px-3 sm:py-1.5 sm:text-xs"
            >
              <.icon name="hero-x-mark" class="size-3" />
              {gettext("Reset")}
            </button>
          </div>

          <div class="flex items-center gap-2 sm:items-end sm:gap-3">
            <.flashcard_filter_fields
              category_form={@category_form}
              category_options={@category_options}
              category={@category}
              has_category_picker?={@has_category_picker?}
              levels={@levels}
              selected_level={@selected_level}
              level_counts={@level_counts}
              language={@language}
              id_prefix="flashcard-"
            />
          </div>
        </section>

        <%= cond do %>
          <% @finished? -> %>
            <div
              id="flashcard-summary"
              class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-6 text-center shadow-sm"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                <.icon name="hero-trophy" class="size-7" />
              </div>
              <h2 class="mt-4 text-xl font-semibold tracking-tight">
                {gettext("Review complete")}
              </h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("You reviewed")} {@total} {if @total == 1,
                  do: gettext("word"),
                  else: gettext("words")}.
              </p>

              <div class="mt-5 grid grid-cols-4 gap-2">
                <%= for rating <- @rating_options do %>
                  <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-2.5 text-center">
                    <p
                      id={"summary-#{rating.key}-count"}
                      class="text-lg font-semibold tabular-nums"
                    >
                      {@ratings[rating.key]}
                    </p>
                    <p class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/55">
                      {rating.label}
                    </p>
                  </div>
                <% end %>
              </div>

              <div class="mt-6 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <.link
                  id="flashcards-summary-back-link"
                  navigate={language_path(@language, ~p"/vocab")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
                <.link
                  navigate={language_path(@language, ~p"/")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-book-open" class="size-4" />
                  {gettext("Read a story")}
                </.link>
              </div>
            </div>
          <% is_nil(@current) -> %>
            <div
              id="flashcard-empty"
              class="rounded-3xl border border-dashed border-base-300 bg-base-200/40 p-8 text-center"
            >
              <div class="mx-auto flex size-14 items-center justify-center rounded-2xl bg-emerald-500/10 text-emerald-600 dark:text-emerald-300">
                <.icon name="hero-check-circle" class="size-7" />
              </div>
              <h2 class="mt-4 text-lg font-semibold">
                {empty_state_title(@category, @category_label, @selected_level, @language)}
              </h2>
              <p class="mt-1 text-sm text-base-content/65">
                {gettext("You're all caught up. Save new words while reading or come back later.")}
              </p>
              <div class="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-center">
                <.link
                  :if={@category != "all"}
                  id="review-all-categories"
                  navigate={language_path(@language, ~p"/vocab/review")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Review all categories")}
                </.link>
                <.link
                  id="flashcards-empty-back-link"
                  navigate={language_path(@language, ~p"/vocab")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-rectangle-stack" class="size-4" />
                  {gettext("Back to vocabulary")}
                </.link>
                <.link
                  navigate={language_path(@language, ~p"/")}
                  class="inline-flex min-h-11 items-center justify-center gap-2 rounded-2xl border border-base-300 bg-base-100/50 px-5 py-2.5 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                >
                  <.icon name="hero-book-open" class="size-4" />
                  {gettext("Read a story")}
                </.link>
              </div>
            </div>
          <% true -> %>
            <div class="hidden sm:block">
              <.flashcard_mode_selector
                mode={@mode}
                mode_options={@mode_options}
                id_prefix="flashcard-"
              />
            </div>

            <div
              id="flashcard-study"
              phx-hook=".FlashcardAudio"
              data-mode={@mode}
              data-card-key={"#{@current.dictionary_entry_id}-#{@reviewed_count}"}
              data-text={@current_entry.simplified}
              data-language={@current_entry.language_code || @language_code}
              data-audio-url={(@current_audio && @current_audio.url) || ""}
              data-audio-start-ms={(@current_audio && @current_audio.start_ms) || 0}
              data-audio-end-ms={(@current_audio && @current_audio.end_ms) || 0}
              data-sentence-audio-url={(@current_sentence_audio && @current_sentence_audio.url) || ""}
              data-sentence-audio-start-ms={
                (@current_sentence_audio && @current_sentence_audio.start_ms) || 0
              }
              data-sentence-audio-end-ms={
                (@current_sentence_audio && @current_sentence_audio.end_ms) || 0
              }
              class="space-y-4"
            >
              <audio id="flashcard-audio" preload="auto" class="hidden"></audio>

              <div class="space-y-1.5">
                <div class="flex items-center justify-between gap-3 text-xs font-medium text-base-content/60">
                  <span id="flashcard-progress">
                    {gettext("Reviewed")} {@reviewed_count} {gettext("of")} {@total}
                  </span>
                  <span id="flashcard-remaining">
                    {@remaining} {gettext("remaining")}
                  </span>
                </div>
                <div
                  class="h-1.5 overflow-hidden rounded-full bg-base-300/60"
                  role="progressbar"
                  aria-valuemin="0"
                  aria-valuemax={@total}
                  aria-valuenow={@reviewed_count}
                >
                  <div
                    class="h-full rounded-full bg-primary transition-all duration-300"
                    style={"width: #{progress_percent(@reviewed_count, @total)}%"}
                  >
                  </div>
                </div>
              </div>

              <div
                id="flashcard"
                class="overflow-hidden rounded-3xl border border-base-300/70 bg-gradient-to-br from-base-200/90 via-base-200/70 to-base-100/60 p-5 shadow-sm sm:p-6"
              >
                <div class="flex items-center justify-between gap-2">
                  <div class="flex flex-wrap items-center gap-2">
                    <.hsk_badge
                      level={@current_entry.hsk_level}
                      language={@current_entry.language_code}
                    />
                    <.status_badge status={@current.status} />
                  </div>
                  <span class="text-xs font-medium tabular-nums text-base-content/45">
                    {gettext("Card")} {min(@reviewed_count + 1, max(@total, 1))}
                  </span>
                </div>

                <div class="flex min-h-48 flex-col items-center justify-center py-8 text-center">
                  <%= if @mode != "listen" or @revealed? do %>
                    <p
                      id="flashcard-hanzi"
                      class="font-cjk text-6xl font-semibold leading-none tracking-tight sm:text-7xl"
                    >
                      {@current_entry.simplified}
                    </p>
                  <% end %>

                  <%= if @mode in ["listen", "both"] do %>
                    <button
                      id="flashcard-play-audio"
                      type="button"
                      aria-label={gettext("Play word audio")}
                      class={[
                        "flex items-center justify-center rounded-full border border-primary/35 bg-primary/10 text-primary shadow-sm transition-all duration-150 hover:bg-primary/20 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                        if(@mode == "listen" and not @revealed?,
                          do: "size-20",
                          else: "mt-4 size-12"
                        )
                      ]}
                    >
                      <.icon
                        name="hero-speaker-wave"
                        class={if(@mode == "listen" and not @revealed?, do: "size-9", else: "size-6")}
                      />
                    </button>
                    <p
                      :if={@mode == "listen" and not @revealed?}
                      class="mt-4 text-sm text-base-content/50"
                    >
                      {gettext("Listen and recall the meaning")}
                    </p>
                  <% end %>

                  <%= if @revealed? do %>
                    <p id="flashcard-pinyin" class="mt-5 text-lg font-medium text-primary">
                      {@current_entry.pinyin}
                    </p>
                    <p class="mt-2 max-w-md text-base leading-relaxed text-base-content/80">
                      {format_definitions(@current_entry.definitions, 3)}
                    </p>
                  <% else %>
                    <p class="mt-6 text-sm text-base-content/50">
                      {gettext("Show the answer to check yourself")}
                    </p>
                  <% end %>
                </div>

                <div
                  :if={@current_sentence_audio}
                  id="flashcard-sentence"
                  class="mb-4 flex items-start justify-between gap-3 rounded-2xl border border-base-300/60 bg-base-100/40 px-3 py-2.5"
                >
                  <div class="min-w-0 flex-1 space-y-0.5">
                    <p class="text-[0.65rem] font-semibold uppercase tracking-[0.14em] text-base-content/50">
                      {gettext("From the story")}
                    </p>
                    <p
                      :if={@revealed?}
                      id="flashcard-sentence-text"
                      class="whitespace-normal break-words font-cjk text-sm leading-relaxed text-base-content/80"
                    >
                      {@current_sentence_audio.text}
                    </p>
                  </div>
                  <button
                    id="flashcard-play-sentence"
                    type="button"
                    aria-label={gettext("Play the sentence where you heard this word")}
                    class="inline-flex min-h-10 shrink-0 items-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-3.5 py-2 text-xs font-semibold text-primary transition-all duration-150 hover:bg-primary/20 active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <.icon name="hero-speaker-wave" class="size-4" />
                    {gettext("Sentence")}
                  </button>
                </div>

                <%= if @revealed? do %>
                  <div id="flashcard-ratings" class="grid grid-cols-2 gap-2 sm:grid-cols-4">
                    <button
                      :for={rating <- @rating_options}
                      id={"rate-#{rating.key}"}
                      type="button"
                      phx-click="rate"
                      phx-value-rating={rating.key}
                      phx-value-entry-id={@current.dictionary_entry_id}
                      class={[
                        "flex min-h-14 flex-col items-center justify-center gap-0.5 rounded-2xl border px-3 py-2 transition-all duration-150 active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary",
                        rating.class
                      ]}
                    >
                      <span class="text-sm font-semibold">{rating.label}</span>
                      <span class="text-[0.68rem] font-normal tabular-nums opacity-80">
                        {rating_interval_label(@current, rating.key)}
                      </span>
                    </button>
                  </div>
                <% else %>
                  <button
                    id="show-answer-button"
                    type="button"
                    phx-click="reveal"
                    class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl border border-dashed border-primary/40 bg-primary/5 px-4 py-3 text-sm font-semibold text-primary transition-colors duration-150 hover:bg-primary/10 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    <.icon name="hero-eye" class="size-5" />
                    {gettext("Show answer")}
                  </button>
                <% end %>
              </div>

              <p class="text-center text-xs text-base-content/45">
                {gettext("Rate honestly — cards you rate Again come back later in this session.")}
              </p>
            </div>

            <script :type={Phoenix.LiveView.ColocatedHook} name=".FlashcardAudio">
              export default {
                mounted() {
                  this.audio = this.el.querySelector("#flashcard-audio");
                  this.lastCardKey = null;
                  this.lastMode = null;
                  this.currentUrl = "";
                  this.segmentStart = 0;
                  this.segmentEnd = null;
                  this.raf = null;
                  this.pendingLoaded = null;

                  this.onClick = (e) => {
                    if (!e.target || !e.target.closest) return;

                    const sentenceButton = e.target.closest("#flashcard-play-sentence");
                    if (sentenceButton) {
                      e.preventDefault();
                      e.stopPropagation();
                      this.playSentence();
                      return;
                    }

                    const button = e.target.closest("#flashcard-play-audio");
                    if (!button) return;
                    e.preventDefault();
                    e.stopPropagation();
                    this.playWord(true);
                  };

                  this.onTimeUpdate = () => {
                    if (!this.audio || this.audio.paused || this.segmentEnd === null) return;
                    if (this.audio.currentTime >= this.segmentEnd - 0.01) {
                      this.audio.pause();
                      this.cancelSegmentWatch();
                    }
                  };
                  this.onEnded = () => this.cancelSegmentWatch();

                  this.el.addEventListener("click", this.onClick);

                  if (this.audio) {
                    this.audio.addEventListener("timeupdate", this.onTimeUpdate);
                    this.audio.addEventListener("ended", this.onEnded);
                  }

                  this.sync(true);
                },

                updated() {
                  this.sync(false);
                },

                destroyed() {
                  this.el.removeEventListener("click", this.onClick);
                  if (this.audio) {
                    this.audio.removeEventListener("timeupdate", this.onTimeUpdate);
                    this.audio.removeEventListener("ended", this.onEnded);
                  }
                  this.stopAudio();
                  this.stopSpeech();
                },

                sync(initial) {
                  const mode = this.el.dataset.mode || "read";
                  const cardKey = this.el.dataset.cardKey || "";
                  const wantsAudio = mode === "listen" || mode === "both";
                  const changedCard = cardKey !== this.lastCardKey;
                  const modeChanged = mode !== this.lastMode;

                  if (!wantsAudio) {
                    this.stopAudio();
                    this.stopSpeech();
                  } else if (initial || changedCard || (modeChanged && wantsAudio)) {
                    this.playWord(false);
                  } else if (changedCard) {
                    this.stopAudio();
                  }

                  this.lastCardKey = cardKey;
                  this.lastMode = mode;
                },

                playWord(manual) {
                  const mode = this.el.dataset.mode || "read";
                  if (!manual && mode !== "listen" && mode !== "both") return;

                  const url = this.el.dataset.audioUrl || "";
                  const text = this.el.dataset.text || "";
                  const startMs = parseInt(this.el.dataset.audioStartMs || "0", 10) || 0;
                  const endMs = parseInt(this.el.dataset.audioEndMs || "0", 10) || 0;

                  this.playAudio(url, startMs, endMs, text, manual);
                },

                playSentence() {
                  const url = this.el.dataset.sentenceAudioUrl || "";
                  if (!url) return;

                  const startMs = parseInt(this.el.dataset.sentenceAudioStartMs || "0", 10) || 0;
                  const endMs = parseInt(this.el.dataset.sentenceAudioEndMs || "0", 10) || 0;

                  this.playAudio(url, startMs, endMs, "", true);
                },

                playAudio(url, startMs, endMs, text, manual) {
                  this.stopAudio();
                  this.stopSpeech();

                  if (url && this.audio) {
                    let needsLoad = false;
                    if (this.currentUrl !== url) {
                      this.currentUrl = url;
                      this.audio.src = url;
                      needsLoad = true;
                    }

                    this.segmentStart = startMs / 1000;
                    this.segmentEnd = endMs > startMs ? endMs / 1000 : null;

                    const begin = () => {
                      this.pendingLoaded = null;
                      try {
                        this.audio.currentTime = this.segmentStart;
                      } catch (_e) {}

                      const promise = this.audio.play();
                      if (promise && promise.then) {
                        promise.then(() => this.startSegmentWatch()).catch(() => {
                          if (manual) this.speak(text);
                        });
                      } else {
                        this.startSegmentWatch();
                      }
                    };

                    if (!needsLoad && this.audio.readyState >= 1) {
                      begin();
                    } else {
                      this.pendingLoaded = begin;
                      this.audio.addEventListener("loadedmetadata", begin, {once: true});
                      try {
                        this.audio.load();
                      } catch (_e) {}
                    }
                  } else {
                    this.speak(text);
                  }
                },

                startSegmentWatch() {
                  this.cancelSegmentWatch();
                  if (this.segmentEnd === null || !this.audio) return;

                  const tick = () => {
                    if (!this.audio || this.audio.paused) return;
                    if (this.audio.currentTime >= this.segmentEnd - 0.01) {
                      this.audio.pause();
                      return;
                    }
                    this.raf = window.requestAnimationFrame(tick);
                  };

                  this.raf = window.requestAnimationFrame(tick);
                },

                cancelSegmentWatch() {
                  if (this.raf) {
                    window.cancelAnimationFrame(this.raf);
                    this.raf = null;
                  }
                },

                stopAudio() {
                  this.cancelSegmentWatch();
                  if (!this.audio) return;
                  if (this.pendingLoaded) {
                    this.audio.removeEventListener("loadedmetadata", this.pendingLoaded);
                    this.pendingLoaded = null;
                  }
                  try {
                    this.audio.pause();
                  } catch (_e) {}
                },

                speak(text) {
                  if (!text || !("speechSynthesis" in window)) return;
                  try {
                    window.speechSynthesis.cancel();
                    const utterance = new SpeechSynthesisUtterance(text);
                    const language = (this.el.dataset.language || "zh").toLowerCase();
                    const isRussian = language.startsWith("ru");
                    utterance.lang = isRussian ? "ru-RU" : "zh-CN";
                    utterance.rate = 0.9;
                    const voices = window.speechSynthesis.getVoices ? window.speechSynthesis.getVoices() : [];
                    const prefix = isRussian ? "ru" : "zh";
                    const voice = voices.find((v) => (v.lang || "").toLowerCase().startsWith(prefix));
                    if (voice) utterance.voice = voice;
                    window.speechSynthesis.speak(utterance);
                  } catch (_e) {}
                },

                stopSpeech() {
                  if ("speechSynthesis" in window) {
                    try {
                      window.speechSynthesis.cancel();
                    } catch (_e) {}
                  }
                }
              };
            </script>
        <% end %>

        <div
          :if={@show_settings?}
          id="flashcard-settings-overlay"
          phx-window-keydown="close_settings"
          phx-key="Escape"
          class="fixed inset-0 z-50 sm:hidden"
        >
          <button
            type="button"
            id="flashcard-settings-backdrop"
            phx-click="close_settings"
            aria-label={gettext("Close deck settings")}
            class="absolute inset-0 h-full w-full bg-black/55 backdrop-blur-[2px]"
          ></button>
          <div
            id="flashcard-settings-modal"
            role="dialog"
            aria-modal="true"
            aria-labelledby="flashcard-settings-title"
            class="absolute inset-x-0 bottom-0 max-h-[86vh] overflow-y-auto rounded-t-3xl border-t border-base-300 bg-base-100 px-4 pt-3 pb-[max(1rem,env(safe-area-inset-bottom))] shadow-2xl"
          >
            <div class="mx-auto mb-3 h-1 w-10 rounded-full bg-base-300"></div>
            <div class="flex items-center justify-between gap-3">
              <div class="flex min-w-0 items-center gap-2">
                <span class="flex size-9 shrink-0 items-center justify-center rounded-2xl bg-primary/10 text-primary">
                  <.icon name="hero-cog-6-tooth" class="size-5" />
                </span>
                <h2
                  id="flashcard-settings-title"
                  class="truncate text-base font-semibold tracking-tight"
                >
                  {gettext("Deck settings")}
                </h2>
              </div>
              <div class="flex shrink-0 items-center gap-1.5">
                <button
                  :if={@category != "all" or @selected_level != nil}
                  type="button"
                  id="flashcard-mobile-filter-reset"
                  phx-click="clear_flashcard_filters"
                  class="inline-flex min-h-9 items-center gap-1 rounded-full border border-base-300/70 bg-base-200/50 px-3 py-1.5 text-xs font-semibold text-base-content/65 transition-colors hover:bg-base-200 hover:text-base-content"
                >
                  <.icon name="hero-arrow-path" class="size-3.5" />
                  {gettext("Reset")}
                </button>
                <button
                  type="button"
                  id="flashcard-settings-close"
                  phx-click="close_settings"
                  aria-label={gettext("Close deck settings")}
                  class="flex size-9 items-center justify-center rounded-full border border-base-300/70 bg-base-200/50 text-base-content/65 transition-colors hover:bg-base-200 hover:text-base-content"
                >
                  <.icon name="hero-x-mark" class="size-4" />
                </button>
              </div>
            </div>

            <div class="mt-4 space-y-4">
              <section
                :if={@has_category_picker? or @levels != []}
                class="space-y-2 rounded-2xl border border-base-300/60 bg-base-200/30 p-3"
              >
                <p class="text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                  {gettext("Focus")}
                </p>
                <.flashcard_filter_fields
                  category_form={@category_form}
                  category_options={@category_options}
                  category={@category}
                  has_category_picker?={@has_category_picker?}
                  levels={@levels}
                  selected_level={@selected_level}
                  level_counts={@level_counts}
                  language={@language}
                  id_prefix="flashcard-mobile-"
                  stacked?={true}
                  category_open?={@mobile_category_open?}
                />
              </section>

              <section
                :if={@current != nil and not @finished?}
                class="space-y-2 rounded-2xl border border-base-300/60 bg-base-200/30 p-3"
              >
                <p class="text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                  {gettext("Card mode")}
                </p>
                <.flashcard_mode_selector
                  mode={@mode}
                  mode_options={@mode_options}
                  id_prefix="flashcard-mobile-"
                />
              </section>

              <button
                type="button"
                id="flashcard-settings-done"
                phx-click="close_settings"
                class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-105 active:scale-[0.99]"
              >
                <.icon name="hero-check" class="size-4" />
                {gettext("Done")}
              </button>
            </div>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
