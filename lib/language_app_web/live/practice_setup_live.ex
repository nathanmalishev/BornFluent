defmodule LanguageAppWeb.PracticeSetupLive do
  @moduledoc """
  Practice setup (`/practice/setup`), authenticated.

  Holds the controls that are too expensive to keep on the mobile practice
  screen: mode (words/sentences), HSK level, the full item picker, and
  microphone setup. Selection state is URL driven (`mode`, `level`, `id`), so
  refreshing or returning from the microphone picker restores the same setup.
  Tapping an item navigates straight back to `/practice` ready to record.
  """

  use LanguageAppWeb, :live_view

  alias LanguageApp.Library.Sentence
  alias LanguageApp.Practice
  alias LanguageApp.Settings

  @levels 1..9
  @url_param_keys ~w(mode level id)

  @impl true
  def mount(_params, _session, %{assigns: %{language_features: %{assessment: false}}} = socket) do
    {:ok,
     socket
     |> put_flash(
       :error,
       gettext("Pronunciation practice is not available for this language yet.")
     )
     |> redirect(to: language_home_path(socket.assigns.language))}
  end

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    settings = Settings.get_user_settings(user.id)

    socket =
      socket
      |> assign(:page_title, "Practice setup")
      |> assign(:noindex, true)
      |> assign(:settings, settings)
      |> assign(:levels, Enum.to_list(@levels))
      |> assign(:mode, "words")
      |> assign(:level, 1)
      |> assign(:items, [])
      |> assign(:current_item, nil)
      |> assign(:current_index, 0)
      |> assign(:item_count, 0)
      |> assign(:assessment_enabled?, Practice.assessment_enabled?())

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    mode = parse_mode(params["mode"])
    level = parse_level(params["level"])
    items = load_items(mode, level)
    index = resolve_index(items, parse_int(params["id"]))
    current_item = if is_integer(index), do: Enum.at(items, index), else: nil

    expected =
      %{"mode" => mode, "level" => to_string(level)}
      |> maybe_put("id", current_item && to_string(current_item.id))

    socket =
      socket
      |> assign(:mode, mode)
      |> assign(:level, level)
      |> assign(:items, items)
      |> assign(:current_item, current_item)
      |> assign(:current_index, index || 0)
      |> assign(:item_count, length(items))

    if canonical_params_match?(params, expected) or not connected?(socket) do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to: setup_path(mode, level, current_item && current_item.id),
         replace: true
       )}
    end
  end

  @impl true
  def handle_event("select_mode", %{"mode" => mode}, socket)
      when mode in ["words", "sentences"] do
    items = load_items(mode, socket.assigns.level)

    {:noreply, push_patch(socket, to: setup_path(mode, socket.assigns.level, first_id(items)))}
  end

  def handle_event("select_mode", _params, socket), do: {:noreply, socket}

  def handle_event("select_level", %{"level" => level}, socket) do
    case parse_level_param(level) do
      nil ->
        {:noreply, socket}

      parsed ->
        items = load_items(socket.assigns.mode, parsed)

        {:noreply,
         push_patch(socket, to: setup_path(socket.assigns.mode, parsed, first_id(items)))}
    end
  end

  def handle_event("select_level", _params, socket), do: {:noreply, socket}

  def handle_event("select_item", %{"id" => id}, socket) do
    case parse_int(id) do
      nil ->
        {:noreply, socket}

      item_id ->
        if Enum.any?(socket.assigns.items, &(&1.id == item_id)) do
          {:noreply,
           push_patch(
             socket,
             to: setup_path(socket.assigns.mode, socket.assigns.level, item_id)
           )}
        else
          {:noreply, socket}
        end
    end
  end

  def handle_event("select_item", _params, socket), do: {:noreply, socket}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:practice}
      hide_footer
      main_class="mx-auto w-full max-w-2xl flex-1 px-3 pb-28 pt-2 sm:px-6 sm:pt-4"
    >
      <div
        id="practice-setup-page"
        data-mode={@mode}
        data-level={@level}
        class="space-y-3"
      >
        <header class="flex items-center justify-between gap-2">
          <div class="min-w-0">
            <p class="text-[0.68rem] font-semibold uppercase tracking-[0.18em] text-primary">
              {gettext("Speaking")}
            </p>
            <h1 class="truncate text-xl font-semibold tracking-tight">
              {gettext("Practice setup")}
            </h1>
          </div>
          <.link
            id="practice-setup-back-link"
            navigate={practice_path(@mode, @level, current_item_id(@current_item))}
            class="inline-flex min-h-10 shrink-0 items-center gap-1 rounded-full border border-base-300 bg-base-100 px-3 text-sm font-semibold text-base-content/75 transition-colors hover:bg-base-200"
          >
            <.icon name="hero-arrow-left" class="size-4" />
            {gettext("Practice")}
          </.link>
        </header>

        <section
          id="practice-mic-setup"
          phx-hook=".PracticeMicSetup"
          phx-update="ignore"
          class="space-y-2 rounded-2xl border border-base-300/70 bg-base-100 p-3 shadow-sm"
        >
          <div class="flex items-center justify-between gap-2">
            <label for="practice-mic-select" class="text-sm font-semibold text-base-content/85">
              {gettext("Microphone")}
            </label>
            <button
              id="practice-mic-test-button"
              type="button"
              class="inline-flex min-h-9 items-center gap-1.5 rounded-full border border-primary/35 bg-primary/10 px-3 text-xs font-semibold text-primary transition-colors hover:bg-primary/15 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <.icon name="hero-speaker-wave" class="size-4" />
              {gettext("Test")}
            </button>
          </div>

          <select
            id="practice-mic-select"
            class="min-h-10 w-full rounded-xl border border-base-300 bg-base-100 px-2.5 py-1 text-sm font-medium text-base-content"
            aria-label={gettext("Choose microphone input device")}
          >
            <option value="">{gettext("Default microphone")}</option>
          </select>

          <div
            id="practice-mic-level"
            class="h-1.5 w-full overflow-hidden rounded-full bg-base-200"
            aria-hidden="true"
          >
            <div
              id="practice-mic-level-bar"
              class="h-full w-0 rounded-full bg-primary transition-[width] duration-75"
            >
            </div>
          </div>

          <p
            id="practice-mic-setup-status"
            class="text-xs leading-snug text-base-content/60"
            aria-live="polite"
          >
            {gettext("Saved on this device. Recording on the practice page uses this microphone.")}
          </p>

          <p class="text-[11px] leading-snug text-base-content/45">
            {gettext(
              "Recording is sent to our scoring processor (TonePerfect) for scoring; we do not store the audio on our servers. TonePerfect deletes audio after scoring and keeps results up to 24 hours for retries. We store scores, syllable feedback, and attempt metadata for your practice progress."
            )}
          </p>
        </section>

        <script :type={Phoenix.LiveView.ColocatedHook} name=".PracticeMicSetup">
          export default {
            mounted() {
              this.select = this.el.querySelector("#practice-mic-select")
              this.levelBar = this.el.querySelector("#practice-mic-level-bar")
              this.statusEl = this.el.querySelector("#practice-mic-setup-status")
              this.testButton = this.el.querySelector("#practice-mic-test-button")
              this.stream = null
              this.audioContext = null
              this.analyser = null
              this.meterData = null
              this.timer = null
              this.testing = false
              this.pending = false
              this.isDestroyed = false
              this.testToken = 0
              this.deviceId = ""

              try {
                this.deviceId = window.localStorage.getItem("practice_mic_device_id") || ""
              } catch (_error) {
                this.deviceId = ""
              }

              this.onChange = () => {
                this.deviceId = this.select ? this.select.value || "" : ""

                try {
                  if (this.deviceId) {
                    window.localStorage.setItem("practice_mic_device_id", this.deviceId)
                  } else {
                    window.localStorage.removeItem("practice_mic_device_id")
                  }
                } catch (_error) {
                  // ignore storage failures
                }

                if (this.testing) {
                  this.stopTest()
                  this.startTest()
                }
              }

              this.onTest = () => {
                if (this.testing || this.pending) this.stopTest()
                else this.startTest()
              }

              this.onDeviceChange = () => this.refreshDevices()

              if (this.select) this.select.addEventListener("change", this.onChange)
              if (this.testButton) this.testButton.addEventListener("click", this.onTest)

              if (navigator.mediaDevices && navigator.mediaDevices.addEventListener) {
                navigator.mediaDevices.addEventListener("devicechange", this.onDeviceChange)
              }

              this.refreshDevices()
            },

            destroyed() {
              this.isDestroyed = true
              this.stopTest()
              if (this.select) this.select.removeEventListener("change", this.onChange)
              if (this.testButton) this.testButton.removeEventListener("click", this.onTest)
              if (navigator.mediaDevices && navigator.mediaDevices.removeEventListener) {
                navigator.mediaDevices.removeEventListener("devicechange", this.onDeviceChange)
              }
            },

            async refreshDevices() {
              if (!this.select || !navigator.mediaDevices || !navigator.mediaDevices.enumerateDevices) {
                return
              }

              try {
                const devices = await navigator.mediaDevices.enumerateDevices()
                const inputs = devices.filter((device) => device.kind === "audioinput")
                const saved = this.deviceId || ""
                const hasSaved = saved && inputs.some((device) => device.deviceId === saved)

                const options = inputs.map((device, index) => {
                  const label = device.label || `Microphone ${index + 1}`
                  const value = this.escapeAttr(device.deviceId || "")
                  return `<option value="${value}">${this.escapeHtml(label)}</option>`
                })

                // Before permission is granted browsers may omit labels/device IDs.
                // Keep an explicitly saved preference visible and resettable instead
                // of silently dropping it from both the UI and localStorage.
                if (saved && !hasSaved) {
                  options.unshift(
                    `<option value="${this.escapeAttr(saved)}">Saved microphone</option>`
                  )
                }

                this.select.innerHTML =
                  '<option value="">Default microphone</option>' + options.join("")

                this.select.value = saved || ""
              } catch (_error) {
                // keep the default microphone option when enumeration is unavailable
              }
            },

            async startTest() {
              if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
                this.setStatus("Microphone access is not available in this browser.")
                return
              }

              if (window.isSecureContext === false) {
                this.setStatus("Microphone access requires HTTPS or localhost.")
                return
              }

              const token = ++this.testToken
              this.pending = true
              if (this.testButton) this.testButton.textContent = "Stop"

              const baseConstraints = {
                channelCount: 1,
                echoCancellation: false,
                noiseSuppression: false,
                autoGainControl: true,
              }
              const requestedDeviceId = this.deviceId || ""
              const constraints = requestedDeviceId
                ? {...baseConstraints, deviceId: {exact: requestedDeviceId}}
                : baseConstraints

              let stream
              try {
                stream = await navigator.mediaDevices.getUserMedia({audio: constraints})
              } catch (error) {
                if (token !== this.testToken || this.isDestroyed) return

                if (
                  requestedDeviceId &&
                  ["OverconstrainedError", "NotFoundError", "DevicesNotFoundError"].includes(error && error.name)
                ) {
                  try {
                    stream = await navigator.mediaDevices.getUserMedia({audio: baseConstraints})
                  } catch (_fallbackError) {
                    if (token !== this.testToken || this.isDestroyed) return
                    this.pending = false
                    if (this.testButton) this.testButton.textContent = "Test"
                    this.setStatus("Could not access a microphone — choose another input and try again.")
                    return
                  }

                  if (token !== this.testToken || this.isDestroyed) {
                    this.stopStream(stream)
                    return
                  }

                  this.deviceId = ""
                  try {
                    window.localStorage.removeItem("practice_mic_device_id")
                  } catch (_error) {
                    // ignore storage failures
                  }
                  this.refreshDevices()
                  this.setStatus("Saved microphone was unavailable — using the default microphone.")
                } else {
                  this.pending = false
                  if (this.testButton) this.testButton.textContent = "Test"
                  this.setStatus("Could not access that microphone — choose another input and try again.")
                  return
                }
              }

              if (token !== this.testToken || this.isDestroyed) {
                this.stopStream(stream)
                return
              }

              this.stream = stream
              this.pending = false
              this.testing = true
              if (this.testButton) this.testButton.textContent = "Stop"
              this.setStatus("Testing microphone — say something.")

              this.refreshDevices()

              const AudioCtx = window.AudioContext || window.webkitAudioContext
              if (!AudioCtx) {
                this.setStatus("Microphone is active.")
                return
              }

              try {
                this.audioContext = new AudioCtx()
                const source = this.audioContext.createMediaStreamSource(this.stream)
                this.analyser = this.audioContext.createAnalyser()
                this.analyser.fftSize = 512
                source.connect(this.analyser)
                this.meterData = new Float32Array(this.analyser.fftSize)
                this.timer = setInterval(() => this.sampleMeter(), 80)

                if (this.audioContext.state === "suspended") {
                  const resume = this.audioContext.resume()
                  if (resume && typeof resume.catch === "function") resume.catch(() => {})
                }
              } catch (_error) {
                this.setStatus("Microphone is active.")
              }
            },

            sampleMeter() {
              if (!this.analyser || !this.meterData) return
              this.analyser.getFloatTimeDomainData(this.meterData)

              let sum = 0
              for (let i = 0; i < this.meterData.length; i++) {
                const value = this.meterData[i]
                sum += value * value
              }

              const rms = Math.sqrt(sum / this.meterData.length)
              const width = Math.min(100, Math.round(Math.sqrt(Math.max(rms, 0)) * 220))
              if (this.levelBar) this.levelBar.style.width = `${width}%`
            },

            stopTest() {
              this.testToken += 1
              this.testing = false
              this.pending = false
              if (this.timer) {
                clearInterval(this.timer)
                this.timer = null
              }
              if (this.levelBar) this.levelBar.style.width = "0%"
              if (this.analyser) {
                try {
                  this.analyser.disconnect()
                } catch (_error) {
                  // ignore
                }
                this.analyser = null
              }
              if (this.audioContext) {
                const closePromise = this.audioContext.close()
                if (closePromise && typeof closePromise.catch === "function") closePromise.catch(() => {})
                this.audioContext = null
              }
              this.stopStream(this.stream)
              this.stream = null
              if (this.testButton) this.testButton.textContent = "Test"
              this.setStatus("Saved on this device. Recording on the practice page uses this microphone.")
            },

            stopStream(stream) {
              if (!stream) return
              stream.getTracks().forEach((track) => {
                try {
                  track.stop()
                } catch (_error) {
                  // ignore
                }
              })
            },

            setStatus(text) {
              if (this.statusEl) this.statusEl.textContent = text
            },

            escapeAttr(value) {
              return this.escapeHtml(value)
            },

            escapeHtml(value) {
              return String(value == null ? "" : value)
                .replace(/&/g, "&amp;")
                .replace(/</g, "&lt;")
                .replace(/>/g, "&gt;")
                .replace(/"/g, "&quot;")
                .replace(/'/g, "&#39;")
            },
          }
        </script>

        <div
          id="practice-mode-tabs"
          role="tablist"
          aria-label={gettext("Practice mode")}
          class="flex gap-1 rounded-full border border-base-300/70 bg-base-200/60 p-1"
        >
          <button
            id="practice-mode-words"
            type="button"
            role="tab"
            aria-selected={to_string(@mode == "words")}
            phx-click="select_mode"
            phx-value-mode="words"
            class={mode_button_class(@mode == "words")}
          >
            {gettext("Words")}
          </button>
          <button
            id="practice-mode-sentences"
            type="button"
            role="tab"
            aria-selected={to_string(@mode == "sentences")}
            phx-click="select_mode"
            phx-value-mode="sentences"
            class={mode_button_class(@mode == "sentences")}
          >
            {gettext("Sentences")}
          </button>
        </div>

        <div
          id="practice-level-filters"
          class="flex items-center gap-1.5 overflow-x-auto pb-1 [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
          role="group"
          aria-label={gettext("HSK level")}
        >
          <button
            :for={level <- @levels}
            id={"practice-level-#{level}"}
            type="button"
            aria-pressed={to_string(@level == level)}
            phx-click="select_level"
            phx-value-level={level}
            class={level_button_class(@level == level)}
          >
            HSK {level}
          </button>
        </div>

        <section class="space-y-2">
          <div class="flex items-center justify-between gap-2 px-1">
            <h2 class="text-sm font-semibold text-base-content/85">
              {if @mode == "words",
                do: gettext("Choose a word"),
                else: gettext("Choose a sentence")}
            </h2>
            <span class="text-xs tabular-nums text-base-content/50">{@item_count}</span>
          </div>

          <div :if={@item_count > 0} id="practice-item-list" class="grid gap-1.5">
            <%= for {item, index} <- Enum.with_index(@items) do %>
              <.link
                id={"practice-item-#{item.id}"}
                navigate={practice_path(@mode, @level, item.id)}
                aria-current={if(index == @current_index, do: "true", else: "false")}
                class={[
                  "flex min-h-12 items-center justify-between gap-3 rounded-xl border px-3 py-2 text-left transition-colors",
                  if(index == @current_index,
                    do: "border-primary/40 bg-primary/10 text-primary",
                    else: "border-base-300/70 bg-base-100 text-base-content/75 hover:bg-base-200"
                  )
                ]}
              >
                <%= if @mode == "words" do %>
                  <span class="min-w-0 flex-1">
                    <span class="font-cjk text-lg font-semibold leading-tight">{item.simplified}</span>
                    <span class="ml-2 text-sm font-medium">{item.pinyin}</span>
                    <span
                      :if={@settings.show_english and definitions_text(item.definitions) != ""}
                      class="mt-0.5 block truncate text-xs text-base-content/55"
                    >
                      {definitions_text(item.definitions)}
                    </span>
                  </span>
                  <span class="shrink-0 text-[0.68rem] font-semibold uppercase tracking-wide text-base-content/45">
                    HSK {item.hsk_level}
                  </span>
                <% else %>
                  <span class="min-w-0 flex-1 truncate font-cjk text-base font-medium leading-snug">
                    {item.zh_text}
                  </span>
                  <span class="shrink-0 text-[0.68rem] text-base-content/45">
                    Ch. {sentence_chapter_position(item)}
                  </span>
                <% end %>
              </.link>
            <% end %>
          </div>

          <div
            :if={@item_count == 0}
            id={if @mode == "words", do: "practice-empty", else: "practice-empty-sentences"}
            class="rounded-2xl border border-dashed border-base-300/80 bg-base-200/30 px-4 py-8 text-center text-sm text-base-content/60"
          >
            {if @mode == "words",
              do: gettext("No practice words for HSK %{level} yet.", level: @level),
              else: gettext("No practice sentences for HSK %{level} yet.", level: @level)}
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  ## Data

  defp load_items("words", level), do: Practice.list_practice_words(level)
  defp load_items("sentences", level), do: Practice.list_practice_sentences(level)
  defp load_items(_, _level), do: []

  defp resolve_index([], _id), do: nil

  defp resolve_index(items, id) when is_integer(id) do
    case Enum.find_index(items, &(&1.id == id)) do
      nil -> 0
      index -> index
    end
  end

  defp resolve_index(_items, _id), do: 0

  defp first_id([%{id: id} | _]), do: id
  defp first_id(_), do: nil

  ## Paths / params

  defp practice_path(mode, level, item_id) do
    query =
      [mode: mode, level: level, id: item_id]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    if query == "", do: scoped_path("/practice"), else: scoped_path("/practice?" <> query)
  end

  defp setup_path(mode, level, item_id) do
    query =
      [mode: mode, level: level, id: item_id]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    if query == "",
      do: scoped_path("/practice/setup"),
      else: scoped_path("/practice/setup?" <> query)
  end

  defp canonical_params_match?(params, expected) do
    normalized =
      params
      |> Map.take(@url_param_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    normalized == expected and
      Enum.all?(Map.keys(params), &(&1 in ["language" | @url_param_keys]))
  end

  defp maybe_put(map, _key, value) when value in [nil, ""], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp parse_mode("sentences"), do: "sentences"
  defp parse_mode(_), do: "words"

  defp parse_level(level) when is_integer(level) and level in @levels, do: level
  defp parse_level(level), do: parse_level_param(level) || 1

  defp parse_level_param(level) when is_integer(level) and level in @levels, do: level

  defp parse_level_param(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {parsed, ""} when parsed in @levels -> parsed
      _ -> nil
    end
  end

  defp parse_level_param(_), do: nil

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp current_item_id(%{id: id}), do: id
  defp current_item_id(_), do: nil

  ## View helpers

  defp level_button_class(true),
    do:
      "min-h-8 shrink-0 whitespace-nowrap rounded-full bg-primary px-3 py-1 text-xs font-semibold text-primary-content transition-colors"

  defp level_button_class(false),
    do:
      "min-h-8 shrink-0 whitespace-nowrap rounded-full border border-base-300/70 bg-base-100 px-3 py-1 text-xs font-medium text-base-content/70 transition-colors hover:bg-base-200"

  defp mode_button_class(true),
    do:
      "min-h-9 flex-1 rounded-full bg-base-100 px-3 py-1.5 text-sm font-semibold text-base-content shadow-sm"

  defp mode_button_class(false),
    do:
      "min-h-9 flex-1 rounded-full px-3 py-1.5 text-sm font-medium text-base-content/60 transition-colors hover:text-base-content"

  defp definitions_text(definitions) when is_list(definitions) do
    definitions
    |> Enum.map(&definition_label/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" · ")
  end

  defp definitions_text(%{} = definitions), do: definitions_text(Map.values(definitions))
  defp definitions_text(_), do: ""

  defp definition_label(definition) when is_binary(definition), do: String.trim(definition)
  defp definition_label(definition) when is_map(definition), do: definitions_text(definition)
  defp definition_label(_), do: ""

  defp sentence_chapter_position(%Sentence{chapter: %{position: position}})
       when is_integer(position) do
    position + 1
  end

  defp sentence_chapter_position(_), do: 1
end
