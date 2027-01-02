defmodule LanguageAppWeb.VocabLive do
  @moduledoc """
  Vocabulary (`/vocab`), requires authentication.

  Shows due-word stats and a review call-to-action, then the signed-in user's
  saved words with status filters, multi-tag filters (ANY / ALL / untagged),
  search, and per-word tag management. All filter and editor state is driven
  through URL query params and restored in `handle_params/3` so reloading or
  reconnecting restores the same screen. The word list is rendered with a
  LiveView stream (reset on filter/search/tag changes) and each card can mark a
  word as known or needs practice via `LanguageApp.Vocabulary.mark_word/3`.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.VocabComponents

  alias LanguageApp.Content.WordAudio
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
      |> assign(:tags, [])
      |> assign(:selected_tags, [])
      |> assign(:selected_tag_ids, [])
      |> assign(:untagged?, false)
      |> assign(:tag_match, "any")
      |> assign(:route_prefix, "")
      |> assign(:edit_tags_entry_id, nil)
      |> assign(:import_open?, false)
      |> assign(:import_form, import_form(%{}))
      |> assign(:import_selected_tag_ids, [])
      |> assign(:word_counts_by_tag, %{})
      |> assign(:untagged_count, 0)
      |> assign(:page, 1)
      |> assign(:total_pages, 0)
      |> assign(:pending_definitions_count, 0)
      |> assign(:pending_definition_entry_ids, MapSet.new())
      |> assign(:pending_audio_entry_ids, MapSet.new())

    if connected?(socket) do
      _ = WordLookup.subscribe()
      _ = WordLookup.subscribe_lookup_status()
      _ = WordAudio.subscribe()
      _ = WordLookup.enqueue_for_user(socket.assigns.current_user.id)
    end

    {:ok, socket}
  end

  def handle_params(params, uri, socket) do
    user = socket.assigns.current_user
    prefix = route_prefix(URI.parse(uri).path || "/")

    owned_tags = Vocabulary.list_tags(user.id)

    filter = normalize_filter(Map.get(params, "filter"))
    query = normalize_query(Map.get(params, "q"))
    {tag_ids, untagged?} = parse_tags_param(Map.get(params, "tags"), owned_tags)
    tag_match = normalize_tag_match(Map.get(params, "tag_match"))
    tag_match = if tag_ids == [] or untagged?, do: "any", else: tag_match
    import_open? = truthy?(Map.get(params, "import"))
    edit_tags_entry_id = parse_edit_tags(user.id, Map.get(params, "edit_tags"))
    page = parse_page(Map.get(params, "page"))

    socket =
      socket
      |> assign(:route_prefix, prefix)
      |> assign(:filter, filter)
      |> assign(:query, query)
      |> assign(:tags, owned_tags)
      |> assign(:selected_tag_ids, tag_ids)
      |> assign(:selected_tags, Enum.filter(owned_tags, &(&1.id in tag_ids)))
      |> assign(:untagged?, untagged?)
      |> assign(:tag_match, tag_match)
      |> assign(:import_open?, import_open?)
      |> assign(:edit_tags_entry_id, edit_tags_entry_id)
      |> load_vocab(page: page)

    # Canonicalize after loading so an out-of-range `page` (or a page that no
    # longer exists after filtering) is clamped and rewritten in the URL.
    canonical = vocab_canonical_params(socket)

    if canonical_params(params) == canonical or not connected?(socket) do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: vocab_canonical_path(socket), replace: true)}
    end
  end

  def handle_info({:word_definitions_updated, _entry_ids}, socket) do
    {:noreply, reload_vocab(socket)}
  end

  def handle_info({:word_lookup_finished, _entry_ids}, socket) do
    {:noreply, reload_vocab(socket)}
  end

  def handle_info({:word_audio_pending_changed, _entry_ids}, socket) do
    {:noreply, reload_vocab(socket)}
  end

  def handle_event("filter", %{"filter" => filter}, socket) when filter in @filters do
    {:noreply, push_vocab(socket, %{filter: filter, page: 1})}
  end

  def handle_event("filter", _params, socket), do: {:noreply, socket}

  def handle_event("search", %{"query" => query}, socket) when is_binary(query) do
    {:noreply, push_vocab(socket, %{query: String.slice(query, 0, 80), page: 1})}
  end

  def handle_event("search", _params, socket), do: {:noreply, socket}

  def handle_event("reset_filters", _params, socket) do
    {:noreply,
     push_vocab(socket, %{
       filter: "all",
       query: "",
       selected_tag_ids: [],
       untagged?: false,
       tag_match: "any",
       edit_tags_entry_id: nil,
       page: 1
     })}
  end

  def handle_event("toggle_tag_filter", %{"tag" => "all"}, socket) do
    {:noreply,
     push_vocab(socket, %{
       selected_tag_ids: [],
       untagged?: false,
       tag_match: "any",
       page: 1
     })}
  end

  def handle_event("toggle_tag_filter", %{"tag" => "untagged"}, socket) do
    {:noreply,
     push_vocab(socket, %{
       untagged?: not socket.assigns.untagged?,
       selected_tag_ids: [],
       tag_match: "any",
       page: 1
     })}
  end

  def handle_event("toggle_tag_filter", %{"tag" => tag_id}, socket) do
    case parse_id(tag_id) do
      nil ->
        {:noreply, socket}

      id ->
        selected =
          if id in socket.assigns.selected_tag_ids do
            List.delete(socket.assigns.selected_tag_ids, id)
          else
            Enum.sort(socket.assigns.selected_tag_ids ++ [id])
          end

        {:noreply, push_vocab(socket, %{selected_tag_ids: selected, untagged?: false, page: 1})}
    end
  end

  def handle_event("toggle_tag_filter", _params, socket), do: {:noreply, socket}

  def handle_event("set_tag_match", %{"tag_match" => match}, socket)
      when match in ["any", "all"] do
    {:noreply, push_vocab(socket, %{tag_match: match, page: 1})}
  end

  def handle_event("set_tag_match", _params, socket), do: {:noreply, socket}

  def handle_event("go_page", %{"page" => page}, socket) do
    {:noreply, push_vocab(socket, %{page: parse_page(page)})}
  end

  def handle_event("go_page", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_tag_editor", %{"entry-id" => entry_id}, socket) do
    case parse_id(entry_id) do
      nil ->
        {:noreply, socket}

      id ->
        next = if socket.assigns.edit_tags_entry_id == id, do: nil, else: id
        {:noreply, push_vocab(socket, %{edit_tags_entry_id: next})}
    end
  end

  def handle_event("toggle_tag_editor", _params, socket), do: {:noreply, socket}

  def handle_event(
        "toggle_word_tag",
        %{"entry-id" => entry_id, "tag-id" => tag_id},
        socket
      ) do
    user = socket.assigns.current_user

    with {entry_id, ""} <- Integer.parse(to_string(entry_id)),
         {tag_id, ""} <- Integer.parse(to_string(tag_id)) do
      case Vocabulary.toggle_word_tag(user.id, entry_id, tag_id) do
        {:ok, _progress} ->
          {:noreply, reload_vocab_for_entry(socket, entry_id)}

        {:error, :not_found} ->
          {:noreply, put_flash(socket, :error, gettext("That word is no longer available."))}

        {:error, :invalid_tag} ->
          {:noreply, put_flash(socket, :error, gettext("That tag is no longer available."))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_word_tag", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_tag_for_word",
        %{"entry_id" => entry_id, "tag" => %{"name" => name}},
        socket
      ) do
    user = socket.assigns.current_user
    name = name |> to_string() |> String.trim()

    with {entry_id, ""} <- Integer.parse(to_string(entry_id)),
         true <- name != "",
         {:ok, tag} <- Vocabulary.get_or_create_tag(user.id, name) do
      case Vocabulary.get_user_progress(user.id, entry_id) do
        nil ->
          {:noreply, put_flash(socket, :error, gettext("That word is no longer available."))}

        progress ->
          already_attached? = word_has_tag?(progress, tag.id)

          case Vocabulary.add_word_tag(user.id, entry_id, tag.id) do
            {:ok, _progress} ->
              message =
                if already_attached?,
                  do: gettext("Tag \"%{name}\" is already on this word.", name: tag.name),
                  else: gettext("Added tag \"%{name}\" to this word.", name: tag.name)

              {:noreply, socket |> reload_vocab_for_entry(entry_id) |> put_flash(:info, message)}

            {:error, _reason} ->
              {:noreply,
               put_flash(socket, :error, gettext("Could not add that tag. Please try again."))}
          end
      end
    else
      false ->
        {:noreply,
         put_flash(socket, :error, gettext("Enter a tag name between 1 and 40 characters."))}

      _ ->
        {:noreply,
         put_flash(socket, :error, gettext("Enter a tag name between 1 and 40 characters."))}
    end
  end

  def handle_event("create_tag_for_word", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_import", _params, socket) do
    {:noreply, push_vocab(socket, %{import_open?: not socket.assigns.import_open?})}
  end

  def handle_event("validate_import", %{"import" => params}, socket) when is_map(params) do
    {:noreply, put_import_form(socket, params)}
  end

  def handle_event("validate_import", _params, socket), do: {:noreply, socket}

  def handle_event("import_words", %{"import" => params}, socket) when is_map(params) do
    user = socket.assigns.current_user
    words = Map.get(params, "words", "")
    status = normalize_import_status(Map.get(params, "status"))
    tag_ids = normalize_tag_id_list(Map.get(params, "tag_ids"))
    new_tags = params |> Map.get("new_tags", "") |> to_string()
    add_to_existing = truthy_import_flag(Map.get(params, "add_to_existing"))

    opts = [
      tag_ids: tag_ids,
      tag_names: new_tags,
      status: status,
      add_to_existing: add_to_existing,
      language: socket.assigns.language_code
    ]

    case Vocabulary.import_words(user.id, words, opts) do
      {:ok, %{imported: imported, updated: updated} = report} ->
        _ = enqueue_missing_word_audio(report)

        socket =
          socket
          |> assign(:import_form, import_form(%{}))
          |> assign(:import_selected_tag_ids, [])

        socket =
          cond do
            imported > 0 or updated > 0 ->
              put_flash(socket, :info, import_success_message(report))

            report.duplicates != [] and report.invalid == [] ->
              put_flash(socket, :info, gettext("Those words are already in your vocabulary."))

            report.invalid != [] ->
              put_flash(socket, :error, import_copy(socket.assigns.language_code).invalid)

            true ->
              put_flash(socket, :error, gettext("No words were imported."))
          end

        {:noreply,
         push_vocab(socket, %{
           filter: "all",
           query: "",
           selected_tag_ids: [],
           untagged?: false,
           tag_match: "any",
           edit_tags_entry_id: nil,
           page: 1
         })}

      {:error, :empty} ->
        {:noreply,
         socket
         |> put_import_form(params)
         |> put_flash(:error, import_copy(socket.assigns.language_code).empty)}

      {:error, :too_many} ->
        {:noreply,
         socket
         |> put_import_form(params)
         |> put_flash(:error, gettext("Import at most 500 words at a time."))}

      {:error, :invalid_tag} ->
        {:noreply,
         socket
         |> put_import_form(params)
         |> put_flash(
           :error,
           gettext(
             "That tag is not available. Use owned tags or valid new names (1–40 characters)."
           )
         )}

      {:error, :invalid_status} ->
        {:noreply,
         socket
         |> put_import_form(params)
         |> put_flash(:error, gettext("Choose a valid status: Saved, Learning, or Known."))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_import_form(params)
         |> put_flash(:error, gettext("Could not import those words. Please try again."))}
    end
  end

  def handle_event("import_words", _params, socket), do: {:noreply, socket}

  def handle_event("mark_word", %{"entry-id" => entry_id, "status" => status}, socket)
      when status in ["known", "needs_practice", "learning"] do
    with {id, ""} <- Integer.parse(to_string(entry_id)),
         {:ok, _progress} <-
           Vocabulary.mark_word(socket.assigns.current_user.id, id, status) do
      {:noreply, reload_vocab(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("mark_word", _params, socket), do: {:noreply, socket}

  defp word_has_tag?(%{tags: tags}, tag_id) when is_list(tags) do
    Enum.any?(tags, &(&1.id == tag_id))
  end

  defp word_has_tag?(_progress, _tag_id), do: false

  defp push_vocab(socket, overrides) do
    assigns = socket.assigns

    params =
      build_params(%{
        filter: Map.get(overrides, :filter, assigns.filter),
        query: Map.get(overrides, :query, assigns.query),
        selected_tag_ids: Map.get(overrides, :selected_tag_ids, assigns.selected_tag_ids),
        untagged?: Map.get(overrides, :untagged?, assigns.untagged?),
        tag_match: Map.get(overrides, :tag_match, assigns.tag_match),
        import_open?: Map.get(overrides, :import_open?, assigns.import_open?),
        edit_tags_entry_id: Map.get(overrides, :edit_tags_entry_id, assigns.edit_tags_entry_id),
        page: Map.get(overrides, :page, assigns.page)
      })

    push_patch(socket,
      to: vocab_path(assigns.language_code, params, assigns.route_prefix)
    )
  end

  # Keeps the edited word visible (and its tag editor open) after a tag
  # mutation touches `updated_at`, which can move the word across pages.
  defp reload_vocab_for_entry(socket, entry_id) do
    if socket.assigns.edit_tags_entry_id == entry_id do
      tag_scope =
        if socket.assigns.untagged?, do: :untagged, else: socket.assigns.selected_tag_ids

      opts = [
        language: socket.assigns.language_code || "zh",
        status: if(socket.assigns.filter == "all", do: :all, else: socket.assigns.filter),
        query: socket.assigns.query,
        tags: tag_scope,
        tag_match: socket.assigns.tag_match,
        page_size: Vocabulary.default_saved_words_page_size()
      ]

      case Vocabulary.saved_word_page_for_entry(
             socket.assigns.current_user.id,
             entry_id,
             opts
           ) do
        nil -> reload_vocab(socket)
        page -> push_vocab(socket, %{page: page, edit_tags_entry_id: entry_id})
      end
    else
      reload_vocab(socket)
    end
  end

  defp reload_vocab(socket) do
    requested_page = socket.assigns[:page] || 1
    socket = load_vocab(socket, page: requested_page)

    if socket.assigns.page == requested_page do
      socket
    else
      push_patch(socket, to: vocab_canonical_path(socket), replace: true)
    end
  end

  defp vocab_canonical_params(socket) do
    build_params(%{
      filter: socket.assigns.filter,
      query: socket.assigns.query,
      selected_tag_ids: socket.assigns.selected_tag_ids,
      untagged?: socket.assigns.untagged?,
      tag_match: socket.assigns.tag_match,
      import_open?: socket.assigns.import_open?,
      edit_tags_entry_id: socket.assigns.edit_tags_entry_id,
      page: socket.assigns.page
    })
  end

  defp vocab_canonical_path(socket) do
    vocab_path(
      socket.assigns.language_code,
      vocab_canonical_params(socket),
      socket.assigns[:route_prefix] || ""
    )
  end

  defp load_vocab(socket, opts) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code || "zh"
    filter = socket.assigns.filter
    query = socket.assigns.query
    selected_tag_ids = socket.assigns.selected_tag_ids
    untagged? = socket.assigns.untagged?
    tag_match = socket.assigns.tag_match
    owned_tags = Vocabulary.list_tags(user.id)
    page = Keyword.get(opts, :page, socket.assigns[:page] || 1)

    stats = Vocabulary.saved_word_stats(user.id, language: language_code)
    counts = stats.counts

    tag_scope = if untagged?, do: :untagged, else: selected_tag_ids

    result =
      Vocabulary.list_saved_words_page(user.id,
        language: language_code,
        status: if(filter == "all", do: :all, else: filter),
        query: query,
        tags: tag_scope,
        tag_match: tag_match,
        page: page,
        page_size: Vocabulary.default_saved_words_page_size()
      )

    words = result.words
    page = result.page
    total_pages = result.total_pages

    due_count =
      Vocabulary.count_due_words(user.id,
        tags: tag_scope,
        tag_match: tag_match,
        language: language_code
      )

    missing_definition_words =
      Enum.filter(words, &WordLookup.missing_definition?(&1.dictionary_entry))

    pending_definition_entry_ids =
      missing_definition_words
      |> Enum.map(& &1.dictionary_entry_id)
      |> WordLookup.pending_entry_ids()

    pending_definition_entry_ids =
      if connected?(socket) do
        pending_definition_entry_ids
      else
        # The disconnected render runs before the connected mount enqueues
        # lookups for eligible words, so treat them as pending here instead of
        # flashing "Definition unavailable".
        eligible_ids =
          missing_definition_words
          |> Enum.filter(&WordLookup.lookup_eligible?(&1.dictionary_entry))
          |> MapSet.new(& &1.dictionary_entry_id)

        MapSet.union(pending_definition_entry_ids, eligible_ids)
      end

    pending_definitions_count =
      Enum.count(words, fn progress ->
        MapSet.member?(pending_definition_entry_ids, progress.dictionary_entry_id)
      end)

    pending_audio_entry_ids =
      words
      |> Enum.map(& &1.dictionary_entry_id)
      |> WordAudio.pending_entry_ids()

    assign(socket,
      filter: filter,
      query: query,
      tags: owned_tags,
      selected_tags: Enum.filter(owned_tags, &(&1.id in selected_tag_ids)),
      selected_tag_ids: selected_tag_ids,
      untagged?: untagged?,
      tag_match: tag_match,
      word_counts_by_tag: stats.tag_counts,
      untagged_count: stats.untagged_count,
      search_form: to_form(%{"query" => query}),
      due_count: due_count,
      review_path:
        review_path(
          selected_tag_ids,
          untagged?,
          tag_match,
          language_code,
          socket.assigns.route_prefix
        ),
      counts: counts,
      page: page,
      total_pages: total_pages,
      pending_definitions_count: pending_definitions_count,
      pending_definition_entry_ids: pending_definition_entry_ids,
      pending_audio_entry_ids: pending_audio_entry_ids,
      words_empty?: words == [],
      has_saved_words?: counts.all > 0
    )
    |> stream(:words, words, reset: true, dom_id: &word_dom_id/1)
  end

  defp build_params(state) do
    page = Map.get(state, :page, 1)

    %{}
    |> maybe_put("filter", if(state.filter != "all", do: state.filter))
    |> maybe_put("q", if(state.query != "", do: state.query))
    |> maybe_put("tags", tags_param_value(state.selected_tag_ids, state.untagged?))
    |> maybe_put(
      "tag_match",
      if(state.selected_tag_ids != [] and not state.untagged? and state.tag_match == "all",
        do: "all"
      )
    )
    |> maybe_put("import", if(state.import_open?, do: "1"))
    |> maybe_put(
      "edit_tags",
      if(is_integer(state.edit_tags_entry_id), do: Integer.to_string(state.edit_tags_entry_id))
    )
    |> maybe_put("page", if(is_integer(page) and page > 1, do: Integer.to_string(page)))
  end

  defp tags_param_value(_tag_ids, true), do: "untagged"

  defp tags_param_value([], _untagged?) do
    nil
  end

  defp tags_param_value(tag_ids, _untagged?) do
    tag_ids |> Enum.sort() |> Enum.join(",")
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp vocab_path(language_code, params, prefix) do
    path = route_language_path(prefix, language_code, ~p"/vocab")

    case URI.encode_query(params) do
      "" -> path
      query -> path <> "?" <> query
    end
  end

  defp canonical_params(params) do
    params
    |> Map.take(~w(filter q tags tag_match import edit_tags page))
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new()
  end

  defp normalize_filter(filter) when filter in @filters, do: filter
  defp normalize_filter(_filter), do: "all"

  defp normalize_query(nil), do: ""

  defp normalize_query(query) when is_binary(query) do
    String.slice(query, 0, 80)
  end

  defp normalize_query(_query), do: ""

  defp normalize_tag_match("all"), do: "all"
  defp normalize_tag_match(_value), do: "any"

  defp parse_tags_param(value, owned_tags) when is_binary(value) do
    trimmed = value |> String.trim()

    cond do
      trimmed in ["", "all"] ->
        {[], false}

      trimmed == "untagged" ->
        {[], true}

      true ->
        parts = String.split(trimmed, ~r/[,，]+/u, trim: true)

        if Enum.any?(parts, &(String.trim(&1) == "untagged")) do
          {[], true}
        else
          owned_ids = MapSet.new(owned_tags, & &1.id)

          ids =
            parts
            |> Enum.map(&parse_id/1)
            |> Enum.reject(&is_nil/1)
            |> Enum.filter(&MapSet.member?(owned_ids, &1))
            |> Enum.uniq()
            |> Enum.sort()

          {ids, false}
        end
    end
  end

  defp parse_tags_param(_value, _owned_tags), do: {[], false}

  defp parse_edit_tags(user_id, value) do
    case parse_id(value) do
      nil ->
        nil

      id ->
        if Vocabulary.get_user_progress(user_id, id), do: id, else: nil
    end
  end

  defp parse_page(value) do
    case parse_id(value) do
      nil -> 1
      page -> page
    end
  end

  defp parse_id(value) when is_integer(value) and value > 0, do: value

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp parse_id(_value), do: nil

  defp enqueue_missing_word_audio(%{imported_entry_ids: entry_ids}) do
    entry_ids
    |> Vocabulary.get_dictionary_entries()
    |> Enum.filter(&(not present_string?(&1.audio_url)))
    |> Enum.each(fn entry -> GenerateWordAudioWorker.enqueue(entry.id) end)
  end

  defp enqueue_missing_word_audio(_report), do: :ok

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""

  defp import_form(params) do
    defaults = %{
      "words" => "",
      "status" => "learning",
      "new_tags" => "",
      "add_to_existing" => false,
      "tag_ids" => []
    }

    values =
      params
      |> Map.take(["words", "status", "new_tags", "add_to_existing", "tag_ids"])
      |> Map.put("tag_ids", normalize_tag_id_list(Map.get(params, "tag_ids")))

    values =
      defaults
      |> Map.merge(values)
      |> Map.update!("add_to_existing", &truthy_import_flag/1)

    to_form(values, as: :import)
  end

  defp put_import_form(socket, params) do
    assign(socket,
      import_form: import_form(params),
      import_selected_tag_ids: normalize_tag_id_list(Map.get(params, "tag_ids"))
    )
  end

  defp normalize_tag_id_list(nil), do: []

  defp normalize_tag_id_list(values) when is_map(values) do
    values |> Map.values() |> normalize_tag_id_list()
  end

  defp normalize_tag_id_list(values) when is_list(values) do
    values
    |> Enum.map(&parse_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp normalize_tag_id_list(value) do
    case parse_id(value) do
      nil -> []
      id -> [id]
    end
  end

  defp truthy_import_flag(value) when value in [true, "true", "on", "1", 1], do: true
  defp truthy_import_flag(_value), do: false

  defp truthy?(value) when value in [true, "true", "1", "on", 1], do: true
  defp truthy?(_value), do: false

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

  defp import_success_message(report) do
    imported = report.imported
    updated = Map.get(report, :updated, 0)
    total = imported + updated
    word_label = if total == 1, do: "word", else: "words"
    tag_names = Enum.map(Map.get(report, :tags, []), & &1.name)
    tags_label = Enum.join(tag_names, ", ")

    message =
      cond do
        updated > 0 and imported == 0 and tags_label != "" ->
          gettext("Added tags to %{count} %{words}: %{tags}",
            count: updated,
            words: if(updated == 1, do: "word", else: "words"),
            tags: tags_label
          )

        updated > 0 and imported == 0 ->
          gettext("Updated %{count} %{words}", count: updated, words: word_label)

        tags_label != "" ->
          gettext("Imported %{count} %{words} with tags: %{tags}",
            count: total,
            words: word_label,
            tags: tags_label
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

  defp review_path(selected_tag_ids, untagged?, tag_match, language_code, prefix) do
    params =
      %{}
      |> maybe_put("tags", tags_param_value(selected_tag_ids, untagged?))
      |> maybe_put(
        "tag_match",
        if(selected_tag_ids != [] and not untagged? and tag_match == "all", do: "all")
      )

    path = route_language_path(prefix, language_code, ~p"/vocab/review")

    case URI.encode_query(params) do
      "" -> path
      query -> path <> "?" <> query
    end
  end

  defp word_dom_id(%{dictionary_entry_id: entry_id}), do: "vocab-word-#{entry_id}"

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
              id="vocab-manage-tags-link"
              navigate={route_language_path(@route_prefix, @language, ~p"/vocab/tags")}
              class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-base-300 bg-base-200/60 px-3.5 py-2 text-sm font-semibold text-base-content/80 transition-all duration-150 hover:border-primary/40 hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-tag" class="size-4" />
              {gettext("Tags")}
            </.link>
            <button
              id="vocab-import-toggle"
              type="button"
              phx-click="toggle_import"
              aria-expanded={to_string(@import_open?)}
              class="inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-primary/40 bg-primary/10 px-3.5 py-2 text-sm font-semibold text-primary transition-all duration-150 hover:bg-primary/20 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60"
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

            <.input
              field={@import_form[:status]}
              type="select"
              id="vocab-import-status"
              label={gettext("Status")}
              options={import_status_options()}
              class="w-full select bg-base-100/60"
            />

            <fieldset id="vocab-import-tags" class="space-y-2">
              <legend class="text-sm font-medium text-base-content/80">{gettext("Tags")}</legend>
              <input type="hidden" name="import[tag_ids][]" value="" />
              <p :if={@tags == []} class="text-xs text-base-content/55">
                {gettext("No tags yet — create one below or on the Tags page.")}
              </p>
              <div :if={@tags != []} class="flex flex-wrap gap-1.5">
                <label
                  :for={tag <- @tags}
                  id={"vocab-import-tag-label-#{tag.id}"}
                  class="cursor-pointer select-none"
                >
                  <input
                    type="checkbox"
                    id={"vocab-import-tag-#{tag.id}"}
                    name="import[tag_ids][]"
                    value={tag.id}
                    checked={tag.id in @import_selected_tag_ids}
                    class="peer sr-only"
                  />
                  <span class={[
                    "inline-flex min-h-9 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-semibold transition-all duration-150 peer-checked:border-transparent peer-checked:shadow-sm peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-primary",
                    if(tag.id in @import_selected_tag_ids,
                      do: tag_chip_class(tag),
                      else:
                        "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-violet-500/35"
                    )
                  ]}>
                    <.icon name="hero-tag" class="size-3" />
                    {tag.name}
                  </span>
                </label>
              </div>
            </fieldset>

            <.input
              field={@import_form[:new_tags]}
              type="text"
              id="vocab-import-new-tags"
              label={gettext("Or create new tags")}
              placeholder={gettext("e.g. Class 5, Food")}
              maxlength="200"
              autocomplete="off"
              class="w-full input bg-base-100/60"
            />
            <p class="text-xs text-base-content/55">
              {gettext("Separate multiple new tag names with commas (max 40 characters each).")}
            </p>

            <.input
              field={@import_form[:add_to_existing]}
              type="checkbox"
              id="vocab-import-add-existing"
              label={gettext("Add these tags to words already saved")}
              class="checkbox checkbox-sm"
            />

            <button
              id="vocab-import-submit"
              type="submit"
              class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-submit-loading:pointer-events-none phx-submit-loading:opacity-80"
            >
              <.icon
                name="hero-arrow-path"
                class="hidden size-5 motion-safe:animate-spin phx-submit-loading:inline-block"
              />
              <.icon name="hero-arrow-up-tray" class="size-5 phx-submit-loading:hidden" />
              <span id="vocab-import-submit-label" class="phx-submit-loading:hidden">
                {gettext("Import words")}
              </span>
              <span class="hidden phx-submit-loading:inline">{gettext("Importing…")}</span>
            </button>
            <p
              id="vocab-import-loading-note"
              role="status"
              aria-live="polite"
              class="hidden items-center justify-center gap-1.5 text-xs font-medium text-primary/80 phx-submit-loading:flex"
            >
              <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
              {gettext("Saving words and queueing definition lookups. Large lists can take a moment.")}
            </p>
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
          navigate={route_language_path(@route_prefix, @language, ~p"/vocab/tone-guess")}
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
          navigate={route_language_path(@route_prefix, @language, ~p"/vocab/listen")}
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
                  "inline-flex min-h-11 items-center gap-1.5 rounded-full border px-3.5 py-2 text-sm font-medium transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60",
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

          <section
            :if={@tags != []}
            id="vocab-tag-filters"
            class="space-y-2.5 rounded-2xl border border-base-300/60 bg-base-100/40 p-3.5"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="min-w-0">
                <p class="text-[0.68rem] font-semibold uppercase tracking-[0.14em] text-base-content/50">
                  {gettext("Filter by tags")}
                </p>
                <p class="text-xs text-base-content/55">
                  {gettext("Select one or more tags to combine them.")}
                </p>
              </div>
              <div
                :if={length(@selected_tag_ids) >= 2}
                id="vocab-tag-match-toggle"
                role="group"
                aria-label={gettext("Combine tags")}
                class="flex items-center gap-1 rounded-full border border-base-300/70 bg-base-200/50 p-0.5"
              >
                <button
                  id="vocab-tag-match-any"
                  type="button"
                  phx-click="set_tag_match"
                  phx-value-tag_match="any"
                  aria-pressed={to_string(@tag_match == "any")}
                  class={[
                    "min-h-8 rounded-full px-2.5 py-1 text-[0.68rem] font-semibold transition-colors",
                    if(@tag_match == "any",
                      do: "bg-primary text-primary-content shadow-sm",
                      else: "text-base-content/60 hover:text-base-content"
                    )
                  ]}
                >
                  {gettext("Any")}
                </button>
                <button
                  id="vocab-tag-match-all"
                  type="button"
                  phx-click="set_tag_match"
                  phx-value-tag_match="all"
                  aria-pressed={to_string(@tag_match == "all")}
                  class={[
                    "min-h-8 rounded-full px-2.5 py-1 text-[0.68rem] font-semibold transition-colors",
                    if(@tag_match == "all",
                      do: "bg-primary text-primary-content shadow-sm",
                      else: "text-base-content/60 hover:text-base-content"
                    )
                  ]}
                >
                  {gettext("All")}
                </button>
              </div>
            </div>

            <div class="flex flex-wrap gap-1.5">
              <button
                id="vocab-tag-filter-all"
                type="button"
                phx-click="toggle_tag_filter"
                phx-value-tag="all"
                aria-pressed={to_string(@selected_tag_ids == [] and not @untagged?)}
                class={[
                  "inline-flex min-h-9 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-semibold transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60",
                  if(@selected_tag_ids == [] and not @untagged?,
                    do: "border-primary/50 bg-primary/15 text-primary shadow-sm",
                    else:
                      "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-primary/30 hover:bg-base-200/70"
                  )
                ]}
              >
                {gettext("All")}
                <span class="rounded-full bg-base-300/50 px-1.5 py-0.5 text-[0.62rem] tabular-nums">
                  {@counts.all}
                </span>
              </button>
              <button
                :for={tag <- @tags}
                id={"vocab-tag-filter-#{tag.id}"}
                type="button"
                phx-click="toggle_tag_filter"
                phx-value-tag={tag.id}
                aria-pressed={to_string(tag.id in @selected_tag_ids)}
                class={[
                  "inline-flex min-h-9 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-semibold transition-all duration-150 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60",
                  if(tag.id in @selected_tag_ids,
                    do: tag_chip_class(tag) <> " border-transparent shadow-sm",
                    else:
                      "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-violet-500/35 hover:bg-violet-500/10"
                  )
                ]}
              >
                <.icon name="hero-tag" class="size-3" />
                {tag.name}
                <span class="rounded-full bg-base-300/50 px-1.5 py-0.5 text-[0.62rem] tabular-nums">
                  {Map.get(@word_counts_by_tag, tag.id, 0)}
                </span>
              </button>
              <button
                :if={@untagged_count > 0 or @untagged?}
                id="vocab-tag-filter-untagged"
                type="button"
                phx-click="toggle_tag_filter"
                phx-value-tag="untagged"
                aria-pressed={to_string(@untagged?)}
                class={[
                  "inline-flex min-h-9 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-semibold transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60",
                  if(@untagged?,
                    do: "border-primary/50 bg-primary/15 text-primary shadow-sm",
                    else:
                      "border-base-300/70 bg-base-100/50 text-base-content/65 hover:border-primary/30 hover:bg-base-200/70"
                  )
                ]}
              >
                {gettext("Untagged")}
                <span class="rounded-full bg-base-300/50 px-1.5 py-0.5 text-[0.62rem] tabular-nums">
                  {@untagged_count}
                </span>
              </button>
            </div>
          </section>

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
              placeholder={vocab_search_placeholder(@language)}
              phx-debounce="200"
              autocomplete="off"
              class="w-full input bg-base-100/60 phx-change-loading:opacity-60"
            />
          </.form>
        </div>

        <div
          :if={@pending_definitions_count > 0}
          id="vocab-definitions-loading-banner"
          role="status"
          aria-live="polite"
          class="flex items-center gap-2 rounded-2xl border border-primary/25 bg-primary/10 px-4 py-3 text-sm font-medium text-primary"
        >
          <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" />
          {ngettext(
            "Looking up definitions for %{count} word…",
            "Looking up definitions for %{count} words…",
            @pending_definitions_count,
            count: @pending_definitions_count
          )}
        </div>

        <div id="vocab-list" phx-update="stream" class="space-y-3">
          <.vocab_word_card
            :for={{dom_id, progress} <- @streams.words}
            id={dom_id}
            progress={progress}
            all_tags={@tags}
            tag_editor_open?={@edit_tags_entry_id == progress.dictionary_entry_id}
            definition_pending?={
              MapSet.member?(@pending_definition_entry_ids, progress.dictionary_entry_id)
            }
            audio_pending?={MapSet.member?(@pending_audio_entry_ids, progress.dictionary_entry_id)}
          />
        </div>

        <nav
          :if={@total_pages > 1}
          id="vocab-pagination"
          aria-label={gettext("Vocabulary pages")}
          class="mt-4 flex items-center justify-between gap-3"
        >
          <button
            id="vocab-page-prev"
            type="button"
            phx-click="go_page"
            phx-value-page={@page - 1}
            disabled={@page <= 1}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60"
          >
            <.icon name="hero-chevron-left" class="size-4" />
            {gettext("Previous")}
          </button>
          <span id="vocab-page-info" class="text-xs font-medium tabular-nums text-base-content/60">
            {gettext("Page %{page} of %{total}", page: @page, total: @total_pages)}
          </span>
          <button
            id="vocab-page-next"
            type="button"
            phx-click="go_page"
            phx-value-page={@page + 1}
            disabled={@page >= @total_pages}
            class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60"
          >
            {gettext("Next")}
            <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </nav>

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
            class="mt-4 inline-flex min-h-11 items-center justify-center gap-1.5 rounded-full border border-base-300 bg-base-100/60 px-4 py-2 text-sm font-medium text-base-content/80 transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary phx-click-loading:pointer-events-none phx-click-loading:opacity-60"
          >
            <.icon name="hero-arrow-path" class="size-4" />
            {gettext("Show all words")}
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp vocab_search_placeholder(language) do
    case LanguageApp.Languages.code(language) do
      "ru" -> gettext("Russian, stress marks, or English")
      "es" -> gettext("Spanish or English")
      "fr" -> gettext("French or English")
      _ -> gettext("Hanzi, pinyin, or English")
    end
  end

  defp import_copy("fr") do
    %{
      instruction:
        gettext("Paste French words separated by commas and choose zero or more tags."),
      label: gettext("French words"),
      placeholder: "bonjour, mère, maison",
      invalid:
        gettext(
          "No words were imported. Make sure each entry contains French letters or accents."
        ),
      empty: gettext("Enter at least one French word separated by commas.")
    }
  end

  defp import_copy("es") do
    %{
      instruction:
        gettext("Paste Spanish words separated by commas and choose zero or more tags."),
      label: gettext("Spanish words"),
      placeholder: "hola, madre, casa",
      invalid: gettext("No words were imported. Make sure each entry contains Spanish letters."),
      empty: gettext("Enter at least one Spanish word separated by commas.")
    }
  end

  defp import_copy("ru") do
    %{
      instruction:
        gettext("Paste Russian words separated by commas and choose zero or more tags."),
      label: gettext("Russian words"),
      placeholder: "мама, папа, книга",
      invalid: gettext("No words were imported. Make sure each entry contains Cyrillic letters."),
      empty: gettext("Enter at least one Russian word separated by commas.")
    }
  end

  defp import_copy(_language_code) do
    %{
      instruction:
        gettext("Paste Chinese words separated by commas and choose zero or more tags."),
      label: gettext("Chinese words"),
      placeholder: "苹果, 香蕉, 书",
      invalid:
        gettext("No words were imported. Make sure each entry contains Chinese characters."),
      empty: gettext("Enter at least one Chinese word separated by commas.")
    }
  end
end
