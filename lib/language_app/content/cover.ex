defmodule LanguageApp.Content.Cover do
  @moduledoc """
  Deterministic, self-contained SVG cover illustrations for seed stories.

  No external image API is used. Every cover is generated from the story
  metadata (`title_zh`, `title_en`, `hsk_level`, `slug`) in a consistent warm,
  hand-drawn storybook style: cream paper background, sun with soft halo,
  layered rolling hills, a small house and tree, clouds, birds, a stitched
  border and the Chinese/English title. A small group of wandering cats is
  scattered deterministically along the ground (1-4 cats, varying position,
  size, facing direction and coat). The HSK level is shown as an app overlay
  on story cards, not baked into the image.

  The palette and hill shapes vary deterministically with the slug hash so
  stories look related but not identical. Output is well-formed XML/SVG with
  all dynamic text XML-escaped, and is stored through `LanguageApp.Storage`
  under `seed/covers/<slug>.svg` (content type `image/svg+xml`).
  """

  alias LanguageApp.Storage

  @default_prefix "seed"

  @cat_coats [
    %{body: "#E8A15C", patch: "#FFF1DE", stripe: "#B9763E", inner_ear: "#F2B6A2"},
    %{body: "#9A9894", patch: "#E9E6E1", stripe: "#686561", inner_ear: "#E6B4AA"},
    %{body: "#D9C2A0", patch: "#FFF8EE", stripe: "#A88B66", inner_ear: "#EBC0AE"},
    %{body: "#B77A52", patch: "#F4E3CE", stripe: "#855436", inner_ear: "#DEA99A"}
  ]

  @palettes [
    %{
      sky_top: "#FFF6E5",
      sky_bottom: "#FFE7CC",
      sun: "#F6A55C",
      sun_halo: "#FFD9A8",
      hill_far: "#E8B98A",
      hill_mid: "#C98B62",
      hill_near: "#8FA37A",
      accent: "#C05A3E",
      ink: "#3B2A20",
      paper_line: "#E9D6BC"
    },
    %{
      sky_top: "#FDF3E7",
      sky_bottom: "#F9DCC4",
      sun: "#E98B6B",
      sun_halo: "#FBD0B4",
      hill_far: "#D9B48F",
      hill_mid: "#B5896B",
      hill_near: "#7F9A8B",
      accent: "#A94F3B",
      ink: "#392B24",
      paper_line: "#E6D3BA"
    },
    %{
      sky_top: "#F7F2E4",
      sky_bottom: "#FBE3C6",
      sun: "#F2B25C",
      sun_halo: "#FFE2B0",
      hill_far: "#DDBE9A",
      hill_mid: "#A9A078",
      hill_near: "#6F8F7A",
      accent: "#B8563F",
      ink: "#372C24",
      paper_line: "#E4D7BF"
    },
    %{
      sky_top: "#FFF4EA",
      sky_bottom: "#F8D8C8",
      sun: "#EE9B78",
      sun_halo: "#FCD4BE",
      hill_far: "#E3BE9E",
      hill_mid: "#C08F6F",
      hill_near: "#89987B",
      accent: "#B6503C",
      ink: "#3A2B23",
      paper_line: "#E8D5C0"
    }
  ]

  @doc """
  Generates the SVG markup for a story cover.

  `story` may be a map with string or atom keys for `title_zh`, `title_en`,
  `hsk_level`, `slug` (defaults are used for missing optional fields).
  """
  @spec svg(map()) :: String.t()
  def svg(story) when is_map(story) do
    language = fetch(story, :language) || "zh"

    title_zh =
      fetch(story, :title_zh) ||
        case language do
          "ru" -> "История"
          "es" -> "Historia"
          "fr" -> "Histoire"
          _ -> "故事"
        end

    title_en =
      fetch(story, :title_en) ||
        case language do
          "ru" -> "A Graded Story"
          "es" -> "A Graded Story"
          "fr" -> "A Graded Story"
          _ -> "A Mandarin Story"
        end

    level = fetch(story, :hsk_level) || 1
    level_label = LanguageApp.Languages.level_label(language, level)
    slug = fetch(story, :slug) || "#{level}-#{title_zh}"

    hash = :erlang.phash2({slug, title_zh, level})
    palette = Enum.at(@palettes, rem(hash, length(@palettes)))
    variant = rem(div(hash, 7), 3)

    max_title_chars = if language in ["ru", "es", "fr"], do: 18, else: 7
    title_lines = wrap_title(title_zh, max_title_chars)
    title_font_size = title_font_size(title_lines, language)
    english = truncate_string(title_en, 42)
    cats = render_cats(hash, palette)

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 600" width="960" height="600" role="img" aria-label="#{escape(title_zh)} — #{level_label}">
      <title>#{escape(title_zh)} — #{level_label}</title>
      <defs>
        <linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#{palette.sky_top}"/>
          <stop offset="100%" stop-color="#{palette.sky_bottom}"/>
        </linearGradient>
        <radialGradient id="sunGlow" cx="50%" cy="50%" r="50%">
          <stop offset="0%" stop-color="#{palette.sun_halo}" stop-opacity="0.95"/>
          <stop offset="100%" stop-color="#{palette.sun_halo}" stop-opacity="0"/>
        </radialGradient>
        <pattern id="paperDots" width="26" height="26" patternUnits="userSpaceOnUse">
          <circle cx="3" cy="3" r="1.1" fill="#{palette.paper_line}" opacity="0.55"/>
          <circle cx="16" cy="14" r="0.9" fill="#{palette.paper_line}" opacity="0.4"/>
        </pattern>
      </defs>

      <rect width="960" height="600" fill="url(#sky)"/>
      <rect width="960" height="600" fill="url(#paperDots)" opacity="0.65"/>

      <!-- hand-drawn stitched frame -->
      <g fill="none" stroke="#{palette.ink}" stroke-opacity="0.28" stroke-width="2.5" stroke-linecap="round" stroke-dasharray="10 12">
        <rect x="28" y="28" width="904" height="544" rx="34" transform="rotate(-0.35 480 300)"/>
      </g>
      <g fill="none" stroke="#{palette.accent}" stroke-opacity="0.45" stroke-width="2" stroke-linecap="round">
        <path d="M52 74 C 96 62, 150 66, 196 76" stroke-dasharray="1 9"/>
      </g>

      <!-- sun -->
      <circle cx="#{sun_x(variant)}" cy="158" r="128" fill="url(#sunGlow)"/>
      <circle cx="#{sun_x(variant)}" cy="158" r="58" fill="#{palette.sun}"/>
      <g fill="none" stroke="#{palette.sun}" stroke-width="4" stroke-linecap="round" opacity="0.75">
        <path d="M#{sun_x(variant) - 84} 158 h-16"/>
        <path d="M#{sun_x(variant) + 84} 158 h16"/>
        <path d="M#{sun_x(variant)} 74 v-16"/>
        <path d="M#{sun_x(variant) + 58} 100 l12 -12"/>
        <path d="M#{sun_x(variant) - 58} 100 l-12 -12"/>
      </g>

      <!-- clouds -->
      <g fill="#FFFDF8" opacity="0.9">
        <path d="M#{250 + variant * 40} 118 q 18 -26 46 -18 q 14 -26 46 -14 q 26 -4 34 20 q 22 4 18 22 h-144 q -6 -10 0 -10 z"/>
        <path d="M#{650 - variant * 35} 92 q 14 -22 38 -14 q 12 -20 38 -10 q 20 -4 26 16 q 18 2 14 18 h-116 z" opacity="0.75"/>
      </g>

      <!-- birds -->
      <g fill="none" stroke="#{palette.ink}" stroke-width="3" stroke-linecap="round" opacity="0.55">
        <path d="M#{320 + variant * 55} 196 q 12 -12 24 0 q 12 -12 24 0"/>
        <path d="M#{392 + variant * 55} 174 q 9 -9 18 0 q 9 -9 18 0"/>
      </g>

      <!-- rolling hills (layered) -->
      <path d="M0 420 C 120 #{hill_y(0, variant)}, 220 #{hill_y(1, variant)}, 340 404 C 470 #{hill_y(2, variant)}, 590 350, 700 396 C 800 434, 890 388, 960 404 L960 600 L0 600 Z" fill="#{palette.hill_far}" opacity="0.9"/>
      <path d="M0 468 C 130 430, 240 480, 360 462 C 500 440, 610 486, 740 458 C 840 436, 900 462, 960 450 L960 600 L0 600 Z" fill="#{palette.hill_mid}" opacity="0.92"/>
      <path d="M0 528 C 150 498, 290 542, 440 520 C 590 498, 720 542, 960 508 L960 600 L0 600 Z" fill="#{palette.hill_near}"/>

      <!-- little house -->
      <g transform="translate(#{house_x(variant)} 438) rotate(-1 40 40)">
        <rect x="0" y="34" width="82" height="58" rx="5" fill="#FFF7EC" stroke="#{palette.ink}" stroke-width="3"/>
        <path d="M-10 36 L41 -2 L94 36 Z" fill="#{palette.accent}" stroke="#{palette.ink}" stroke-width="3" stroke-linejoin="round"/>
        <rect x="30" y="58" width="24" height="34" rx="4" fill="#{palette.hill_mid}" stroke="#{palette.ink}" stroke-width="2.5"/>
        <rect x="9" y="49" width="18" height="18" rx="3" fill="#{palette.sun_halo}" stroke="#{palette.ink}" stroke-width="2.5"/>
        <path d="M64 14 q 6 -18 18 -22" fill="none" stroke="#{palette.ink}" stroke-width="3" stroke-linecap="round" opacity="0.5"/>
      </g>

      <!-- tree -->
      <g transform="translate(#{tree_x(variant)} 458)">
        <rect x="-5" y="10" width="10" height="52" rx="4" fill="#7A5A44"/>
        <path d="M0 -42 q -34 8 -30 36 q 2 22 30 26 q 28 -4 30 -26 q 4 -28 -30 -36 z" fill="#6F8F6A" stroke="#{palette.ink}" stroke-width="2.5" stroke-linejoin="round"/>
        <path d="M0 -42 v 72 M-18 -10 q 10 -8 18 0 M18 -20 q -10 -6 -18 2" fill="none" stroke="#{palette.ink}" stroke-width="2" stroke-linecap="round" opacity="0.35"/>
      </g>

      <!-- foreground flowers / grass -->
      <g fill="none" stroke="#{palette.ink}" stroke-width="2.5" stroke-linecap="round" opacity="0.45">
        <path d="M120 574 q 8 -18 16 0 M146 580 q 6 -14 12 0 M804 566 q 8 -18 16 0 M834 574 q 6 -14 12 0"/>
      </g>
      <g fill="#{palette.sun}" opacity="0.85">
        <circle cx="152" cy="556" r="5"/>
        <circle cx="828" cy="548" r="5"/>
        <circle cx="214" cy="568" r="4"/>
      </g>

      <!-- title card -->
      <g transform="translate(64 74) rotate(-1.2 300 200)">
        <rect x="-14" y="-14" width="560" height="250" rx="28" fill="#FFFDF7" opacity="0.86"/>
        <rect x="-14" y="-14" width="560" height="250" rx="28" fill="none" stroke="#{palette.ink}" stroke-opacity="0.16" stroke-width="2.5" stroke-dasharray="8 9"/>
        <text x="0" y="78" font-family="'PingFang SC', 'Hiragino Sans GB', 'Noto Sans SC', 'Microsoft YaHei', sans-serif" font-size="#{title_font_size}" font-weight="700" fill="#{palette.ink}">
          #{title_svg_text(title_lines, 80, title_font_size)}
        </text>
        <text x="4" y="201" font-family="ui-serif, Georgia, 'Times New Roman', serif" font-size="27" font-style="italic" fill="#{palette.accent}">#{escape(english)}</text>
      </g>

      <!-- decorative brush stroke -->
      <path d="M70 548 C 240 534, 420 560, 620 542 C 700 535, 770 546, 840 538" fill="none" stroke="#{palette.ink}" stroke-width="3" stroke-linecap="round" opacity="0.22" stroke-dasharray="18 14"/>

      #{cats}
    </svg>
    """
    |> String.trim()
  end

  @doc """
  Generates and stores the SVG cover for `story` through `Storage.put/3`.

  Options:

    * `:slug` - used in the storage key (`<prefix>/covers/<slug>.svg`)
    * `:key_prefix` - storage key prefix (default `"seed"`)
    * `:store` - `false` to skip writing (testing/preview)
  """
  @spec put(map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def put(story, opts \\ []) when is_map(story) do
    slug = Keyword.get(opts, :slug) || fetch(story, :slug) || fallback_slug(story)
    prefix = Keyword.get(opts, :key_prefix, @default_prefix)
    key = cover_key(slug, prefix)
    svg = svg(Map.put(story, :slug, slug))

    if Keyword.get(opts, :store, true) do
      case Storage.put(key, svg, "image/svg+xml") do
        {:ok, _} -> {:ok, key}
        {:error, reason} -> {:error, reason}
      end
    else
      {:ok, key}
    end
  end

  @doc "Storage key for a cover."
  @spec cover_key(String.t(), String.t()) :: String.t()
  def cover_key(slug, prefix \\ @default_prefix) do
    "#{prefix}/covers/#{slug}.svg"
  end

  @doc "XML-escapes text for safe inclusion in SVG."
  @spec escape(term()) :: String.t()
  def escape(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  ## Helpers

  defp render_cats(hash, palette) do
    count = 1 + rem(:erlang.phash2({hash, :cat_count}), 4)

    for i <- 0..(count - 1), into: "" do
      x = 60 + rem(:erlang.phash2({hash, :cat_x, i}), 840)
      base_y = 540 + rem(:erlang.phash2({hash, :cat_y, i}), 24)
      scale = 0.72 + rem(:erlang.phash2({hash, :cat_scale, i}), 29) / 100
      flip? = rem(:erlang.phash2({hash, :cat_flip, i}), 2) == 1

      coat =
        Enum.at(
          @cat_coats,
          rem(:erlang.phash2({hash, :cat_coat, i}), length(@cat_coats))
        )

      cat_svg(x, base_y, scale, flip?, coat, palette)
    end
  end

  defp cat_svg(x, base_y, scale, flip?, coat, palette) do
    sx = if flip?, do: -scale, else: scale

    """
    <g transform="translate(#{x} #{base_y}) scale(#{sx} #{scale})">
      <ellipse cx="0" cy="0" rx="26" ry="5" fill="#{palette.ink}" opacity="0.13"/>
      <path d="M-19 -22 q -22 -2 -25 -19 q -2 -12 7 -14" fill="none" stroke="#{palette.ink}" stroke-width="9" stroke-linecap="round"/>
      <path d="M-19 -22 q -22 -2 -25 -19 q -2 -12 7 -14" fill="none" stroke="#{coat.body}" stroke-width="5" stroke-linecap="round"/>
      <path d="M-12 -11 v 11 M3 -11 v 11" fill="none" stroke="#{palette.ink}" stroke-width="8" stroke-linecap="round"/>
      <path d="M-12 -11 v 11 M3 -11 v 11" fill="none" stroke="#{coat.body}" stroke-width="4.5" stroke-linecap="round"/>
      <ellipse cx="-1" cy="-21" rx="23" ry="14" fill="#{coat.body}" stroke="#{palette.ink}" stroke-width="2.5"/>
      <ellipse cx="-8" cy="-22" rx="9" ry="5" fill="#{coat.patch}" opacity="0.9"/>
      <path d="M-13 -31 q 4 5 0 10 M-5 -32 q 4 5 0 10" fill="none" stroke="#{coat.stripe}" stroke-width="2.4" stroke-linecap="round" opacity="0.75"/>
      <path d="M8 -42 l -2 -14 l 13 8 z" fill="#{coat.body}" stroke="#{palette.ink}" stroke-width="2.5" stroke-linejoin="round"/>
      <path d="M20 -44 l 8 -12 l 4 14 z" fill="#{coat.body}" stroke="#{palette.ink}" stroke-width="2.5" stroke-linejoin="round"/>
      <path d="M10 -44 l 0 -6 l 5 4 z" fill="#{coat.inner_ear}"/>
      <path d="M23 -45 l 3 -5 l 1 6 z" fill="#{coat.inner_ear}"/>
      <circle cx="17" cy="-32" r="13" fill="#{coat.body}" stroke="#{palette.ink}" stroke-width="2.5"/>
      <path d="M15 -44 v -5 M20 -44 v -5" fill="none" stroke="#{coat.stripe}" stroke-width="2.2" stroke-linecap="round" opacity="0.8"/>
      <circle cx="12" cy="-33" r="1.7" fill="#{palette.ink}"/>
      <circle cx="22" cy="-33" r="1.7" fill="#{palette.ink}"/>
      <path d="M16 -27 l -2.5 2.5 h 5 z" fill="#{palette.accent}"/>
      <path d="M16 -24.5 v 2 M16 -22.5 q -3 3 -5 0 M16 -22.5 q 3 3 5 0" fill="none" stroke="#{palette.ink}" stroke-width="1.5" stroke-linecap="round"/>
      <path d="M7 -29 l -8 -2 M7 -26 l -7 1 M27 -29 l 8 -2 M27 -26 l 7 1" fill="none" stroke="#{palette.ink}" stroke-width="1.2" stroke-linecap="round" opacity="0.55"/>
    </g>
    """
  end

  defp title_svg_text(lines, start_y, font_size) do
    line_height = round(font_size * 1.12)

    lines
    |> Enum.with_index()
    |> Enum.map_join("", fn {line, idx} ->
      y = start_y + idx * line_height

      if idx == 0 do
        escape(line)
      else
        ~s(<tspan x="0" y="#{y}">#{escape(line)}</tspan>)
      end
    end)
  end

  defp wrap_title(title, max_chars) do
    graphemes = String.graphemes(String.trim(to_string(title)))

    chunked =
      graphemes
      |> Enum.chunk_every(max_chars)
      |> Enum.map(&Enum.join/1)

    case chunked do
      [] -> ["故事"]
      [single] -> [single]
      [first, second | _] -> [first, second]
    end
  end

  defp title_font_size([_single], _language), do: 70
  defp title_font_size(_lines, language) when language in ["ru", "es", "fr"], do: 44
  defp title_font_size(_lines, _language), do: 58

  defp truncate_string(value, max) do
    value = String.trim(to_string(value))
    if String.length(value) > max, do: String.slice(value, 0, max - 1) <> "…", else: value
  end

  defp sun_x(0), do: 702
  defp sun_x(1), do: 660
  defp sun_x(_), do: 730

  defp hill_y(0, variant), do: 372 + variant * 10
  defp hill_y(1, variant), do: 392 + variant * 8
  defp hill_y(2, variant), do: 368 - variant * 6

  defp house_x(0), do: 160
  defp house_x(1), do: 708
  defp house_x(_), do: 190

  defp tree_x(0), do: 320
  defp tree_x(1), do: 202
  defp tree_x(_), do: 656

  defp fallback_slug(story) do
    level = fetch(story, :hsk_level) || 1
    title = fetch(story, :title_zh) || "story"
    "hsk#{level}-" <> Integer.to_string(:erlang.phash2({title, level}))
  end

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end
end
