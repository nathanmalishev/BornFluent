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

  alias LanguageApp.Settings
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
        value: "dark",
        label: gettext("Dark"),
        subtitle: gettext("Low light"),
        swatch: "bg-neutral-800"
      },
      %{
        value: "warm",
        label: gettext("Warm"),
        subtitle: gettext("Paper"),
        swatch: "bg-amber-200"
      },
      %{
        value: "light",
        label: gettext("Light"),
        subtitle: gettext("Daylight"),
        swatch: "bg-stone-100"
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
    <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:settings}>
      <div id="settings-page" class="space-y-6 py-2">
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Preferences")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Settings")}</h1>
          <p class="text-sm text-base-content/70">
            {gettext("Tune how stories look and play while you read.")}
          </p>
        </header>

        <.form
          for={@form}
          id="settings-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-5"
        >
          <section class="space-y-2.5">
            <div class="space-y-0.5">
              <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
                {gettext("Display")}
              </h2>
              <p class="text-xs text-base-content/55">
                {gettext("How Chinese text and translations appear in the reader.")}
              </p>
            </div>

            <div class="space-y-4 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm">
              <div class="space-y-2">
                <p id="pinyin-mode-label" class="text-sm font-medium">
                  {gettext("Pinyin mode")}
                </p>
                <div
                  role="group"
                  aria-labelledby="pinyin-mode-label"
                  class="flex gap-2"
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

              <div class="grid gap-2 sm:grid-cols-2">
                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3">
                  <.input
                    field={@form[:show_english]}
                    type="checkbox"
                    id="show-english-input"
                    label={gettext("Show English by default")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Display English translations beneath each sentence.")}
                  </p>
                </div>
                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3">
                  <.input
                    field={@form[:tone_colors]}
                    type="checkbox"
                    id="tone-colors-input"
                    label={gettext("Tone colors")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Color pinyin syllables by tone (mā, má, mǎ, mà).")}
                  </p>
                </div>
                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3">
                  <.input
                    field={@form[:auto_scroll]}
                    type="checkbox"
                    id="auto-scroll-input"
                    label={gettext("Auto-scroll while playing")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Scroll the page to follow the highlighted word.")}
                  </p>
                </div>
                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3 sm:col-span-2">
                  <.input
                    field={@form[:continuous_reading]}
                    type="checkbox"
                    id="continuous-reading-input"
                    label={gettext("Read the whole story on one page")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "Show all chapters together instead of one chapter at a time, and play the audio straight through."
                    )}
                  </p>
                </div>
              </div>

              <div class="hidden">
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
            <div class="space-y-0.5">
              <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
                {gettext("Appearance")}
              </h2>
              <p class="text-xs text-base-content/55">
                {gettext("Choose a reading surface and text size that feels comfortable.")}
              </p>
            </div>

            <div class="space-y-4 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm">
              <div class="space-y-2">
                <p id="theme-label" class="text-sm font-medium">{gettext("Theme")}</p>
                <div role="group" aria-labelledby="theme-label" class="flex gap-2">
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

              <div class="space-y-2">
                <p id="font-size-label" class="text-sm font-medium">
                  {gettext("Font size")}
                </p>
                <div role="group" aria-labelledby="font-size-label" class="flex gap-2">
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
                    {gettext("Dark"), "dark"},
                    {gettext("Warm"), "warm"},
                    {gettext("Light"), "light"}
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
                id="traditional-note"
                class="flex items-center justify-between gap-3 rounded-xl border border-dashed border-base-300/80 bg-base-100/30 p-3"
              >
                <div class="min-w-0">
                  <p class="flex flex-wrap items-center gap-2 text-sm font-medium text-base-content/75">
                    {gettext("Traditional Chinese")}
                    <span class="inline-flex items-center rounded-full bg-base-300/60 px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider text-base-content/60">
                      {gettext("Phase 2")}
                    </span>
                  </p>
                  <p class="mt-0.5 text-xs leading-relaxed text-base-content/55">
                    {gettext(
                      "Simplified Chinese only for now. Traditional character display is coming later."
                    )}
                  </p>
                </div>
                <span
                  class="flex size-9 shrink-0 items-center justify-center rounded-full bg-base-300/50 text-base-content/40"
                  aria-hidden="true"
                >
                  <.icon name="hero-lock-closed" class="size-4" />
                </span>
              </div>
            </div>
          </section>

          <section class="space-y-2.5">
            <div class="space-y-0.5">
              <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
                {gettext("Playback")}
              </h2>
              <p class="text-xs text-base-content/55">
                {gettext("Control narration speed and shadow-reading pauses in the story reader.")}
              </p>
            </div>

            <div class="space-y-4 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm">
              <div class="flex items-center justify-between gap-3">
                <div class="min-w-0">
                  <p class="text-sm font-medium">{gettext("Audio speed")}</p>
                  <p class="text-xs text-base-content/55">
                    {gettext("Presets cover the most common listening speeds.")}
                  </p>
                </div>
                <span class="inline-flex shrink-0 items-center rounded-full bg-primary/10 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                  {speed_label(@form[:playback_speed].value)}
                </span>
              </div>

              <div class="grid grid-cols-3 gap-2 sm:grid-cols-6">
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

              <div class="space-y-3 border-t border-base-300/60 pt-4">
                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3">
                  <.input
                    field={@form[:shadow_reading]}
                    type="checkbox"
                    id="shadow-reading-input"
                    label={gettext("Shadow reading")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Pause after each sentence so you can read it aloud.")}
                  </p>
                </div>

                <div class="rounded-xl border border-base-300/60 bg-base-100/40 p-3">
                  <.input
                    field={@form[:repeat_sentence]}
                    type="checkbox"
                    id="repeat-sentence-input"
                    label={gettext("Repeat sentence")}
                    class="toggle toggle-primary"
                  />
                  <p class="text-xs leading-relaxed text-base-content/55">
                    {gettext("Play each sentence twice before moving on.")}
                  </p>
                </div>

                <div class="space-y-2">
                  <div class="flex items-center justify-between gap-3">
                    <div class="min-w-0">
                      <p class="text-sm font-medium">{gettext("Pause before repeating")}</p>
                      <p class="text-xs text-base-content/55">
                        {gettext("How long the player waits before replaying the sentence.")}
                      </p>
                    </div>
                    <span class="inline-flex shrink-0 items-center rounded-full bg-primary/10 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                      {pause_label(@form[:repeat_pause_seconds].value)}
                    </span>
                  </div>

                  <div class="grid grid-cols-3 gap-2 sm:grid-cols-5">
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

                <div class="space-y-2">
                  <div class="flex items-center justify-between gap-3">
                    <div class="min-w-0">
                      <p class="text-sm font-medium">{gettext("Pause after each sentence")}</p>
                      <p class="text-xs text-base-content/55">
                        {gettext("How long the player waits before continuing.")}
                      </p>
                    </div>
                    <span class="inline-flex shrink-0 items-center rounded-full bg-primary/10 px-2.5 py-1 text-sm font-semibold tabular-nums text-primary">
                      {pause_label(@form[:shadow_pause_seconds].value)}
                    </span>
                  </div>

                  <div class="grid grid-cols-3 gap-2 sm:grid-cols-5">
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
            </div>
          </section>

          <div id="settings-save" class="space-y-2 pt-1">
            <button
              type="submit"
              id="save-settings-button"
              phx-disable-with={gettext("Saving...")}
              class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl bg-primary px-4 py-3 text-sm font-semibold text-primary-content shadow-sm transition-all duration-150 hover:brightness-110 active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-check" class="size-5" />
              {gettext("Save settings")}
            </button>
            <p class="text-center text-xs text-base-content/50">
              {gettext("Saving applies your theme and reader preferences right away.")}
            </p>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
