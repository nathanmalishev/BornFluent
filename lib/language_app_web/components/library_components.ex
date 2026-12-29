defmodule LanguageAppWeb.LibraryComponents do
  @moduledoc """
  Presentational components for the home/library experience.
  """
  use LanguageAppWeb, :html

  alias LanguageApp.Languages

  attr :card, :map, required: true
  attr :language, :any, default: nil
  attr :dom_id, :string, required: true
  attr :prefix, :string, default: "story"
  attr :variant, :string, default: "grid", values: ["grid", "shelf"]

  def story_card(assigns) do
    ~H"""
    <div
      id={@dom_id}
      class={[
        "group min-w-0",
        @variant == "shelf" && "w-[9.5rem] shrink-0 snap-start"
      ]}
    >
      <.link
        navigate={language_path(@language || Languages.default(), "/stories/#{@card.id}")}
        id={"#{@prefix}-link-#{@card.id}"}
        class="block rounded-2xl outline-none transition-transform duration-200 focus-visible:ring-2 focus-visible:ring-primary/60 active:scale-[0.98]"
      >
        <div class="relative aspect-[16/10] overflow-hidden rounded-2xl border border-base-300/40 bg-base-200 shadow-sm transition-shadow duration-300 group-hover:shadow-lg">
          <%= if @card.cover_url do %>
            <img
              id={"#{@prefix}-cover-#{@card.id}"}
              src={@card.cover_url}
              alt=""
              loading="lazy"
              decoding="async"
              class="absolute inset-0 h-full w-full object-contain transition-transform duration-500 group-hover:scale-[1.04]"
            />
          <% else %>
            <div
              id={"#{@prefix}-cover-placeholder-#{@card.id}"}
              class={[
                "absolute inset-0 flex h-full w-full items-center justify-center bg-linear-to-br",
                level_gradient(@card.hsk_level)
              ]}
            >
              <.icon name="hero-book-open" class="size-9 text-white/75" />
            </div>
          <% end %>

          <span
            :if={@card.continue?}
            id={"#{@prefix}-continue-#{@card.id}"}
            class="absolute left-2 top-2 rounded-full bg-base-100/90 px-2.5 py-1 text-[0.68rem] font-semibold text-base-content shadow-sm backdrop-blur-sm"
          >
            {gettext("Continue")}
          </span>

          <span
            :if={@card.source != :official and !@card.continue?}
            class="absolute left-2 top-2 rounded-full bg-base-100/90 px-2 py-0.5 text-[0.62rem] font-semibold uppercase tracking-wide text-base-content/70 shadow-sm backdrop-blur-sm"
          >
            {@card.source_label}
          </span>

          <span class="absolute right-2 top-2 rounded-full bg-black/45 px-2 py-0.5 text-[0.65rem] font-semibold text-white backdrop-blur-sm">
            {@card.level_label ||
              Languages.level_label(@language || Languages.default(), @card.hsk_level)}
          </span>

          <span
            :if={@card.match_count > 0}
            id={"#{@prefix}-match-count-#{@card.id}"}
            class="absolute right-2 top-9 inline-flex items-center gap-1 rounded-full bg-primary/95 px-2 py-0.75 text-[0.62rem] font-semibold text-primary-content shadow-sm backdrop-blur-sm"
          >
            <.icon name="hero-sparkles" class="size-3" />
            {match_count_label(@card.match_count)}
          </span>

          <div
            :if={@card.continue?}
            class="absolute inset-x-0 bottom-0 bg-black/25 p-1.5 backdrop-blur-[1px]"
          >
            <div
              id={"#{@prefix}-progress-#{@card.id}"}
              role="progressbar"
              aria-valuenow={@card.progress_percent}
              aria-valuemin="0"
              aria-valuemax="100"
              class="h-1.5 overflow-hidden rounded-full bg-white/25"
            >
              <div
                class="h-full rounded-full bg-primary transition-all duration-300"
                style={"width: #{@card.progress_percent}%"}
              >
              </div>
            </div>
          </div>
        </div>

        <div class="mt-2.5 space-y-0.5 px-0.5">
          <h3
            id={"#{@prefix}-title-en-#{@card.id}"}
            class="line-clamp-2 text-[0.95rem] font-semibold leading-snug text-base-content transition-colors duration-200 group-hover:text-primary"
          >
            {@card.title_en || @card.title_zh}
          </h3>
          <p
            :if={@card.title_en not in [nil, ""] && @card.title_zh not in [nil, ""]}
            id={"#{@prefix}-title-zh-#{@card.id}"}
            class="truncate font-cjk text-xs text-base-content/55"
          >
            {@card.title_zh}
          </p>
          <p
            :if={@card.match_snippet not in [nil, ""]}
            id={"#{@prefix}-match-snippet-#{@card.id}"}
            class="line-clamp-2 pt-1 font-cjk text-[0.68rem] leading-snug text-base-content/45"
          >
            {@card.match_snippet}
          </p>
          <div class="flex items-center justify-between gap-2 pt-0.5">
            <p id={"#{@prefix}-meta-#{@card.id}"} class="truncate text-xs text-base-content/55">
              {@card.progress_label}
            </p>
            <div class="flex shrink-0 items-center gap-1.5">
              <span
                :if={not is_nil(@card.known_word_percent)}
                id={"#{@prefix}-known-percent-#{@card.id}"}
                class="rounded-full bg-primary/10 px-1.5 py-0.5 text-[0.65rem] font-semibold tabular-nums text-primary"
                title={gettext("Percentage of this story's words you have marked as known")}
              >
                {@card.known_word_percent}% {gettext("known")}
              </span>
              <span
                :if={@card.continue?}
                id={"#{@prefix}-progress-label-#{@card.id}"}
                class="shrink-0 text-[0.7rem] font-semibold tabular-nums text-primary"
              >
                {@card.progress_percent}%
              </span>
            </div>
          </div>
          <p
            :if={@card.source != :official}
            id={"#{@prefix}-source-#{@card.id}"}
            class="truncate pt-0.5 text-[0.68rem] font-medium text-base-content/45"
          >
            {@card.source_label}
            <%= if @card.author_username not in [nil, ""] do %>
              · @{@card.author_username}
            <% end %>
            <%= if @card.upvotes_count > 0 do %>
              · ★ {@card.upvotes_count}
            <% end %>
          </p>
        </div>
      </.link>
    </div>
    """
  end

  defp match_count_label(1), do: gettext("1 match")
  defp match_count_label(count), do: gettext("%{count} matches", count: count)

  defp level_gradient(1), do: "from-sky-500/80 to-emerald-500/70"
  defp level_gradient(2), do: "from-emerald-500/80 to-teal-500/70"
  defp level_gradient(3), do: "from-amber-500/80 to-orange-500/70"
  defp level_gradient(4), do: "from-rose-500/80 to-pink-500/70"
  defp level_gradient(5), do: "from-violet-500/80 to-purple-500/70"
  defp level_gradient(6), do: "from-fuchsia-500/80 to-pink-500/70"
  defp level_gradient(7), do: "from-teal-500/80 to-cyan-500/70"
  defp level_gradient(8), do: "from-indigo-500/80 to-blue-500/70"
  defp level_gradient(9), do: "from-red-500/80 to-orange-500/70"
  defp level_gradient(_), do: "from-primary/80 to-accent/70"
end
