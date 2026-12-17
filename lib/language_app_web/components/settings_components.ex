defmodule LanguageAppWeb.SettingsComponents do
  @moduledoc """
  Presentational components and helpers for the settings screen.

  Preference options render as tappable chips that fire the `set_preference`
  LiveView event (`phx-value-field` / `phx-value-value`), while the hidden
  selects keep named form fields for native form submission.
  """

  use LanguageAppWeb, :html

  @doc """
  Renders a tappable segmented option chip.

  `active` controls the highlighted state and `aria-pressed`. Optional
  `subtitle`, `icon`, and `swatch` (Tailwind background class) add context.
  """
  attr :id, :string, required: true
  attr :field, :string, required: true
  attr :value, :string, required: true
  attr :label, :string, required: true
  attr :subtitle, :string, default: nil
  attr :icon, :string, default: nil
  attr :swatch, :string, default: nil
  attr :active, :boolean, default: false

  def option_chip(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click="set_preference"
      phx-value-field={@field}
      phx-value-value={@value}
      aria-pressed={to_string(@active)}
      class={[
        "flex min-h-14 flex-1 flex-col items-center justify-center gap-0.5 rounded-2xl border px-3 py-2 text-sm font-medium transition-all duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary active:scale-[0.98]",
        if(@active,
          do: "border-primary/60 bg-primary/15 text-primary shadow-sm ring-1 ring-primary/25",
          else:
            "border-base-300/70 bg-base-100/40 text-base-content/70 hover:border-primary/30 hover:bg-base-200/70 hover:text-base-content"
        )
      ]}
    >
      <span class="inline-flex items-center gap-1.5">
        <span
          :if={@swatch}
          class={["size-3 rounded-full ring-1 ring-base-content/25", @swatch]}
          aria-hidden="true"
        ></span>
        <.icon :if={@icon} name={@icon} class="size-4" />
        {@label}
      </span>
      <span
        :if={@subtitle}
        class="text-[0.68rem] font-normal leading-tight text-base-content/55"
      >
        {@subtitle}
      </span>
    </button>
    """
  end

  @doc """
  Returns true when a form value matches a playback speed preset within a
  small float tolerance.
  """
  def speed_active?(current, preset) do
    with {:ok, current_number} <- parse_number(current),
         {:ok, preset_number} <- parse_number(preset) do
      abs(current_number - preset_number) < 0.001
    else
      _ -> false
    end
  end

  @doc "Formats a playback speed for display, e.g. `\"1.0\"` -> `\"1×\"`."
  def speed_label(value) do
    case parse_number(value) do
      {:ok, number} ->
        formatted =
          if number == Float.round(number) do
            Integer.to_string(trunc(number))
          else
            :erlang.float_to_binary(number, decimals: 2) |> String.trim_trailing("0")
          end

        formatted <> "×"

      :error ->
        "1×"
    end
  end

  defp parse_number(value) when is_number(value), do: {:ok, value * 1.0}

  defp parse_number(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {number, ""} -> {:ok, number}
      _ -> :error
    end
  end

  defp parse_number(_value), do: :error
end
