defmodule LanguageAppWeb.CustomStoryLive do
  @moduledoc """
  Custom story generator, requires authentication.

  Each wizard step has its own URL so it can be refreshed, shared, or opened in
  another tab without losing the step:

    1. **Choose kind** (`/custom`) - story prompt, custom word list, or known
       word list only
    2. **Details** (`/custom/new/:kind`) - kind-specific content plus optional
       story name, HSK level, vocabulary preference, and main voice (character
       voices are chosen randomly with gender-appropriate preferences). Form
       values are mirrored into the URL query params as you type so reloading or
       returning to the tab restores your draft.
    3. **Your custom stories** (`/custom/stories`) - request list with live
       generation status (`queued` -> `processing` -> `published` / `failed`)
       via Oban + PubSub

  Valid submissions create a `CustomStories.Request` and enqueue
  `GenerateStoryWorker` on the Oban `:content` queue atomically (unique per
  request, `max_attempts: 3`, default backoff).
  """
  use LanguageAppWeb, :live_view

  alias LanguageApp.{Accounts, CustomStories, Languages, Vocabulary}
  alias LanguageApp.Content.{Speech, StoryLength}
  alias LanguageApp.CustomStories.Request

  @kinds ~w(prompt word_list known_words)
  @form_keys ~w(title prompt word_list format hsk_level max_story_tokens vocab_preference voice tag_ids)
  @text_form_keys ~w(title prompt word_list)

  @vocab_options [
    %{
      value: "level",
      label: "Level vocabulary",
      description: "Use the standard vocabulary for the chosen level."
    },
    %{
      value: "my_words",
      label: "Prefer my word list",
      description:
        "Weave in words from your saved vocabulary (known, learning, and needs practice) when they fit."
    }
  ]

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code || "zh"
    language = Languages.get!(language_code)

    if connected?(socket), do: CustomStories.subscribe_user(user.id)

    defaults = default_params(language_code)
    form = to_form(fresh_changeset(defaults), as: :custom_story)

    requests = CustomStories.list_user_requests(user.id, limit: 10, language: language_code)

    word_counts = word_counts(user.id, language_code)

    socket =
      socket
      |> assign(:page_title, gettext("Create a story or dialogue"))
      |> assign(:noindex, true)
      |> assign(:terms_accepted?, Accounts.terms_accepted?(user))
      |> assign(:kind, nil)
      |> assign(:form, form)
      |> assign(:hsk_hint, nil)
      |> assign(:unrecognized_words, [])
      |> assign(:word_list_text, "")
      |> assign(:hsk_options, hsk_options(language))
      |> assign(:voice_options, Speech.voice_options(language_code))
      |> assign(:vocab_options, @vocab_options)
      |> assign(:tag_options, CustomStories.tag_options(user.id, language: language_code))
      |> assign(:selected_tag_ids, [])
      |> assign(:word_counts, word_counts)
      |> assign(
        :known_word_count,
        length(
          CustomStories.known_words(user.id, Languages.max_level(language_code),
            language: language_code
          )
        )
      )
      |> assign(:known_words_count, 0)
      |> assign(:story_credit_cost, StoryLength.default_tokens())
      |> assign(:requests_empty?, requests == [])
      |> stream_configure(:requests, dom_id: &"custom-request-#{&1.id}")
      |> stream(:requests, requests, reset: true)

    {:ok, socket}
  end

  @impl true
  def handle_params(
        %{"kind" => kind} = params,
        uri,
        %{assigns: %{live_action: :details}} = socket
      )
      when kind in @kinds do
    socket = assign_step_details(socket, kind, params)
    canonical = canonical_details_path(socket, kind, params)
    current = URI.parse(uri)
    target = URI.parse(canonical)

    if current.path != target.path or current.query != target.query do
      {:noreply, push_patch(socket, to: canonical, replace: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, %{assigns: %{live_action: :details}} = socket) do
    {:noreply, push_navigate(socket, to: language_path(socket.assigns.language_code, "/custom"))}
  end

  def handle_params(_params, _uri, %{assigns: %{live_action: :new}} = socket) do
    {:noreply, assign_step_choose(socket)}
  end

  def handle_params(_params, _uri, %{assigns: %{live_action: :stories}} = socket) do
    {:noreply, assign_step_stories(socket)}
  end

  @impl true
  def handle_event("accept_terms", params, socket) when is_map(params) do
    if to_string(params["terms_accepted"]) in ["true", "on", "1"] do
      case Accounts.accept_terms(socket.assigns.current_user) do
        {:ok, user} ->
          socket =
            socket
            |> assign(:current_user, user)
            |> assign(:terms_accepted?, true)
            |> put_flash(:info, gettext("Terms of Service accepted."))

          {:noreply, socket}

        {:error, _changeset} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             gettext("Could not save your Terms of Service acceptance. Please try again.")
           )}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("You must agree to the Terms of Service to continue."))}
    end
  end

  def handle_event("select_kind", %{"kind" => kind}, socket) when kind in @kinds do
    socket =
      socket
      |> assign_step_details(kind, %{})
      |> push_patch(to: details_path(kind, %{}, socket.assigns.language_code))

    {:noreply, socket}
  end

  def handle_event("select_kind", _params, socket), do: {:noreply, socket}

  def handle_event("back_to_choose", _params, socket) do
    socket =
      socket
      |> assign_step_choose()
      |> push_patch(to: language_path(socket.assigns.language_code, "/custom"))

    {:noreply, socket}
  end

  def handle_event("go_to_stories", _params, socket) do
    socket =
      socket
      |> assign_step_stories()
      |> push_patch(to: language_path(socket.assigns.language_code, "/custom/stories"))

    {:noreply, socket}
  end

  def handle_event("create_another", _params, socket) do
    socket =
      socket
      |> assign_step_choose()
      |> push_patch(to: language_path(socket.assigns.language_code, "/custom"))

    {:noreply, socket}
  end

  def handle_event("validate", %{"custom_story" => params}, socket) do
    kind = socket.assigns.kind || params["kind"] || "word_list"
    language_code = socket.assigns.language_code || "zh"
    params = params |> Map.put("kind", kind) |> Map.put("language_code", language_code)

    changeset =
      %Request{}
      |> CustomStories.change_request(params)
      |> Map.put(:action, :validate)

    owned_tag_ids = MapSet.new(socket.assigns.tag_options, & &1.id)

    selected_tag_ids =
      params
      |> Map.get("tag_ids")
      |> normalize_tag_ids_param()
      |> Enum.filter(&MapSet.member?(owned_tag_ids, &1))

    socket =
      socket
      |> assign(:form, to_form(changeset, as: :custom_story))
      |> assign(:story_credit_cost, story_credit_cost_for(params))
      |> assign(:hsk_hint, hsk_hint_for(params, kind, language_code))
      |> assign(:unrecognized_words, unrecognized_words_for(params, kind, language_code))
      |> assign(:word_list_text, to_string(params["word_list"] || ""))
      |> assign(:selected_tag_ids, selected_tag_ids)
      |> assign(
        :known_words_count,
        known_words_count(
          socket.assigns.current_user.id,
          params["hsk_level"],
          language_code,
          selected_tag_ids
        )
      )

    socket =
      if socket.assigns.live_action == :details and kind in @kinds do
        push_patch(socket,
          to: details_path(kind, params, socket.assigns.language_code),
          replace: true
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("submit", %{"custom_story" => params}, socket) do
    user = socket.assigns.current_user
    kind = socket.assigns.kind || params["kind"] || "word_list"
    language_code = socket.assigns.language_code || "zh"
    params = params |> Map.put("kind", kind) |> Map.put("language_code", language_code)

    if not socket.assigns.terms_accepted? do
      {:noreply,
       put_flash(
         socket,
         :error,
         gettext(
           "Please review and accept the Terms of Service before generating a custom story."
         )
       )}
    else
      submit_custom_story(socket, user, params, kind)
    end
  end

  def handle_event("submit", _params, socket), do: {:noreply, socket}

  defp submit_custom_story(socket, user, params, kind) do
    params = Map.put(params, "language_code", socket.assigns.language_code || "zh")

    case CustomStories.create_request(user.id, params) do
      {:ok, request} ->
        next_defaults =
          default_params(socket.assigns.language_code)
          |> Map.put("hsk_level", request.hsk_level)
          |> Map.put("max_story_tokens", request.max_story_tokens)
          |> Map.put("vocab_preference", request.vocab_preference)
          |> Map.put("voice", request.voice)

        socket =
          socket
          |> refresh_current_user(user.id)
          |> assign(:form, to_form(fresh_changeset(next_defaults), as: :custom_story))
          |> assign(:story_credit_cost, story_credit_cost_for(next_defaults))
          |> assign(:hsk_hint, nil)
          |> assign(:unrecognized_words, [])
          |> assign(:word_list_text, "")
          |> assign(:kind, nil)
          |> put_flash(
            :info,
            gettext("Your story is queued. You can keep browsing while it generates.")
          )
          |> assign_requests(user.id)
          |> push_patch(to: language_path(socket.assigns.language_code, "/custom/stories"))

        {:noreply, socket}

      {:error, {:enqueue_failed, _reason}} ->
        {:noreply,
         socket
         |> refresh_current_user(user.id)
         |> put_flash(:error, gettext("Could not queue story generation. Please try again."))
         |> assign_requests(user.id)}

      {:error, changeset} ->
        socket =
          socket
          |> assign(:form, to_form(%{changeset | action: :insert}, as: :custom_story))
          |> assign(:hsk_hint, hsk_hint_for(params, kind, socket.assigns.language_code || "zh"))
          |> assign(
            :unrecognized_words,
            unrecognized_words_for(params, kind, socket.assigns.language_code || "zh")
          )
          |> assign(:word_list_text, to_string(params["word_list"] || ""))
          |> assign(:selected_tag_ids, submit_tag_ids(params, socket))
          |> assign(
            :known_words_count,
            known_words_count(
              user.id,
              params["hsk_level"],
              socket.assigns.language_code || "zh",
              submit_tag_ids(params, socket)
            )
          )

        socket =
          if Keyword.has_key?(changeset.errors, :credits) do
            socket
            |> put_flash(
              :error,
              gettext(
                "You don't have enough credits to generate a story. Ask an administrator to add credits."
              )
            )
            |> refresh_current_user(user.id)
          else
            socket
          end

        {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:custom_request_updated, _request}, socket) do
    user_id = socket.assigns.current_user.id

    socket =
      socket
      |> refresh_current_user(user_id)
      |> assign_requests(user_id)

    {:noreply, socket}
  end

  defp refresh_current_user(socket, user_id) do
    user = Accounts.get_user(user_id) || socket.assigns.current_user

    socket
    |> assign(:current_user, user)
    |> assign(:current_scope, Accounts.scope_for_user(user))
  end

  defp assign_requests(socket, user_id) do
    language_code = socket.assigns.language_code || "zh"

    requests =
      CustomStories.list_user_requests(user_id, limit: 10, language: language_code)

    socket
    |> assign(:requests_empty?, requests == [])
    |> assign(:tag_options, CustomStories.tag_options(user_id, language: language_code))
    |> assign(:word_counts, word_counts(user_id, language_code))
    |> assign(
      :known_word_count,
      length(
        CustomStories.known_words(user_id, Languages.max_level(language_code),
          language: language_code
        )
      )
    )
    |> stream(:requests, requests, reset: true)
  end

  defp assign_step_choose(socket) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code || "zh"
    defaults = default_params(language_code)

    socket
    |> assign(:kind, nil)
    |> assign(:form, to_form(fresh_changeset(defaults), as: :custom_story))
    |> assign(:story_credit_cost, story_credit_cost_for(defaults))
    |> assign(:hsk_hint, nil)
    |> assign(:unrecognized_words, [])
    |> assign(:word_list_text, "")
    |> assign(:tag_options, CustomStories.tag_options(user.id, language: language_code))
    |> assign(:selected_tag_ids, [])
    |> assign(
      :known_word_count,
      length(
        CustomStories.known_words(user.id, Languages.max_level(language_code),
          language: language_code
        )
      )
    )
  end

  defp assign_step_details(socket, kind, params) do
    user = socket.assigns.current_user
    language_code = socket.assigns.language_code || "zh"
    draft = details_params(kind, params, language_code)
    draft = Map.put(draft, "language_code", language_code)
    tag_options = CustomStories.tag_options(user.id, language: language_code)
    owned_tag_ids = MapSet.new(tag_options, & &1.id)

    selected_tag_ids =
      draft
      |> Map.get("tag_ids")
      |> normalize_tag_ids_param()
      |> Enum.filter(&MapSet.member?(owned_tag_ids, &1))

    draft = Map.put(draft, "tag_ids", selected_tag_ids)

    socket
    |> assign(:kind, kind)
    |> assign(:form, to_form(fresh_changeset(draft), as: :custom_story))
    |> assign(:story_credit_cost, story_credit_cost_for(draft))
    |> assign(:hsk_hint, hsk_hint_for(draft, kind, language_code))
    |> assign(:unrecognized_words, unrecognized_words_for(draft, kind, language_code))
    |> assign(:word_list_text, to_string(draft["word_list"] || ""))
    |> assign(:tag_options, tag_options)
    |> assign(:selected_tag_ids, selected_tag_ids)
    |> assign(
      :known_words_count,
      known_words_count(user.id, draft["hsk_level"], language_code, selected_tag_ids)
    )
  end

  defp canonical_details_path(socket, kind, params) do
    params = Map.put(params, "tag_ids", socket.assigns.selected_tag_ids)
    details_path(kind, params, socket.assigns.language_code || "zh")
  end

  defp submit_tag_ids(params, socket) do
    owned_tag_ids = MapSet.new(socket.assigns.tag_options, & &1.id)

    params
    |> Map.get("tag_ids")
    |> normalize_tag_ids_param()
    |> Enum.filter(&MapSet.member?(owned_tag_ids, &1))
  end

  defp assign_step_stories(socket) do
    user = socket.assigns.current_user
    defaults = default_params(socket.assigns.language_code || "zh")

    socket
    |> assign(:kind, nil)
    |> assign(:form, to_form(fresh_changeset(defaults), as: :custom_story))
    |> assign(:story_credit_cost, story_credit_cost_for(defaults))
    |> assign(:hsk_hint, nil)
    |> assign(:unrecognized_words, [])
    |> assign(:word_list_text, "")
    |> assign(
      :tag_options,
      CustomStories.tag_options(user.id, language: socket.assigns.language_code || "zh")
    )
    |> assign(:selected_tag_ids, [])
    |> assign_requests(user.id)
  end

  defp details_params(kind, params, language_code) do
    default_params(language_code, kind)
    |> Map.merge(Map.take(params, @form_keys))
    |> normalize_form_types()
  end

  defp normalize_form_types(params) do
    params
    |> Map.put("hsk_level", parse_form_int(params["hsk_level"]))
    |> Map.put("max_story_tokens", parse_form_int(params["max_story_tokens"]))
    |> Map.put("tag_ids", normalize_tag_ids_param(params["tag_ids"]))
  end

  defp normalize_tag_ids_param(value) when is_list(value) do
    value
    |> Enum.map(&parse_form_int/1)
    |> Enum.filter(&(is_integer(&1) and &1 > 0 and &1 <= 9_223_372_036_854_775_807))
    |> Enum.uniq()
    |> Enum.take(50)
  end

  defp normalize_tag_ids_param(value) when is_binary(value) do
    value
    |> String.split([",", " "], trim: true)
    |> normalize_tag_ids_param()
  end

  defp normalize_tag_ids_param(value)
       when is_integer(value) and value > 0 and value <= 9_223_372_036_854_775_807,
       do: [value]

  defp normalize_tag_ids_param(_), do: []

  defp parse_form_int(value) when is_integer(value), do: value

  defp parse_form_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> value
    end
  end

  defp parse_form_int(value), do: value

  defp details_path(kind, params, language_code) do
    query = draft_query(params)
    path = language_path(language_code, "/custom/new/#{kind}")
    if query == "", do: path, else: path <> "?" <> query
  end

  defp draft_query(params) do
    params
    |> Map.take(@form_keys)
    |> Enum.map(fn {key, value} -> {key, query_value(key, value)} end)
    |> Enum.reject(fn {key, value} ->
      value == "" and key in (@text_form_keys ++ ["tag_ids"])
    end)
    |> URI.encode_query()
  end

  defp query_value("tag_ids", value) do
    value |> normalize_tag_ids_param() |> Enum.join(",")
  end

  defp query_value(_key, value)
       when is_binary(value) or is_integer(value) or is_float(value) or is_boolean(value),
       do: to_string(value || "")

  defp query_value(_key, _value), do: ""

  defp default_params(language_code, kind \\ "word_list") do
    language = Languages.get!(language_code)
    speech = language.speech()

    default_level =
      if Languages.data(language_code)[:level_system] == "cefr", do: 1, else: 3

    %{
      "language_code" => language_code,
      "kind" => kind,
      "format" => "story",
      "prompt" => "",
      "title" => "",
      "word_list" => "",
      "hsk_level" => default_level,
      "max_story_tokens" => StoryLength.default_tokens(),
      "vocab_preference" => "level",
      "voice" => speech[:default_word_voice] || Speech.voice([]),
      "tag_ids" => []
    }
  end

  defp fresh_changeset(params) do
    %Request{}
    |> Ecto.Changeset.change(%{
      language_code: params["language_code"] || "zh",
      kind: params["kind"] || "word_list",
      format: params["format"] || "story",
      prompt: params["prompt"],
      title: params["title"],
      hsk_level: params["hsk_level"],
      max_story_tokens: params["max_story_tokens"],
      vocab_preference: params["vocab_preference"],
      voice: params["voice"],
      tag_ids: normalize_tag_ids_param(params["tag_ids"]),
      word_list:
        CustomStories.parse_word_list(params["word_list"],
          language: params["language_code"] || "zh"
        )
    })
    |> Map.put(:action, :ignore)
  end

  defp hsk_hint_for(params, "word_list", language_code) do
    CustomStories.hsk_level_hint(params["word_list"], params["hsk_level"],
      language: language_code
    )
  end

  defp hsk_hint_for(_params, _kind, _language_code), do: nil

  defp unrecognized_words_for(params, "word_list", language_code) do
    CustomStories.unrecognized_words(Map.get(params, "word_list"), language: language_code)
  end

  defp unrecognized_words_for(_params, _kind, _language_code), do: []

  defp known_words_count(user_id, level, language_code, tag_ids) do
    case Languages.parse_level(language_code, level) do
      nil ->
        0

      parsed ->
        length(
          CustomStories.known_words(user_id, parsed,
            language: language_code,
            tag_ids: tag_ids
          )
        )
    end
  end

  defp story_credit_cost_for(params) do
    max_tokens =
      case parse_form_int(params["max_story_tokens"]) do
        tokens when is_integer(tokens) -> tokens
        _ -> StoryLength.default_tokens()
      end

    CustomStories.story_credit_cost(max_tokens)
  end

  defp hsk_options(language) do
    Enum.map(Languages.levels(language), fn level ->
      {Languages.level_label(language, level), level}
    end)
  end

  defp word_counts(user_id, language_code) do
    words = Vocabulary.list_saved_words(user_id, status: :all, language: language_code)

    %{
      "my_words" => Enum.count(words, &(&1.status in ["known", "learning", "needs_practice"]))
    }
  end

  defp kind_label("prompt"), do: gettext("Story prompt")
  defp kind_label("word_list"), do: gettext("Custom word list")
  defp kind_label("known_words"), do: gettext("My word list only")
  defp kind_label(_), do: gettext("Custom story")

  defp format_label("story"), do: gettext("Story")
  defp format_label("dialogue"), do: gettext("Dialogue")
  defp format_label(_), do: gettext("Story")

  defp details_heading("prompt"), do: gettext("Describe your story")
  defp details_heading("word_list"), do: gettext("Add your words")
  defp details_heading("known_words"), do: gettext("Use your word list")
  defp details_heading(_), do: gettext("Story details")

  defp level_preference_label(language) do
    if Languages.data(language)[:level_system] == "cefr",
      do: gettext("CEFR level"),
      else: gettext("HSK level preference")
  end

  defp vocab_label("level"), do: gettext("Level vocabulary")
  defp vocab_label("my_words"), do: gettext("Prefers my word list")
  defp vocab_label("known"), do: gettext("Prefers my word list")
  defp vocab_label("learning"), do: gettext("Prefers my word list")
  defp vocab_label(_), do: gettext("Level vocabulary")

  defp status_label("queued"), do: gettext("Queued")
  defp status_label("processing"), do: gettext("Generating")
  defp status_label("published"), do: gettext("Published")
  defp status_label("failed"), do: gettext("Failed")
  defp status_label(_), do: gettext("Queued")

  defp status_badge_class("queued") do
    "border border-base-300/70 bg-base-200 px-2 py-0.5 text-base-content/65"
  end

  defp status_badge_class("processing") do
    "border border-primary/30 bg-primary/10 px-2 py-0.5 text-primary"
  end

  defp status_badge_class("published") do
    "border border-emerald-500/30 bg-emerald-500/10 px-2 py-0.5 text-emerald-700 dark:text-emerald-300"
  end

  defp status_badge_class("failed") do
    "border border-error/30 bg-error/10 px-2 py-0.5 text-error"
  end

  defp status_badge_class(_), do: status_badge_class("queued")

  defp story_title(%{story: %{title_en: title}} = _request) when is_binary(title) and title != "",
    do: title

  defp story_title(%{story: %{title_zh: title}}) when is_binary(title) and title != "", do: title
  defp story_title(_), do: nil

  defp tag_name(tag_options, tag_id) do
    case Enum.find(tag_options, &(&1.id == tag_id)) do
      %{name: name} -> name
      _ -> "##{tag_id}"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:library}
    >
      <div id="custom-story-page" class="space-y-6 py-1">
        <header class="space-y-2">
          <div class="flex items-center justify-between gap-3">
            <div class="min-w-0">
              <div class="flex items-center gap-2">
                <Layouts.brand
                  id="custom-brand"
                  size={:sm}
                  navigate={language_path(@language, ~p"/")}
                />
                <span class="h-3.5 w-px shrink-0 bg-base-content/20"></span>
                <p class="truncate text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
                  {gettext("Custom stories")}
                </p>
              </div>
              <h1 class="mt-1 text-2xl font-semibold tracking-tight">
                {gettext("Story / Dialogue creation")}
              </h1>
            </div>
            <div class="flex shrink-0 items-center gap-2">
              <span
                id="custom-credits-balance"
                class="flex min-h-11 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-200/60 px-3 py-2 text-xs font-semibold text-base-content/75"
              >
                <.icon name="hero-bolt" class="size-4 text-primary" />
                {gettext("Credits")}: <span class="tabular-nums">{@current_user.credits}</span>
              </span>
              <.link
                id="custom-community-link"
                navigate={language_path(@language, ~p"/community")}
                class="flex min-h-11 shrink-0 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-200/60 px-3 py-2 text-xs font-semibold text-base-content/75 transition-colors hover:bg-base-200"
              >
                <.icon name="hero-users" class="size-4" />
                {gettext("Community")}
              </.link>
            </div>
          </div>
          <p class="text-sm leading-relaxed text-base-content/65">
            {gettext(
              "Choose a starting point, add the details, and generate an original graded story or multi-voice dialogue — with narration and word timings."
            )}
          </p>
        </header>

        <%= if @terms_accepted? do %>
          <div
            :if={@current_user.credits < @story_credit_cost}
            id="custom-credits-notice"
            class="flex items-start gap-2.5 rounded-2xl border border-amber-500/30 bg-amber-500/10 px-3 py-2.5 text-xs leading-relaxed text-amber-800 dark:text-amber-200"
          >
            <.icon name="hero-bolt" class="mt-0.5 size-4 shrink-0" />
            <span>
              {gettext(
                "You need at least %{cost} credits for this story length (1 credit per word). Lower the maximum story length or ask an administrator to add credits to your account.",
                cost: @story_credit_cost
              )}
            </span>
          </div>

          <%= cond do %>
            <% @live_action == :new -> %>
              <section id="custom-kind-step" class="space-y-4">
                <div class="rounded-3xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm sm:p-5">
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                    {gettext("Step 1 of 3")}
                  </p>
                  <h2 class="mt-1 text-lg font-semibold tracking-tight">
                    {gettext("What kind of story?")}
                  </h2>
                  <p class="mt-1 text-sm leading-relaxed text-base-content/65">
                    {gettext("Pick a starting point for your custom story.")}
                  </p>

                  <div class="mt-4 grid gap-3 sm:grid-cols-3">
                    <.link
                      patch={language_path(@language, ~p"/custom/new/prompt")}
                      id="custom-kind-prompt"
                      class="group flex min-h-32 flex-col items-start gap-2 rounded-2xl border border-base-300/70 bg-base-100/40 p-4 text-left transition-all duration-150 hover:border-primary/40 hover:bg-primary/5 active:scale-[0.98]"
                    >
                      <span class="flex size-10 items-center justify-center rounded-xl bg-primary/10 text-primary">
                        <.icon name="hero-chat-bubble-left-right" class="size-5" />
                      </span>
                      <span class="text-sm font-semibold text-base-content">
                        {gettext("Prompt")}
                      </span>
                      <span class="text-xs leading-relaxed text-base-content/55">
                        {gettext("Describe a scenario or idea and we'll write the story.")}
                      </span>
                    </.link>

                    <.link
                      patch={language_path(@language, ~p"/custom/new/word_list")}
                      id="custom-kind-word_list"
                      class="group flex min-h-32 flex-col items-start gap-2 rounded-2xl border border-base-300/70 bg-base-100/40 p-4 text-left transition-all duration-150 hover:border-primary/40 hover:bg-primary/5 active:scale-[0.98]"
                    >
                      <span class="flex size-10 items-center justify-center rounded-xl bg-primary/10 text-primary">
                        <.icon name="hero-rectangle-stack" class="size-5" />
                      </span>
                      <span class="text-sm font-semibold text-base-content">
                        {gettext("Custom Word List")}
                      </span>
                      <span class="text-xs leading-relaxed text-base-content/55">
                        {if Languages.code(@language) == "zh",
                          do: gettext("Give us your own Chinese words or phrases as a pool."),
                          else: gettext("Give us your own words or phrases as a pool.")}
                      </span>
                    </.link>

                    <.link
                      patch={language_path(@language, ~p"/custom/new/known_words")}
                      id="custom-kind-known_words"
                      class="group flex min-h-32 flex-col items-start gap-2 rounded-2xl border border-base-300/70 bg-base-100/40 p-4 text-left transition-all duration-150 hover:border-primary/40 hover:bg-primary/5 active:scale-[0.98]"
                    >
                      <span class="flex size-10 items-center justify-center rounded-xl bg-primary/10 text-primary">
                        <.icon name="hero-check-badge" class="size-5" />
                      </span>
                      <span class="flex items-center gap-1.5 text-sm font-semibold text-base-content">
                        {gettext("My Word List only")}
                        <span class="rounded-full bg-base-200 px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums text-base-content/60">
                          {@known_word_count}
                        </span>
                      </span>
                      <span class="text-xs leading-relaxed text-base-content/55">
                        {gettext("Generate using only words from your word list.")}
                      </span>
                    </.link>
                  </div>
                </div>

                <div :if={not @requests_empty?}>
                  <.link
                    patch={language_path(@language, ~p"/custom/stories")}
                    id="custom-view-stories"
                    class="flex min-h-14 w-full items-center justify-between gap-3 rounded-2xl border border-base-300/70 bg-base-200/40 px-4 py-3 text-left transition-colors hover:border-primary/35 hover:bg-base-200/70"
                  >
                    <span class="flex items-center gap-3">
                      <span class="flex size-9 items-center justify-center rounded-xl bg-primary/10 text-primary">
                        <.icon name="hero-folder-open" class="size-4" />
                      </span>
                      <span class="text-sm font-semibold text-base-content">
                        {gettext("Your custom stories")}
                      </span>
                    </span>
                    <.icon name="hero-arrow-right" class="size-4 text-base-content/45" />
                  </.link>
                </div>
              </section>
            <% @live_action == :details -> %>
              <section
                id="custom-details-step"
                class="rounded-3xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm sm:p-5"
              >
                <div class="flex items-center justify-between gap-3">
                  <.link
                    patch={language_path(@language, ~p"/custom")}
                    id="custom-details-back"
                    class="inline-flex min-h-11 items-center gap-1.5 rounded-full border border-base-300/70 bg-base-100/50 px-3.5 py-2 text-xs font-semibold text-base-content/70 transition-colors hover:bg-base-200"
                  >
                    <.icon name="hero-arrow-left" class="size-4" />
                    {gettext("Back")}
                  </.link>
                  <p class="text-xs font-semibold uppercase tracking-[0.14em] text-base-content/50">
                    {gettext("Step 2 of 3")} · {kind_label(@kind)}
                  </p>
                </div>

                <h2 class="mt-3 text-lg font-semibold tracking-tight">
                  {details_heading(@kind)}
                </h2>

                <.form
                  for={@form}
                  id="custom-story-form"
                  phx-change="validate"
                  phx-submit="submit"
                  class="mt-4 space-y-4"
                >
                  <.input
                    type="text"
                    field={@form[:title]}
                    id="custom-story-title"
                    label={gettext("Story name (optional)")}
                    maxlength="200"
                    placeholder={
                      case Languages.code(@language) do
                        "fr" -> gettext("My trip to Paris / Mon voyage à Paris")
                        _ -> gettext("My trip to Beijing / 我的旅行")
                      end
                    }
                  />
                  <p class="-mt-3 text-xs leading-relaxed text-base-content/55">
                    {gettext("Give your story a name, or leave blank and we'll choose one.")}
                  </p>

                  <%= if @kind == "prompt" do %>
                    <.input
                      type="textarea"
                      field={@form[:prompt]}
                      id="custom-story-prompt"
                      label={gettext("Story prompt")}
                      rows="4"
                      maxlength="2000"
                      placeholder={
                        case Languages.code(@language) do
                          "ru" ->
                            gettext(
                              "A story about a student who gets lost in Moscow and makes a new friend."
                            )

                          "es" ->
                            gettext(
                              "A story about a student who gets lost in Madrid and makes a new friend."
                            )

                          "fr" ->
                            gettext(
                              "A story about a student who gets lost in Paris and makes a new friend."
                            )

                          _ ->
                            gettext(
                              "A story about a student who gets lost in Beijing and makes a new friend."
                            )
                        end
                      }
                    />
                    <p class="-mt-3 text-xs leading-relaxed text-base-content/55">
                      {gettext(
                        "Describe the characters, setting, or situation. We'll keep the language within your chosen level."
                      )}
                    </p>
                  <% end %>

                  <%= if @kind == "word_list" do %>
                    <.input
                      type="textarea"
                      field={@form[:word_list]}
                      id="custom-word-list"
                      label={gettext("Word list")}
                      value={@word_list_text}
                      rows="3"
                      placeholder={
                        case Languages.code(@language) do
                          "ru" -> "привет, мама, папа"
                          "es" -> "hola, madre, casa"
                          "fr" -> "bonjour, mère, maison"
                          _ -> "你好，学习，朋友"
                        end
                      }
                    />

                    <div
                      :if={@tag_options != []}
                      id="custom-word-list-categories"
                      class="space-y-2 rounded-2xl border border-base-300/70 bg-base-100/40 p-3"
                    >
                      <div>
                        <p class="text-sm font-medium text-base-content/80">
                          {gettext("Or use your categories (optional)")}
                        </p>
                        <p class="mt-0.5 text-xs leading-relaxed text-base-content/55">
                          {gettext(
                            "Pick categories to add their words to the story's primary word list. You can use categories instead of typing words."
                          )}
                        </p>
                      </div>
                      <div class="flex flex-wrap gap-2">
                        <label
                          :for={tag <- @tag_options}
                          for={"custom-word-list-tag-#{tag.id}"}
                          class={[
                            "inline-flex cursor-pointer items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-medium transition-colors",
                            if(tag.id in @selected_tag_ids,
                              do: "border-primary/50 bg-primary/10 text-primary",
                              else:
                                "border-base-300/70 bg-base-100/50 text-base-content/70 hover:bg-base-200/60"
                            )
                          ]}
                        >
                          <input
                            type="checkbox"
                            id={"custom-word-list-tag-#{tag.id}"}
                            name={@form[:tag_ids].name <> "[]"}
                            value={tag.id}
                            checked={tag.id in @selected_tag_ids}
                            class="size-3.5 accent-primary"
                          />
                          <span class="font-cjk">{tag.name}</span>
                          <span class="text-[0.65rem] tabular-nums text-base-content/45">
                            {tag.count}
                          </span>
                        </label>
                      </div>
                    </div>

                    <p
                      :if={@form[:tag_ids].errors != []}
                      id="custom-tag-ids-error"
                      class="text-sm text-error"
                    >
                      {translate_error(hd(@form[:tag_ids].errors))}
                    </p>

                    <p class="-mt-3 text-xs leading-relaxed text-base-content/55">
                      <%= case Languages.code(@language) do %>
                        <% "ru" -> %>
                          {gettext(
                            "Separate Russian words or phrases with spaces, commas or new lines. Add as many as you like — phrases built from Russian dictionary words are welcome. Words we don't recognize are discarded and listed below. We build the story around your selected words and use as many of them as possible; harder or higher-level words are allowed and won't fail generation."
                          )}
                        <% "es" -> %>
                          {gettext(
                            "Separate Spanish words or phrases with spaces, commas or new lines. Add as many as you like — phrases built from Spanish dictionary words are welcome. Words we don't recognize are discarded and listed below. We build the story around your selected words and use as many of them as possible; harder or higher-level words are allowed and won't fail generation."
                          )}
                        <% "fr" -> %>
                          {gettext(
                            "Separate French words or phrases with spaces, commas or new lines. Add as many as you like — phrases built from French dictionary words are welcome. Words we don't recognize are discarded and listed below. We treat the list as a vocabulary pool and weave in as many as fit your chosen CEFR level; higher-level words may be used less or skipped."
                          )}
                        <% _ -> %>
                          {gettext(
                            "Separate Chinese words or phrases with spaces, commas or new lines. Add as many as you like — phrases built from HSK words (like 对了) are welcome. Words we don't recognize are discarded and listed below. We build the story around your selected words and use as many of them as possible; harder or higher-level words are allowed and won't fail generation."
                          )}
                      <% end %>
                    </p>
                  <% end %>

                  <%= if @kind == "known_words" do %>
                    <div
                      :if={@tag_options != []}
                      id="custom-known-words-categories"
                      class="space-y-2 rounded-2xl border border-base-300/70 bg-base-100/40 p-3"
                    >
                      <div>
                        <p class="text-sm font-medium text-base-content/80">
                          {gettext("Categories (optional)")}
                        </p>
                        <p class="mt-0.5 text-xs leading-relaxed text-base-content/55">
                          {gettext(
                            "Pick one or more categories to focus the story on the words in them. Leave empty to use your whole word list."
                          )}
                        </p>
                      </div>
                      <div class="flex flex-wrap gap-2">
                        <label
                          :for={tag <- @tag_options}
                          for={"custom-tag-#{tag.id}"}
                          class={[
                            "inline-flex cursor-pointer items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-medium transition-colors",
                            if(tag.id in @selected_tag_ids,
                              do: "border-primary/50 bg-primary/10 text-primary",
                              else:
                                "border-base-300/70 bg-base-100/50 text-base-content/70 hover:bg-base-200/60"
                            )
                          ]}
                        >
                          <input
                            type="checkbox"
                            id={"custom-tag-#{tag.id}"}
                            name={@form[:tag_ids].name <> "[]"}
                            value={tag.id}
                            checked={tag.id in @selected_tag_ids}
                            class="size-3.5 accent-primary"
                          />
                          <span class="font-cjk">{tag.name}</span>
                          <span class="text-[0.65rem] tabular-nums text-base-content/45">
                            {tag.count}
                          </span>
                        </label>
                      </div>
                    </div>

                    <p
                      :if={@form[:tag_ids].errors != []}
                      id="custom-tag-ids-error"
                      class="text-sm text-error"
                    >
                      {translate_error(hd(@form[:tag_ids].errors))}
                    </p>

                    <div
                      id="custom-known-words-info"
                      class="flex items-start gap-2.5 rounded-2xl border border-base-300/70 bg-base-100/40 px-3 py-2.5 text-xs leading-relaxed text-base-content/70"
                    >
                      <.icon name="hero-check-badge" class="mt-0.5 size-4 shrink-0 text-primary" />
                      <span>
                        <%= cond do %>
                          <% @known_words_count > 0 and @selected_tag_ids != [] -> %>
                            {gettext(
                              "Using %{count} word(s) from your selected categories. The story will prioritise these words.",
                              count: @known_words_count
                            )}
                          <% @known_words_count > 0 -> %>
                            {gettext(
                              "Using %{count} word(s) from your word list at %{level} or below. The story will draw from these words.",
                              count: @known_words_count,
                              level: Languages.level_label(@language, @form[:hsk_level].value)
                            )}
                          <% @selected_tag_ids != [] -> %>
                            {gettext(
                              "The selected categories don't have any words in your word list yet. Choose another category or add words first."
                            )}
                          <% true -> %>
                            {gettext(
                              "You don't have any words in your word list at %{level} or below yet. Save words from the reader or vocabulary list, or choose a higher level.",
                              level: Languages.level_label(@language, @form[:hsk_level].value)
                            )}
                        <% end %>
                      </span>
                    </div>
                  <% end %>

                  <fieldset class="space-y-2">
                    <legend class="label mb-1 px-0 text-sm font-medium text-base-content/80">
                      {gettext("Story / Dialogue")}
                    </legend>
                    <div class="grid gap-2 sm:grid-cols-2">
                      <label
                        for="custom-format-story"
                        class={[
                          "flex cursor-pointer items-start gap-3 rounded-2xl border p-3 transition-colors",
                          if(@form[:format].value == "story",
                            do: "border-primary/50 bg-primary/10",
                            else:
                              "border-base-300/70 bg-base-100/40 hover:border-base-300 hover:bg-base-200/60"
                          )
                        ]}
                      >
                        <input
                          type="radio"
                          id="custom-format-story"
                          name={@form[:format].name}
                          value="story"
                          checked={@form[:format].value in ["story", nil]}
                          class="mt-0.5 size-4 accent-primary"
                        />
                        <span class="min-w-0 flex-1">
                          <span class="block text-sm font-medium text-base-content">
                            {gettext("Story")}
                          </span>
                          <span class="mt-0.5 block text-xs leading-relaxed text-base-content/55">
                            {gettext("A single-narrator narrative story.")}
                          </span>
                        </span>
                      </label>

                      <label
                        for="custom-format-dialogue"
                        class={[
                          "flex cursor-pointer items-start gap-3 rounded-2xl border p-3 transition-colors",
                          if(@form[:format].value == "dialogue",
                            do: "border-primary/50 bg-primary/10",
                            else:
                              "border-base-300/70 bg-base-100/40 hover:border-base-300 hover:bg-base-200/60"
                          )
                        ]}
                      >
                        <input
                          type="radio"
                          id="custom-format-dialogue"
                          name={@form[:format].name}
                          value="dialogue"
                          checked={@form[:format].value == "dialogue"}
                          class="mt-0.5 size-4 accent-primary"
                        />
                        <span class="min-w-0 flex-1">
                          <span class="block text-sm font-medium text-base-content">
                            {gettext("Dialogue")}
                          </span>
                          <span class="mt-0.5 block text-xs leading-relaxed text-base-content/55">
                            {gettext(
                              "Characters talk together, with distinct voices matched to their roles."
                            )}
                          </span>
                        </span>
                      </label>
                    </div>
                    <p :if={@form[:format].errors != []} class="text-sm text-error">
                      {translate_error(hd(@form[:format].errors))}
                    </p>
                  </fieldset>

                  <div class="grid gap-4 sm:grid-cols-2">
                    <.input
                      type="select"
                      field={@form[:hsk_level]}
                      id="custom-hsk-level"
                      label={level_preference_label(@language)}
                      options={@hsk_options}
                    />

                    <.input
                      type="select"
                      field={@form[:voice]}
                      id="custom-voice"
                      label={gettext("Main voice")}
                      options={@voice_options}
                    />
                  </div>
                  <p class="-mt-3 text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "The main voice narrates the story. Character voices are chosen randomly and matched to the role's gender where possible."
                    )}
                  </p>

                  <div class="space-y-1">
                    <.input
                      type="number"
                      field={@form[:max_story_tokens]}
                      id="custom-max-story-tokens"
                      label={gettext("Maximum story length (tokens)")}
                      min={StoryLength.min_tokens()}
                      max={StoryLength.max_tokens()}
                      step="1"
                      required
                    />
                    <p class="text-xs leading-relaxed text-base-content/55">
                      {gettext(
                        "Choose %{min}-%{max} word tokens. Higher values create longer stories and take longer to generate. Credits cost 1 per word — this selection reserves %{cost} credits and unused credits are refunded once the story is generated.",
                        min: StoryLength.min_tokens(),
                        max: StoryLength.max_tokens(),
                        cost: @story_credit_cost
                      )}
                    </p>
                  </div>

                  <div
                    :if={@kind == "word_list" and @hsk_hint}
                    id="custom-hsk-suggestion"
                    class="flex items-start gap-2.5 rounded-2xl border border-amber-500/30 bg-amber-500/10 px-3 py-2.5 text-xs leading-relaxed text-amber-800 dark:text-amber-200"
                  >
                    <.icon name="hero-light-bulb" class="mt-0.5 size-4 shrink-0" />
                    <span>
                      {gettext(
                        "Your word list includes words above %{selected} (e.g. %{examples}). You can keep %{selected}: the story will still prioritise your selected words and won't fail because some are above the level. Consider %{suggested} or higher if you also want more level-appropriate grammar.",
                        selected: Languages.level_label(@language, @hsk_hint.selected_level),
                        suggested: Languages.level_label(@language, @hsk_hint.suggested_level),
                        examples:
                          Enum.join(
                            Enum.take(@hsk_hint.above_words, 4),
                            if(Languages.code(@language) in ["ru", "es", "fr"],
                              do: ", ",
                              else: "、"
                            )
                          )
                      )}
                    </span>
                  </div>

                  <%= if @kind != "known_words" do %>
                    <fieldset class="space-y-2">
                      <legend class="label mb-1 px-0 text-sm font-medium text-base-content/80">
                        {gettext("Vocabulary preference")}
                      </legend>
                      <div class="grid gap-2">
                        <label
                          :for={option <- @vocab_options}
                          for={"custom-vocab-preference-#{option.value}"}
                          class={[
                            "flex cursor-pointer items-start gap-3 rounded-2xl border p-3 transition-colors",
                            if(@form[:vocab_preference].value == option.value,
                              do: "border-primary/50 bg-primary/10",
                              else:
                                "border-base-300/70 bg-base-100/40 hover:border-base-300 hover:bg-base-200/60"
                            )
                          ]}
                        >
                          <input
                            type="radio"
                            id={"custom-vocab-preference-#{option.value}"}
                            name={@form[:vocab_preference].name}
                            value={option.value}
                            checked={@form[:vocab_preference].value == option.value}
                            class="mt-0.5 size-4 accent-primary"
                          />
                          <span class="min-w-0 flex-1">
                            <span class="block text-sm font-medium text-base-content">
                              {option.label}
                              <span
                                :if={option.value == "my_words"}
                                class="ml-1 rounded-full bg-base-200 px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums text-base-content/60"
                              >
                                {@word_counts[option.value]}
                              </span>
                            </span>
                            <span class="mt-0.5 block text-xs leading-relaxed text-base-content/55">
                              {option.description}
                            </span>
                          </span>
                        </label>
                      </div>
                      <p :if={@form[:vocab_preference].errors != []} class="text-sm text-error">
                        {translate_error(hd(@form[:vocab_preference].errors))}
                      </p>
                    </fieldset>
                  <% end %>

                  <p :if={@form[:kind].errors != []} id="custom-kind-error" class="text-sm text-error">
                    {translate_error(hd(@form[:kind].errors))}
                  </p>

                  <div
                    :if={@kind == "word_list" and @unrecognized_words != []}
                    id="custom-unrecognized-words"
                    class="rounded-2xl border border-base-300/70 bg-base-100/40 px-3 py-2.5 text-xs leading-relaxed text-base-content/65"
                  >
                    <p class="font-semibold text-base-content/75">
                      {gettext("Unrecognized words")}
                    </p>
                    <div class="mt-1.5 flex flex-wrap gap-1">
                      <span
                        :for={word <- @unrecognized_words}
                        class="font-cjk rounded-md bg-base-200 px-1.5 py-0.5 text-[0.7rem] text-base-content/70 ring-1 ring-base-300/60"
                      >
                        {word}
                      </span>
                    </div>
                    <p class="mt-1.5 text-[0.7rem] text-base-content/50">
                      <%= case Languages.code(@language) do %>
                        <% "ru" -> %>
                          {gettext(
                            "These words aren't in the Russian dictionary and will be discarded when you generate the story."
                          )}
                        <% "es" -> %>
                          {gettext(
                            "These words aren't in the Spanish dictionary and will be discarded when you generate the story."
                          )}
                        <% "fr" -> %>
                          {gettext(
                            "These words aren't in the French dictionary and will be discarded when you generate the story."
                          )}
                        <% _ -> %>
                          {gettext(
                            "These words aren't in the HSK dictionary and will be discarded when you generate the story."
                          )}
                      <% end %>
                    </p>
                  </div>

                  <div class="flex flex-col gap-2 border-t border-base-300/60 pt-4 sm:flex-row sm:items-center sm:justify-between">
                    <p class="text-xs leading-relaxed text-base-content/50">
                      {gettext(
                        "Stories are AI-generated, verified automatically, and shared to the community gallery once approved."
                      )}
                    </p>
                    <button
                      type="submit"
                      id="custom-story-submit"
                      disabled={@current_user.credits < @story_credit_cost}
                      aria-disabled={to_string(@current_user.credits < @story_credit_cost)}
                      class={[
                        "inline-flex min-h-11 shrink-0 items-center justify-center gap-2 rounded-full bg-primary px-5 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150",
                        if(@current_user.credits < @story_credit_cost,
                          do: "cursor-not-allowed opacity-50",
                          else: "hover:brightness-105 active:scale-95"
                        )
                      ]}
                    >
                      <.icon name="hero-sparkles" class="size-4" />
                      {gettext("Generate story")}
                    </button>
                  </div>
                </.form>
              </section>
            <% @live_action == :stories -> %>
              <section id="custom-stories-step" class="space-y-4">
                <div class="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
                  <div>
                    <p class="text-xs font-semibold uppercase tracking-[0.16em] text-primary">
                      {gettext("Step 3 of 3")}
                    </p>
                    <h2 class="mt-1 text-lg font-semibold tracking-tight">
                      {gettext("Your custom stories")}
                    </h2>
                    <p class="mt-1 text-sm leading-relaxed text-base-content/65">
                      {gettext("Generation runs in the background and updates here automatically.")}
                    </p>
                  </div>
                  <.link
                    patch={language_path(@language, ~p"/custom")}
                    id="custom-create-another"
                    class="inline-flex min-h-11 shrink-0 items-center justify-center gap-1.5 rounded-full bg-primary px-4 py-2 text-xs font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95"
                  >
                    <.icon name="hero-plus" class="size-4" />
                    {gettext("Create another")}
                  </.link>
                </div>

                <div class="flex items-end justify-between gap-3 px-0.5">
                  <h3 class="text-xs font-semibold uppercase tracking-[0.14em] text-base-content/55">
                    {gettext("Requests")}
                  </h3>
                  <.link
                    :if={not @requests_empty?}
                    navigate={language_path(@language, ~p"/community")}
                    class="text-xs font-medium text-primary hover:underline"
                  >
                    {gettext("Community gallery")}
                  </.link>
                </div>

                <div id="custom-request-list" phx-update="stream" class="space-y-2">
                  <div
                    id="custom-requests-empty"
                    class="hidden only:block rounded-2xl border border-dashed border-base-300 bg-base-200/30 px-4 py-6 text-center text-xs text-base-content/55"
                  >
                    {gettext("No custom stories yet. Create one above to get started.")}
                  </div>

                  <article
                    :for={{dom_id, request} <- @streams.requests}
                    id={dom_id}
                    class="rounded-2xl border border-base-300/70 bg-base-200/40 p-3.5 shadow-sm"
                  >
                    <div class="flex flex-wrap items-start justify-between gap-2">
                      <div class="min-w-0 flex-1 space-y-1.5">
                        <div class="flex flex-wrap items-center gap-1.5">
                          <span class="rounded-full bg-base-200 px-2 py-0.5 text-[0.68rem] font-semibold text-base-content/60">
                            {kind_label(request.kind)}
                          </span>
                          <span class="rounded-full bg-base-200 px-2 py-0.5 text-[0.68rem] font-semibold text-base-content/60">
                            {format_label(request.format)}
                          </span>
                          <span class="rounded-full bg-primary/10 px-2 py-0.5 text-[0.68rem] font-semibold text-primary">
                            {Languages.level_label(@language, request.hsk_level)}
                          </span>
                          <span class="rounded-full bg-base-200 px-2 py-0.5 text-[0.68rem] font-semibold text-base-content/60">
                            {gettext("≤ %{tokens} tokens", tokens: request.max_story_tokens)}
                          </span>
                          <span
                            id={"custom-request-status-#{request.id}"}
                            class={[
                              "inline-flex items-center gap-1 rounded-full text-[0.68rem] font-semibold",
                              status_badge_class(request.status)
                            ]}
                          >
                            <.icon
                              :if={request.status == "processing"}
                              name="hero-arrow-path"
                              class="size-3 animate-spin"
                            />
                            {status_label(request.status)}
                          </span>
                          <span
                            :if={request.kind != "known_words"}
                            class="text-[0.68rem] text-base-content/50"
                          >
                            {vocab_label(request.vocab_preference)}
                          </span>
                        </div>

                        <p
                          :if={request.title not in [nil, ""]}
                          id={"custom-request-title-#{request.id}"}
                          class="truncate text-sm font-semibold text-base-content"
                        >
                          {request.title}
                        </p>

                        <p
                          :if={request.kind == "prompt" && request.prompt not in [nil, ""]}
                          id={"custom-request-prompt-#{request.id}"}
                          class="line-clamp-2 text-xs leading-relaxed text-base-content/60"
                        >
                          {request.prompt}
                        </p>

                        <div
                          :if={request.kind == "known_words" && request.tag_ids not in [nil, []]}
                          class="flex flex-wrap items-center gap-1"
                        >
                          <span class="text-[0.68rem] text-base-content/50">
                            {gettext("Categories:")}
                          </span>
                          <span
                            :for={tag_id <- request.tag_ids}
                            class="rounded-md bg-primary/10 px-1.5 py-0.5 text-[0.68rem] font-medium text-primary"
                          >
                            {tag_name(@tag_options, tag_id)}
                          </span>
                        </div>

                        <div :if={request.kind == "word_list"} class="flex flex-wrap gap-1">
                          <span
                            :for={word <- Enum.take(request.word_list, 8)}
                            class="font-cjk rounded-md bg-base-100/70 px-1.5 py-0.5 text-[0.7rem] text-base-content/70 ring-1 ring-base-300/60"
                          >
                            {word}
                          </span>
                          <span
                            :if={length(request.word_list) > 8}
                            class="text-[0.7rem] text-base-content/45"
                          >
                            +{length(request.word_list) - 8}
                          </span>
                        </div>
                      </div>

                      <%= if request.status == "published" && request.story_id do %>
                        <.link
                          id={"custom-request-link-#{request.id}"}
                          navigate={language_path(@language, ~p"/stories/#{request.story_id}")}
                          class="inline-flex min-h-11 shrink-0 items-center gap-1 rounded-full bg-primary px-3.5 py-2 text-xs font-semibold text-primary-content shadow-sm transition-transform hover:brightness-105 active:scale-95"
                        >
                          {story_title(request) || gettext("Read story")}
                          <.icon name="hero-arrow-right" class="size-3.5" />
                        </.link>
                      <% end %>
                    </div>

                    <p
                      :if={request.status == "failed" && request.error not in [nil, ""]}
                      id={"custom-request-error-#{request.id}"}
                      class="mt-2 rounded-xl bg-error/10 px-2.5 py-2 text-xs leading-relaxed text-error"
                    >
                      {String.slice(request.error, 0, 400)}
                    </p>
                  </article>
                </div>
              </section>
          <% end %>
        <% else %>
          <section
            id="custom-terms-gate"
            class="rounded-3xl border border-primary/25 bg-gradient-to-br from-primary/10 via-base-200/60 to-base-200/40 p-4 shadow-sm sm:p-5"
          >
            <div class="flex items-start gap-3">
              <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/15 text-primary">
                <.icon name="hero-document-text" class="size-5" />
              </span>
              <div class="min-w-0 space-y-1">
                <h2 class="text-base font-semibold tracking-tight">
                  {gettext("Before you generate a custom story")}
                </h2>
                <p class="text-sm leading-relaxed text-base-content/70">
                  {gettext(
                    "Custom stories are generated with third-party AI services and shared to the community gallery. Please review and accept the custom-story Terms of Service first."
                  )}
                </p>
              </div>
            </div>

            <ul class="mt-4 space-y-1.5 pl-5 text-xs leading-relaxed text-base-content/65 list-disc">
              <li>
                {gettext("Do not include personal, private, or sensitive information in a word list.")}
              </li>
              <li>
                {gettext("Stories are AI-generated and automatically checked, not human-reviewed.")}
              </li>
              <li>
                {gettext(
                  "Submitted requests and resulting stories are stored and shown in the community gallery."
                )}
              </li>
            </ul>

            <.form
              for={%{}}
              id="custom-terms-form"
              phx-submit="accept_terms"
              class="mt-4 space-y-3 border-t border-base-300/60 pt-4"
            >
              <label class="flex cursor-pointer items-start gap-2.5 text-sm leading-relaxed text-base-content/80">
                <input
                  type="checkbox"
                  id="custom-terms-checkbox"
                  name="terms_accepted"
                  value="true"
                  required
                  class="mt-0.5 size-4 shrink-0 accent-primary"
                />
                <span>
                  {gettext("I have read and agree to the")}
                  <.link
                    id="custom-terms-link"
                    href={~p"/terms#custom-stories"}
                    target="_blank"
                    rel="noopener"
                    class="font-semibold text-primary underline underline-offset-2 hover:text-primary/80"
                  >
                    {gettext("Terms of Service, including the custom and community-generated story terms")}
                  </.link>.
                </span>
              </label>

              <button
                type="submit"
                id="custom-terms-accept"
                class="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-primary px-4 py-2.5 text-sm font-semibold text-primary-content shadow-sm transition-transform duration-150 hover:brightness-105 active:scale-95 sm:w-auto"
              >
                <.icon name="hero-check" class="size-4" />
                {gettext("Agree and continue")}
              </button>
            </.form>
          </section>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
