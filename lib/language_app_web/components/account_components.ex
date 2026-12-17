defmodule LanguageAppWeb.AccountComponents do
  @moduledoc "Presentational components for the account screen."

  use LanguageAppWeb, :html

  @doc "Renders a compact usage stat card with an icon, label, and value."
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :icon, :string, required: true
  attr :hint, :string, default: nil

  def account_stat(assigns) do
    ~H"""
    <div class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm">
      <div class="flex items-center gap-1.5 text-[0.7rem] font-medium uppercase tracking-wider text-base-content/55">
        <.icon name={@icon} class="size-3.5" />
        {@label}
      </div>
      <p id={@id} class="mt-1 text-2xl font-semibold tabular-nums">{@value}</p>
      <p :if={@hint} class="mt-0.5 text-xs text-base-content/50">{@hint}</p>
    </div>
    """
  end
end
