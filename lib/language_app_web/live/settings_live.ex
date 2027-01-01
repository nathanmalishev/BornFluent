defmodule LanguageAppWeb.SettingsLive do
  @moduledoc """
  Settings (`/settings`), requires authentication.

  Polished mobile-first preferences screen over `LanguageApp.Settings`:
  pinyin mode, English visibility, tone colors, theme, font size, playback
  speed, and shadow-reading pauses. Option chips update the form state (and preview the theme via the
  `set-theme` event); the explicit Save button persists via
  `LanguageApp.Settings.update_user_settings/2`, flashes a confirmation, and
  pushes `set-theme` so the layout updates immediately.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.SettingsComponents

  alias LanguageApp.{Languages, Settings}
  alias LanguageAppWeb.ReaderHelpers

  @themes ~w(dark light warm)
  @preference_fields ~w(pinyin_mode theme font_size playback_speed shadow_pause_seconds repeat_pause_seconds)

  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    settings = Settings.get_user_settings(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Settings")
     |> assign(:noindex, true)
     |> assign(:settings, settings)
     |> assign(:pending, settings_params(settings))
     |> assign(:form, to_form(Settings.change_user_settings(settings)))
     |> assign(:language_options, language_options())
     |> assign(:pinyin_options, pinyin_options())
     |> assign(:theme_options, theme_options())
     |> assign(:font_size_options, font_size_options())
     |> assign(:speed_presets, speed_presets())
     |> assign(
       :shadow_pause_custom?,
       not ReaderHelpers.pause_preset?(settings.shadow_pause_seconds)
     )
     |> assign(
       :repeat_pause_custom?,
       not ReaderHelpers.pause_preset?(settings.repeat_pause_seconds)
     )
     |> assign(:shadow_pause_presets, shadow_pause_presets())
     |> assign(:repeat_pause_presets, repeat_pause_presets())}
  end

  def handle_event("set_language", %{"language" => code}, socket) do
    case Languages.get(code) do
      nil ->
        {:noreply, socket}

      language ->
        user = socket.assigns.current_user

        case Settings.update_user_settings(user.id, %{default_language: language.code()}) do
          {:ok, settings} ->
            session_language =
              socket.assigns[:session_language_code] || socket.assigns.language_code || "zh"

            if language.code() == (socket.assigns.language_code || "zh") and
                 language.code() == session_language do
              {:noreply,
               socket
               |> assign(:settings, settings)
               |> assign(
                 :pending,
                 Map.put(socket.assigns.pending, "default_language", language.code())
               )
               |> put_flash(:info, gettext("Study language updated."))}
            else
              # Always use the literal language-prefixed settings route so the
              # router's PutLanguageSession plug runs (including `zh`, whose
              # canonical routes are unprefixed) before the LiveView mounts.
              {:noreply, push_navigate(socket, to: "/#{language.code()}/settings", replace: true)}
            end

          {:error, _changeset} ->
            {:noreply,
             put_flash(socket, :error, gettext("Could not update your study language."))}
        end
    end
  end

  def handle_event("set_language", _params, socket), do: {:noreply, socket}

  def handle_event("validate", %{"user_settings" => params}, socket) do
    previous_theme = socket.assigns.pending["theme"]

    shadow_pause_custom? =
      case params["shadow_pause_seconds"] do
        nil -> socket.assigns.shadow_pause_custom?
        value -> socket.assigns.shadow_pause_custom? or not ReaderHelpers.pause_preset?(value)
      end

    repeat_pause_custom? =
      case params["repeat_pause_seconds"] do
        nil -> socket.assigns.repeat_pause_custom?
        value -> socket.assigns.repeat_pause_custom? or not ReaderHelpers.pause_preset?(value)
      end

    socket =
      socket
      |> assign(:pending, params)
      |> assign(:shadow_pause_custom?, shadow_pause_custom?)
      |> assign(:repeat_pause_custom?, repeat_pause_custom?)
      |> assign(
        :form,
        to_form(
          socket.assigns.settings
          |> Settings.change_user_settings(params)
          |> Map.put(:action, :validate)
        )
      )

    socket =
      if params["theme"] in @themes and params["theme"] != previous_theme do
        push_event(socket, "set-theme", %{theme: params["theme"]})
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event(
        "set_preference",
        %{"field" => "shadow_pause_seconds", "setting" => "custom"},
        socket
      ) do
    {:noreply, assign(socket, :shadow_pause_custom?, true)}
  end

  def handle_event(
        "set_preference",
        %{"field" => "repeat_pause_seconds", "setting" => "custom"},
        socket
      ) do
    {:noreply, assign(socket, :repeat_pause_custom?, true)}
  end

  def handle_event("set_preference", %{"field" => field, "setting" => value}, socket)
      when field in @preference_fields do
    pending = Map.put(socket.assigns.pending, field, value)

    shadow_pause_custom? =
      if field == "shadow_pause_seconds",
        do: false,
        else: socket.assigns.shadow_pause_custom?

    repeat_pause_custom? =
      if field == "repeat_pause_seconds",
        do: false,
        else: socket.assigns.repeat_pause_custom?

    socket =
      socket
      |> assign(:pending, pending)
      |> assign(:shadow_pause_custom?, shadow_pause_custom?)
      |> assign(:repeat_pause_custom?, repeat_pause_custom?)
      |> assign(
        :form,
        to_form(
          socket.assigns.settings
          |> Settings.change_user_settings(pending)
          |> Map.put(:action, :validate)
        )
      )

    socket =
      if field == "theme" and value in @themes do
        push_event(socket, "set-theme", %{theme: value})
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("set_preference", _params, socket), do: {:noreply, socket}

  def handle_event("save", %{"user_settings" => params}, socket) do
    user = socket.assigns.current_user

    case Settings.update_user_settings(user.id, params) do
      {:ok, settings} ->
        socket =
          socket
          |> assign(:settings, settings)
          |> assign(:pending, settings_params(settings))
          |> assign(
            :shadow_pause_custom?,
            not ReaderHelpers.pause_preset?(settings.shadow_pause_seconds)
          )
          |> assign(
            :repeat_pause_custom?,
            not ReaderHelpers.pause_preset?(settings.repeat_pause_seconds)
          )
          |> assign(:form, to_form(Settings.change_user_settings(settings)))
          |> push_event("set-theme", %{theme: settings.theme})
          |> put_flash(:info, gettext("Settings saved."))

        {:noreply, socket}

      {:error, changeset} ->
        shadow_pause_custom? =
          case params["shadow_pause_seconds"] do
            nil -> socket.assigns.shadow_pause_custom?
            value -> socket.assigns.shadow_pause_custom? or not ReaderHelpers.pause_preset?(value)
          end

        repeat_pause_custom? =
          case params["repeat_pause_seconds"] do
            nil -> socket.assigns.repeat_pause_custom?
            value -> socket.assigns.repeat_pause_custom? or not ReaderHelpers.pause_preset?(value)
          end

        socket =
          socket
          |> assign(:pending, params)
          |> assign(:shadow_pause_custom?, shadow_pause_custom?)
          |> assign(:repeat_pause_custom?, repeat_pause_custom?)
          |> assign(:form, to_form(changeset))

        {:noreply, socket}
    end
  end

  def handle_event("save", _params, socket), do: {:noreply, socket}

  defp settings_params(settings) do
    %{
      "default_language" => settings.default_language,
      "pinyin_mode" => settings.pinyin_mode,
      "show_english" => settings.show_english,
      "tone_colors" => settings.tone_colors,
      "theme" => settings.theme,
      "font_size" => settings.font_size,
      "playback_speed" => settings.playback_speed,
      "auto_scroll" => settings.auto_scroll,
      "continuous_reading" => settings.continuous_reading,
      "shadow_reading" => settings.shadow_reading,
      "shadow_pause_seconds" => settings.shadow_pause_seconds,
      "repeat_sentence" => settings.repeat_sentence,
      "repeat_pause_seconds" => settings.repeat_pause_seconds
    }
  end

  defp language_options do
    [
      %{
        code: "zh",
        label: "中文",
        name:
          Languages.level_label("zh", 1)
          |> String.replace(~r/\s*\d+$/, "")
          |> then(fn _ -> "Chinese" end),
        detail: gettext("HSK 1–9 · Pinyin, tones, tone guesser, numbers")
      },
      %{
        code: "ru",
        label: "Русский",
        name: "Russian",
        detail: gettext("CEFR A1–C2 · Stress marks, Russian audio")
      },
      %{
        code: "es",
        label: "Español",
        name: "Spanish",
        detail: gettext("CEFR A1–C2 · Listening games, Spanish audio")
      },
      %{
        code: "fr",
        label: "Français",
        name: "French",
        detail: gettext("CEFR A1–C2 · Listening games, French audio")
      }
    ]
  end

  defp pinyin_options do
    [
      %{
        value: "off",
        label: gettext("Off"),
        subtitle: gettext("No pinyin"),
        icon: "hero-eye-slash"
      },
      %{
        value: "smart",
        label: gettext("Smart"),
        subtitle: gettext("Tap to reveal"),
        icon: "hero-light-bulb"
      },
      %{
        value: "full",
        label: gettext("Full"),
        subtitle: gettext("Always shown"),
        icon: "hero-language"
      }
    ]
  end

  defp theme_options do
    [
      %{
        value: "light",
        label: gettext("White"),
        subtitle: gettext("Blush"),
        swatch: "bg-rose-100"
      },
      %{
        value: "warm",
        label: gettext("Warm"),
        subtitle: gettext("Paper"),
        swatch: "bg-amber-200"
      },
      %{
        value: "dark",
        label: gettext("Dark"),
        subtitle: gettext("Low light"),
        swatch: "bg-neutral-800"
      }
    ]
  end

  defp font_size_options do
    [
      %{value: "small", label: gettext("Small"), subtitle: gettext("Compact")},
      %{value: "medium", label: gettext("Medium"), subtitle: gettext("Default")},
      %{value: "large", label: gettext("Large"), subtitle: gettext("Comfortable")},
      %{value: "xlarge", label: gettext("XL"), subtitle: gettext("Largest")}
    ]
  end

  defp speed_presets do
    for value <- ["0.5", "0.75", "1.0", "1.25", "1.5", "2.0"] do
      %{
        value: value,
        label: speed_label(value),
        id: "playback-speed-preset-" <> String.replace(value, ".", "-")
      }
    end
  end

  defp shadow_pause_presets do
    for value <- ["2.0", "3.0", "5.0", "8.0"] do
      %{
        value: value,
        label: pause_label(value),
        id: "shadow-pause-preset-" <> String.replace(value, ".", "-")
      }
    end
  end

  defp repeat_pause_presets do
    for value <- ["2.0", "3.0", "5.0", "8.0"] do
      %{
        value: value,
        label: pause_label(value),
        id: "repeat-pause-preset-" <> String.replace(value, ".", "-")
      }
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:settings}
    >
      <div id="settings-page" class="space-y-6 py-2">
        <header class="space-y-1 px-1">
          <p class="text-[0.68rem] font-semibold uppercase tracking-[0.2em] text-primary">
            {gettext("Preferences")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Settings")}</h1>
          <p class="text-sm leading-relaxed text-base-content/55">
            {gettext("Reading, audio and display preferences.")}
          </p>
        </header>

        <section id="settings-language-section" class="space-y-2.5">
          <div class="space-y-0.5 px-1">
            <h2 class="text-[0.68rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
              {gettext("Study language")}
            </h2>
            <p class="text-xs leading-relaxed text-base-content/50">
              {gettext(
                "Choose what you are learning. This switches the app and saves your default language."
              )}
            </p>
          </div>
          <div
            role="group"
            aria-label={gettext("Study language")}
            class="grid grid-cols-1 gap-2 sm:grid-cols-2"
          >
            <button
              :for={option <- @language_options}
              type="button"
              id={"settings-language-#{option.code}"}
              phx-click="set_language"
              phx-value-language={option.code}
              aria-pressed={to_string(@language_code == option.code)}
              class={[
                "group flex min-h-20 flex-col justify-between rounded-2xl border p-3.5 text-left transition-all duration-150 active:scale-[0.99]",
                if(@language_code == option.code,
                  do: "border-primary/60 bg-primary/10 shadow-sm",
                  else: "border-base-300/60 bg-base-200/45 hover:border-primary/35 hover:bg-base-200"
                )
              ]}
            >
              <div class="flex w-full items-start justify-between gap-2">
                <div class="min-w-0">
                  <p class="text-base font-semibold leading-tight text-base-content">
                    {option.label}
                  </p>
                  <p class="mt-0.5 text-[0.7rem] font-medium uppercase tracking-[0.12em] text-base-content/45">
                    {option.name}
                  </p>
                </div>
                <span class={[
                  "flex size-5 shrink-0 items-center justify-center rounded-full border",
                  if(@language_code == option.code,
                    do: "border-primary bg-primary text-primary-content",
                    else: "border-base-300 bg-base-100 text-transparent"
                  )
                ]}>
                  <.icon name="hero-check" class="size-3" />
                </span>
              </div>
              <p class="mt-2 text-[0.7rem] leading-snug text-base-content/55">
                {option.detail}
              </p>
            </button>
          </div>
        </section>

        <.form
          for={@form}
          id="settings-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-6 pb-4"
        >
          <section class="space-y-2.5">
            <div class="space-y-0.5 px-1">
              <h2 class="text-[0.68rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                {gettext("Reading")}
              </h2>
              <p class="text-xs leading-relaxed text-base-content/50">
                {gettext("How target-language text and translations appear in the reader.")}
              </p>
            </div>

            <div class="divide-y divide-base-300/45 overflow-hidden rounded-3xl border border-base-300/55 bg-base-200/45 shadow-[0_1px_0_0_rgb(255_255_255/0.03)_inset,0_10px_30px_-24px_rgb(0_0_0/0.7)]">
              <div :if={@language_features[:reading_aid]} class="space-y-3 px-4 py-3.5">
                <div class="space-y-0.5">
                  <p id="pinyin-mode-label" class="text-[0.95rem] font-medium leading-snug">
                    {gettext("%{aid} mode",
                      aid: @language_features[:reading_aid_label] || "Reading aid"
                    )}
                  </p>
                  <p class="text-xs leading-relaxed text-base-content/50">
                    {gettext("Show pronunciation above characters as you read.")}
                  </p>
                </div>
                <div
                  role="group"
                  aria-labelledby="pinyin-mode-label"
                  class="flex w-full gap-1 rounded-2xl bg-base-300/55 p-1"
                >
                  <.option_chip
                    :for={option <- @pinyin_options}
                    id={"pinyin-mode-#{option.value}"}
                    field="pinyin_mode"
                    value={option.value}
                    label={option.label}
                    subtitle={option.subtitle}
                    icon={option.icon}
                    active={@form[:pinyin_mode].value == option.value}
                  />
                </div>
              </div>

              <.input
                field={@form[:show_english]}
                type="switch"
                id="show-english-input"
                label={gettext("Show English by default")}
                description={gettext("Display English translations beneath each sentence.")}
                icon="hero-document-text"
                tone="bg-sky-500/15 text-sky-500"
              />

              <.input
                :if={@language_features[:tones]}
                field={@form[:tone_colors]}
                type="switch"
                id="tone-colors-input"
                label={gettext("Tone colors")}
                description={gettext("Color pinyin syllables by tone (mā, má, mǎ, mà).")}
                icon="hero-swatch"
                tone="bg-violet-500/15 text-violet-500"
              />

              <.input
                field={@form[:auto_scroll]}
                type="switch"
                id="auto-scroll-input"
                label={gettext("Auto-scroll while playing")}
                description={gettext("Scroll the page to follow the highlighted word.")}
                icon="hero-arrow-path"
                tone="bg-emerald-500/15 text-emerald-500"
              />

              <.input
                field={@form[:continuous_reading]}
                type="switch"
                id="continuous-reading-input"
                label={gettext("Read the whole story on one page")}
                description={
                  gettext(
                    "Show all chapters together instead of one at a time, and play the audio straight through."
                  )
                }
                icon="hero-book-open"
                tone="bg-amber-500/15 text-amber-500"
              />

              <div :if={@language_features[:reading_aid]} class="hidden">
                <.input
                  field={@form[:pinyin_mode]}
                  type="select"
                  id="pinyin-mode-select"
                  options={[
                    {gettext("Off"), "off"},
                    {gettext("Smart"), "smart"},
                    {gettext("Full"), "full"}
                  ]}
                />
              </div>
            </div>
          </section>

          <section class="space-y-2.5">
            <div class="space-y-0.5 px-1">
              <h2 class="text-[0.68rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                {gettext("Appearance")}
              </h2>
              <p class="text-xs leading-relaxed text-base-content/50">
                {gettext("Choose a reading surface and text size that feels comfortable.")}
              </p>
            </div>

            <div class="divide-y divide-base-300/45 overflow-hidden rounded-3xl border border-base-300/55 bg-base-200/45 shadow-[0_1px_0_0_rgb(255_255_255/0.03)_inset,0_10px_30px_-24px_rgb(0_0_0/0.7)]">
              <div class="space-y-3 px-4 py-3.5">
                <p id="theme-label" class="text-[0.95rem] font-medium leading-snug">
                  {gettext("Theme")}
                </p>
                <div
                  role="group"
                  aria-labelledby="theme-label"
                  class="grid w-full grid-cols-3 gap-1 rounded-2xl bg-base-300/55 p-1"
                >
                  <.option_chip
                    :for={option <- @theme_options}
                    id={"theme-#{option.value}"}
                    field="theme"
                    value={option.value}
                    label={option.label}
                    subtitle={option.subtitle}
                    swatch={option.swatch}
                    active={@form[:theme].value == option.value}
                  />
                </div>
              </div>

              <div class="space-y-3 px-4 py-3.5">
                <p id="font-size-label" class="text-[0.95rem] font-medium leading-snug">
                  {gettext("Font size")}
                </p>
                <div
                  role="group"
                  aria-labelledby="font-size-label"
                  class="flex w-full gap-1 rounded-2xl bg-base-300/55 p-1"
                >
                  <.option_chip
                    :for={option <- @font_size_options}
                    id={"font-size-#{option.value}"}
                    field="font_size"
                    value={option.value}
                    label={option.label}
                    subtitle={option.subtitle}
                    active={@form[:font_size].value == option.value}
                  />
                </div>
              </div>

              <div class="hidden">
                <.input
                  field={@form[:theme]}
                  type="select"
                  id="theme-select"
                  options={[
                    {gettext("White"), "light"},
                    {gettext("Warm"), "warm"},
                    {gettext("Dark"), "dark"}
                  ]}
                />
              </div>
              <div class="hidden">
                <.input
                  field={@form[:font_size]}
                  type="select"
                  id="font-size-select"
                  options={[
                    {gettext("Small"), "small"},
                    {gettext("Medium"), "medium"},
                    {gettext("Large"), "large"},
                    {gettext("Extra large"), "xlarge"}
                  ]}
                />
              </div>

              <div
                :if={@language_code == "zh"}
                id="traditional-note"
                class="flex items-center gap-3 px-4 py-3.5 opacity-75"
              >
                <span
                  class="flex size-9 shrink-0 items-center justify-center rounded-[0.7rem] bg-base-300/70 text-base-content/50"
                  aria-hidden="true"
                >
                  <.icon name="hero-language" class="size-[1.15rem]" />
                </span>
                <div class="min-w-0 flex-1">
                  <p class="flex flex-wrap items-center gap-2 text-[0.95rem] font-medium leading-snug">
                    {gettext("Traditional Chinese")}
                    <span class="inline-flex items-center rounded-full bg-base-300/70 px-2 py-0.5 text-[0.6rem] font-semibold uppercase tracking-wider text-base-content/50">
                      {gettext("Phase 2")}
                    </span>
                  </p>
                  <p class="mt-0.5 text-xs leading-relaxed text-base-content/45">
                    {gettext(
                      "Simplified Chinese only for now. Traditional character display is coming later."
                    )}
                  </p>
                </div>
                <.icon name="hero-lock-closed" class="size-4 shrink-0 text-base-content/35" />
              </div>
            </div>
          </section>

          <section class="space-y-2.5">
            <div class="space-y-0.5 px-1">
              <h2 class="text-[0.68rem] font-semibold uppercase tracking-[0.16em] text-base-content/45">
                {gettext("Playback")}
              </h2>
              <p class="text-xs leading-relaxed text-base-content/50">
                {gettext("Control narration speed and shadow-reading pauses in the story reader.")}
              </p>
            </div>

            <div class="divide-y divide-base-300/45 overflow-hidden rounded-3xl border border-base-300/55 bg-base-200/45 shadow-[0_1px_0_0_rgb(255_255_255/0.03)_inset,0_10px_30px_-24px_rgb(0_0_0/0.7)]">
              <div class="space-y-3 px-4 py-3.5">
                <div class="flex items-start justify-between gap-3">
                  <div class="min-w-0">
                    <p class="text-[0.95rem] font-medium leading-snug">{gettext("Audio speed")}</p>
                    <p class="mt-0.5 text-xs leading-relaxed text-base-content/50">
                      {gettext("Presets cover the most common listening speeds.")}
                    </p>
                  </div>
                  <span class="inline-flex shrink-0 items-center rounded-full bg-primary/15 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                    {speed_label(@form[:playback_speed].value)}
                  </span>
                </div>

                <div
                  role="presentation"
                  class="grid w-full grid-cols-3 gap-1 rounded-2xl bg-base-300/55 p-1 sm:grid-cols-6"
                >
                  <.option_chip
                    :for={preset <- @speed_presets}
                    id={preset.id}
                    field="playback_speed"
                    value={preset.value}
                    label={preset.label}
                    active={speed_active?(@form[:playback_speed].value, preset.value)}
                  />
                </div>

                <.input
                  field={@form[:playback_speed]}
                  type="number"
                  id="playback-speed"
                  label={gettext("Custom speed (0.5–2.0)")}
                  min="0.5"
                  max="2"
                  step="0.25"
                  inputmode="decimal"
                  class="w-full input bg-base-100/60 font-medium tabular-nums"
                />
              </div>

              <.input
                field={@form[:shadow_reading]}
                type="switch"
                id="shadow-reading-input"
                label={gettext("Shadow reading")}
                description={gettext("Pause after each sentence so you can read it aloud.")}
                icon="hero-speaker-wave"
                tone="bg-primary/15 text-primary"
              />

              <.input
                field={@form[:repeat_sentence]}
                type="switch"
                id="repeat-sentence-input"
                label={gettext("Repeat sentence")}
                description={gettext("Play each sentence twice before moving on.")}
                icon="hero-forward"
                tone="bg-sky-500/15 text-sky-500"
              />

              <div class="space-y-3 px-4 py-3.5">
                <div class="flex items-start justify-between gap-3">
                  <div class="min-w-0">
                    <p class="text-[0.95rem] font-medium leading-snug">
                      {gettext("Pause before repeating")}
                    </p>
                    <p class="mt-0.5 text-xs leading-relaxed text-base-content/50">
                      {gettext("How long the player waits before replaying the sentence.")}
                    </p>
                  </div>
                  <span class="inline-flex shrink-0 items-center rounded-full bg-primary/15 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                    {pause_label(@form[:repeat_pause_seconds].value)}
                  </span>
                </div>

                <div
                  role="presentation"
                  class="grid w-full grid-cols-3 gap-1 rounded-2xl bg-base-300/55 p-1 sm:grid-cols-5"
                >
                  <.option_chip
                    :for={preset <- @repeat_pause_presets}
                    id={preset.id}
                    field="repeat_pause_seconds"
                    value={preset.value}
                    label={preset.label}
                    active={
                      not @repeat_pause_custom? and
                        pause_active?(@form[:repeat_pause_seconds].value, preset.value)
                    }
                  />
                  <.option_chip
                    id="repeat-pause-preset-custom"
                    field="repeat_pause_seconds"
                    value="custom"
                    label={gettext("Custom")}
                    active={@repeat_pause_custom?}
                  />
                </div>

                <input
                  :if={not @repeat_pause_custom?}
                  type="hidden"
                  id="repeat-pause-hidden"
                  name="user_settings[repeat_pause_seconds]"
                  value={@form[:repeat_pause_seconds].value}
                />

                <.input
                  :if={@repeat_pause_custom?}
                  field={@form[:repeat_pause_seconds]}
                  type="number"
                  id="repeat-pause-seconds"
                  label={gettext("Custom pause (1–30 seconds)")}
                  min="1"
                  max="30"
                  step="any"
                  inputmode="decimal"
                  class="w-full input bg-base-100/60 font-medium tabular-nums"
                />
              </div>

              <div class="space-y-3 px-4 py-3.5">
                <div class="flex items-start justify-between gap-3">
                  <div class="min-w-0">
                    <p class="text-[0.95rem] font-medium leading-snug">
                      {gettext("Pause after each sentence")}
                    </p>
                    <p class="mt-0.5 text-xs leading-relaxed text-base-content/50">
                      {gettext("How long the player waits before continuing.")}
                    </p>
                  </div>
                  <span class="inline-flex shrink-0 items-center rounded-full bg-primary/15 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                    {pause_label(@form[:shadow_pause_seconds].value)}
                  </span>
                </div>

                <div
                  role="presentation"
                  class="grid w-full grid-cols-3 gap-1 rounded-2xl bg-base-300/55 p-1 sm:grid-cols-5"
                >
                  <.option_chip
                    :for={preset <- @shadow_pause_presets}
                    id={preset.id}
                    field="shadow_pause_seconds"
                    value={preset.value}
                    label={preset.label}
                    active={
                      not @shadow_pause_custom? and
                        pause_active?(@form[:shadow_pause_seconds].value, preset.value)
                    }
                  />
                  <.option_chip
                    id="shadow-pause-preset-custom"
                    field="shadow_pause_seconds"
                    value="custom"
                    label={gettext("Custom")}
                    active={@shadow_pause_custom?}
                  />
                </div>

                <input
                  :if={not @shadow_pause_custom?}
                  type="hidden"
                  id="shadow-pause-hidden"
                  name="user_settings[shadow_pause_seconds]"
                  value={@form[:shadow_pause_seconds].value}
                />

                <.input
                  :if={@shadow_pause_custom?}
                  field={@form[:shadow_pause_seconds]}
                  type="number"
                  id="shadow-pause-seconds"
                  label={gettext("Custom pause (1–30 seconds)")}
                  min="1"
                  max="30"
                  step="any"
                  inputmode="decimal"
                  class="w-full input bg-base-100/60 font-medium tabular-nums"
                />
              </div>
            </div>
          </section>

          <div id="settings-save" class="space-y-2 px-1 pt-0.5">
            <button
              type="submit"
              id="save-settings-button"
              phx-disable-with={gettext("Saving...")}
              class="flex min-h-[3.25rem] w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-[0.95rem] font-semibold text-primary-content shadow-lg shadow-primary/20 transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary disabled:opacity-60"
            >
              <.icon name="hero-check" class="size-5" />
              {gettext("Save settings")}
            </button>
            <p class="text-center text-[0.7rem] text-base-content/45">
              {gettext("Saving applies your theme and reader preferences right away.")}
            </p>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
