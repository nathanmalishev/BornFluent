defmodule LanguageAppWeb.ReaderHelpers do
  @moduledoc """
  Pure helpers for the story reader and library UI.

  ## Token offsets

  Token `char_start`/`char_end` values are 0-based **grapheme** indexes into
  `sentence.zh_text`. `build_segments/2` walks those offsets and returns a
  mixed list of plain-text gaps (punctuation, spaces, characters not covered by
  a token) and interactive token segments. Gaps are never dropped; malformed or
  missing offsets fall back to the token's surface length without crashing.

  ## Tone classes

  Tone colors are derived from tone marks in pinyin (`ā` tone 1, `á` tone 2,
  `ǎ` tone 3, `à` tone 4; unmarked syllables are neutral). The tone class is
  returned as a literal Tailwind class string so Tailwind can statically see
  every variant.
  """

  @tone_map %{
    "ā" => 1,
    "ē" => 1,
    "ī" => 1,
    "ō" => 1,
    "ū" => 1,
    "ǖ" => 1,
    "Ā" => 1,
    "Ē" => 1,
    "Ī" => 1,
    "Ō" => 1,
    "Ū" => 1,
    "Ǖ" => 1,
    "á" => 2,
    "é" => 2,
    "í" => 2,
    "ó" => 2,
    "ú" => 2,
    "ǘ" => 2,
    "Á" => 2,
    "É" => 2,
    "Í" => 2,
    "Ó" => 2,
    "Ú" => 2,
    "Ǘ" => 2,
    "ǎ" => 3,
    "ě" => 3,
    "ǐ" => 3,
    "ǒ" => 3,
    "ǔ" => 3,
    "ǚ" => 3,
    "Ǎ" => 3,
    "Ě" => 3,
    "Ǐ" => 3,
    "Ǒ" => 3,
    "Ǔ" => 3,
    "Ǚ" => 3,
    "à" => 4,
    "è" => 4,
    "ì" => 4,
    "ò" => 4,
    "ù" => 4,
    "ǜ" => 4,
    "À" => 4,
    "È" => 4,
    "Ì" => 4,
    "Ò" => 4,
    "Ù" => 4,
    "Ǜ" => 4
  }

  @doc """
  Splits `zh_text` into plain-text gaps and token segments based on grapheme
  offsets. Returns a list of maps:

    * `%{type: :text, text: String.t()}`
    * `%{type: :token, token: token, surface: String.t()}`
  """
  def build_segments(zh_text, tokens) do
    graphemes = String.graphemes(zh_text || "")
    len = length(graphemes)

    sorted_tokens =
      Enum.sort_by(tokens || [], fn token ->
        {token_offset(token, :char_start) || 0, Map.get(token, :position) || 0,
         Map.get(token, :id) || 0}
      end)

    {segments, cursor} =
      Enum.reduce(sorted_tokens, {[], 0}, fn token, {acc, cursor} ->
        start_index = clamp_offset(token_offset(token, :char_start), cursor, len)
        end_index = clamp_offset(token_offset(token, :char_end), start_index, len)

        end_index =
          if end_index > start_index do
            end_index
          else
            surface_len =
              token
              |> Map.get(:surface)
              |> to_string()
              |> String.graphemes()
              |> length()

            min(start_index + max(surface_len, 1), len)
          end

        {acc, cursor} = append_gap(acc, cursor, start_index, graphemes)
        surface = slice_text(graphemes, start_index, end_index)

        surface =
          if surface == "" do
            to_string(Map.get(token, :surface) || "")
          else
            surface
          end

        next_cursor = if end_index > start_index, do: end_index, else: cursor

        {[%{type: :token, token: token, surface: surface} | acc], next_cursor}
      end)

    {segments, _cursor} = append_gap(segments, cursor, len, graphemes)
    Enum.reverse(segments)
  end

  @closing_punctuation MapSet.new(String.graphemes("，。！？；：、）》】」』”’…—·,.!?;:)]}"))

  @doc """
  Groups segments so closing punctuation (full stops, commas, etc.) always
  stays attached to the preceding token/gap and cannot wrap onto its own line
  in the reader's flex layout.
  """
  def group_segments(segments) when is_list(segments) do
    segments
    |> Enum.reduce([], fn segment, groups ->
      case groups do
        [current | rest] ->
          if attach_to_previous?(segment) do
            [[segment | current] | rest]
          else
            [[segment] | groups]
          end

        [] ->
          [[segment]]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(&Enum.reverse/1)
  end

  defp attach_to_previous?(%{type: :text, text: text}) when is_binary(text) do
    trimmed = String.trim(text)

    trimmed != "" and
      trimmed
      |> String.graphemes()
      |> Enum.all?(&MapSet.member?(@closing_punctuation, &1))
  end

  defp attach_to_previous?(_segment), do: false

  @doc "Returns the pinyin for a token, falling back to its dictionary entry."
  def token_pinyin(token) do
    case Map.get(token, :pinyin) do
      pinyin when is_binary(pinyin) and pinyin != "" ->
        pinyin

      _ ->
        case Map.get(token, :dictionary_entry) do
          %{pinyin: pinyin} when is_binary(pinyin) -> pinyin
          _ -> ""
        end
    end
  end

  @doc "Returns the tone number (1..4) of the first marked syllable, or nil."
  def tone_of(pinyin) when is_binary(pinyin) do
    pinyin
    |> String.graphemes()
    |> Enum.find_value(fn grapheme -> Map.get(@tone_map, grapheme) end)
  end

  def tone_of(_), do: nil

  @doc "Tailwind color class for a tone class (nil when neutral/unknown)."
  def tone_class(1), do: "text-sky-600 dark:text-sky-400"
  def tone_class(2), do: "text-emerald-600 dark:text-emerald-400"
  def tone_class(3), do: "text-amber-600 dark:text-amber-400"
  def tone_class(4), do: "text-rose-600 dark:text-rose-400"
  def tone_class(_), do: nil

  @speaker_badge_classes [
    "bg-sky-500/15 text-sky-700 dark:bg-sky-400/15 dark:text-sky-300",
    "bg-emerald-500/15 text-emerald-700 dark:bg-emerald-400/15 dark:text-emerald-300",
    "bg-amber-500/15 text-amber-700 dark:bg-amber-400/15 dark:text-amber-300",
    "bg-rose-500/15 text-rose-700 dark:bg-rose-400/15 dark:text-rose-300",
    "bg-violet-500/15 text-violet-700 dark:bg-violet-400/15 dark:text-violet-300"
  ]

  @doc "Stable Tailwind badge class for a character speaker label."
  def speaker_badge_class(speaker) when is_binary(speaker) do
    index = :erlang.phash2(speaker, length(@speaker_badge_classes))
    Enum.at(@speaker_badge_classes, index)
  end

  def speaker_badge_class(_), do: hd(@speaker_badge_classes)

  @doc """
  Whether pinyin should be visible for a token.

    * `"off"` - never
    * `"full"` - whenever pinyin exists
    * `"smart"` - whenever pinyin exists and the word is not marked known
  """
  def show_pinyin?("off", _status, _pinyin), do: false
  def show_pinyin?("full", _status, pinyin), do: pinyin not in [nil, ""]
  def show_pinyin?("smart", "known", _pinyin), do: false
  def show_pinyin?("smart", _status, pinyin), do: pinyin not in [nil, ""]
  def show_pinyin?(_, _status, _pinyin), do: false

  @doc "Tailwind text size class for a reader font size preference."
  def font_size_class("small"), do: "text-xl"
  def font_size_class("medium"), do: "text-2xl"
  def font_size_class("large"), do: "text-3xl"
  def font_size_class("xlarge"), do: "text-4xl"
  def font_size_class(_), do: "text-2xl"

  @doc "Formats milliseconds as `m:ss`."
  def format_time(ms) when is_integer(ms) and ms > 0 do
    total_seconds = div(ms, 1000)
    minutes = div(total_seconds, 60)
    seconds = rem(total_seconds, 60)

    "#{minutes}:#{String.pad_leading(Integer.to_string(seconds), 2, "0")}"
  end

  def format_time(_), do: "0:00"

  @doc "Formats a playback speed without trailing zeros (e.g. `1.0` -> `\"1\"`, `0.75` -> `\"0.75\"`)."
  def format_speed(speed) when is_number(speed) do
    speed
    |> Kernel.*(1.0)
    |> :erlang.float_to_binary(decimals: 2)
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
  end

  def format_speed(_), do: "1"

  @doc "Normalizes dictionary definitions into a list of display strings."
  def normalize_definitions(nil), do: []

  def normalize_definitions(definitions) when is_binary(definitions) do
    case String.trim(definitions) do
      "" -> []
      trimmed -> [trimmed]
    end
  end

  def normalize_definitions(definitions) when is_list(definitions) do
    definitions
    |> Enum.map(&definition_to_string/1)
    |> Enum.reject(&(&1 == ""))
  end

  def normalize_definitions(%{} = definitions) do
    definitions
    |> Enum.map(fn {key, value} -> "#{key}: #{definition_to_string(value)}" end)
    |> Enum.reject(&(&1 == ""))
  end

  def normalize_definitions(other), do: [definition_to_string(other)]

  defp definition_to_string(value) when is_binary(value), do: String.trim(value)

  defp definition_to_string(value) when is_list(value),
    do: Enum.map_join(value, ", ", &to_string/1)

  defp definition_to_string(value) when is_map(value), do: inspect(value)
  defp definition_to_string(value), do: to_string(value)

  @doc "Parses and validates a playback speed. Returns nil when invalid."
  def parse_speed(value) when is_number(value), do: validate_speed(value * 1.0)

  def parse_speed(value) when is_binary(value) do
    case Float.parse(value) do
      {speed, ""} -> validate_speed(speed)
      _ -> nil
    end
  end

  def parse_speed(_), do: nil

  defp validate_speed(speed) when is_float(speed) and speed > 0.25 and speed <= 3.0, do: speed
  defp validate_speed(_), do: nil

  @doc """
  Returns the first non-blank value among `keys` in an event params map.

  Browser LiveView click events include `"value" => ""` for buttons without a
  value attribute, which is truthy in Elixir. Use this to fall back to
  `phx-value-*` params instead of letting an empty `"value"` win.
  """
  def first_present_param(params, keys) when is_map(params) and is_list(keys) do
    Enum.find_value(keys, fn key ->
      case Map.get(params, key) do
        value when is_binary(value) ->
          if String.trim(value) == "", do: nil, else: value

        value when is_number(value) ->
          value

        _other ->
          nil
      end
    end)
  end

  @sentence_terminal_punctuation MapSet.new(["。", "！", "？", "…"])
  @sentence_closing_quotes MapSet.new(["”", "’", "」", "』", "）", ")", "\"", "'"])
  @sentence_pause_lead_ms 120

  @doc """
  Returns chapter-absolute timestamps (milliseconds) where shadow playback should
  pause: the end of every sentence-ending punctuation mark (`。`, `！`, `？`,
  `…`) inside a rendered sentence block.

  `tokens` are expected to carry sentence-relative `start_ms`/`end_ms` plus
  `char_start`/`char_end` grapheme offsets, matching the `Library.Token`
  schema. Punctuation without a timed token before it (or a block without
  punctuation) falls back to the end of the sentence block.
  """
  def sentence_pause_points(zh_text, tokens, start_ms, end_ms) do
    zh_text
    |> sentence_pause_segments(tokens, start_ms, end_ms)
    |> Enum.map(& &1.end_ms)
  end

  @doc """
  Returns `%{start_ms, end_ms}` segments for each sentence-ending punctuation
  mark inside a rendered sentence block. `start_ms` is chapter-absolute and
  points at the first spoken token after the previous full stop (or the block
  start for the first segment), so callers can replay just the last sentence.
  """
  def sentence_pause_segments(zh_text, tokens, start_ms, end_ms)
      when is_binary(zh_text) do
    start_ms = if is_integer(start_ms), do: start_ms, else: 0
    end_ms = if is_integer(end_ms) and end_ms > start_ms, do: end_ms, else: start_ms + 1

    graphemes = String.graphemes(zh_text)
    boundaries = sentence_boundary_indexes(graphemes)
    timed_tokens = normalize_timed_tokens(tokens)

    boundaries
    |> Enum.with_index()
    |> Enum.map(fn {boundary, index} ->
      segment_start_ms =
        segment_start_ms(index, boundaries, timed_tokens, start_ms, end_ms)

      boundary_end_ms = boundary_time_ms(boundary, timed_tokens, start_ms, end_ms)

      if is_integer(boundary_end_ms) do
        %{start_ms: segment_start_ms, end_ms: boundary_end_ms}
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce([], fn segment, acc ->
      previous_end =
        case List.last(acc) do
          nil -> start_ms
          previous -> previous.end_ms
        end

      clamped_end = segment.end_ms |> min(end_ms) |> max(start_ms + 1)

      if clamped_end > previous_end do
        candidate_start = max(segment.start_ms, previous_end)
        clamped_start = max(start_ms, min(candidate_start, clamped_end - 1))
        acc ++ [%{start_ms: clamped_start, end_ms: clamped_end}]
      else
        acc
      end
    end)
    |> case do
      [] ->
        if end_ms > start_ms, do: [%{start_ms: start_ms, end_ms: end_ms}], else: []

      segments ->
        segments
    end
  end

  def sentence_pause_segments(_zh_text, _tokens, start_ms, end_ms) do
    start_ms = if is_integer(start_ms), do: start_ms, else: 0
    end_ms = if is_integer(end_ms), do: end_ms, else: start_ms
    if end_ms > start_ms, do: [%{start_ms: start_ms, end_ms: end_ms}], else: []
  end

  defp segment_start_ms(0, _boundaries, _timed_tokens, start_ms, _end_ms), do: start_ms

  defp segment_start_ms(index, boundaries, timed_tokens, start_ms, end_ms) do
    previous_boundary = Enum.at(boundaries, index - 1)

    case next_token_after(previous_boundary.end_index, timed_tokens) do
      nil ->
        boundary_time_ms(previous_boundary, timed_tokens, start_ms, end_ms) || start_ms

      token ->
        start_ms + token.start_ms
    end
  end

  defp sentence_boundary_indexes(graphemes) do
    boundaries = scan_sentence_boundaries(graphemes, 0, [])

    trailing =
      case List.last(boundaries) do
        nil -> graphemes
        %{end_index: end_index} -> Enum.drop(graphemes, end_index)
      end

    boundaries =
      if trailing |> Enum.join() |> String.trim() == "" do
        boundaries
      else
        boundaries ++
          [%{term_start: length(graphemes), end_index: length(graphemes), fallback?: true}]
      end

    last_index = length(boundaries) - 1

    boundaries
    |> Enum.with_index()
    |> Enum.map(fn {boundary, index} ->
      Map.put(boundary, :final?, index == last_index)
    end)
  end

  defp scan_sentence_boundaries([], _index, acc), do: Enum.reverse(acc)

  defp scan_sentence_boundaries([grapheme | rest] = all, index, acc) do
    if MapSet.member?(@sentence_terminal_punctuation, grapheme) do
      {run, remaining} = Enum.split_while(all, &sentence_end_grapheme?/1)
      end_index = index + length(run)
      boundary = %{term_start: index, end_index: end_index, fallback?: false}
      scan_sentence_boundaries(remaining, end_index, [boundary | acc])
    else
      scan_sentence_boundaries(rest, index + 1, acc)
    end
  end

  defp sentence_end_grapheme?(grapheme) do
    MapSet.member?(@sentence_terminal_punctuation, grapheme) or
      MapSet.member?(@sentence_closing_quotes, grapheme)
  end

  defp normalize_timed_tokens(tokens) when is_list(tokens) do
    tokens
    |> Enum.with_index()
    |> Enum.flat_map(fn {token, index} ->
      char_start = integer_field(token, :char_start)
      char_end = integer_field(token, :char_end)
      raw_start = integer_field(token, :start_ms)
      raw_end = integer_field(token, :end_ms)

      cond do
        not is_integer(raw_start) and not is_integer(raw_end) ->
          []

        true ->
          token_start = if is_integer(raw_start), do: raw_start, else: raw_end

          token_end =
            if is_integer(raw_end) and raw_end >= token_start, do: raw_end, else: token_start

          [
            %{
              char_start: char_start,
              char_end: char_end,
              start_ms: token_start,
              end_ms: token_end,
              position: integer_field(token, :position) || index
            }
          ]
      end
    end)
  end

  defp normalize_timed_tokens(_), do: []

  defp integer_field(value, key) when is_map(value) do
    case Map.get(value, key) do
      number when is_integer(number) -> number
      _ -> nil
    end
  end

  defp integer_field(_value, _key), do: nil

  defp boundary_time_ms(boundary, timed_tokens, start_ms, end_ms) do
    token = token_before(boundary.term_start, timed_tokens)

    cond do
      token != nil and boundary.final? ->
        pause_time(start_ms, end_ms, start_ms + token.end_ms, end_ms)

      token != nil ->
        limit =
          case next_token_after(boundary.end_index, timed_tokens) do
            nil -> end_ms
            next_token -> start_ms + next_token.start_ms
          end

        pause_time(start_ms, end_ms, start_ms + token.end_ms, min(end_ms, limit))

      boundary.final? ->
        case max_token_end_ms(timed_tokens) do
          nil -> end_ms
          token_end -> pause_time(start_ms, end_ms, start_ms + token_end, end_ms)
        end

      true ->
        nil
    end
  end

  defp pause_time(start_ms, end_ms, speech_end_ms, limit_ms) do
    max(start_ms + 1, min(min(speech_end_ms + @sentence_pause_lead_ms, limit_ms), end_ms))
  end

  defp token_before(term_start, timed_tokens) do
    timed_tokens
    |> Enum.filter(fn token ->
      is_integer(token.char_start) and token.char_start < term_start
    end)
    |> Enum.max_by(
      fn token ->
        {token.char_start, token.char_end || token.char_start, token.position}
      end,
      fn -> nil end
    )
  end

  defp next_token_after(boundary_end, timed_tokens) do
    timed_tokens
    |> Enum.filter(fn token ->
      is_integer(token.char_start) and token.char_start >= boundary_end
    end)
    |> Enum.min_by(fn token -> {token.char_start, token.position} end, fn -> nil end)
  end

  defp max_token_end_ms([]), do: nil
  defp max_token_end_ms(timed_tokens), do: timed_tokens |> Enum.map(& &1.end_ms) |> Enum.max()

  @doc "Parses and validates a shadow-reading pause in seconds. Returns nil when invalid."
  def parse_pause_seconds(value) when is_number(value),
    do: validate_pause_seconds(value * 1.0)

  def parse_pause_seconds(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {seconds, ""} -> validate_pause_seconds(seconds)
      _ -> nil
    end
  end

  def parse_pause_seconds(_), do: nil

  @shadow_pause_presets [2.0, 3.0, 5.0, 8.0]

  @doc "Built-in shadow-reading pause presets in seconds."
  def shadow_pause_presets, do: @shadow_pause_presets

  @doc "Returns true when the value matches a built-in shadow-reading pause preset."
  def pause_preset?(seconds) when is_number(seconds) do
    Enum.any?(@shadow_pause_presets, fn preset -> abs(seconds * 1.0 - preset) < 0.001 end)
  end

  def pause_preset?(value) when is_binary(value) do
    case parse_pause_seconds(value) do
      nil -> false
      seconds -> pause_preset?(seconds)
    end
  end

  def pause_preset?(_value), do: false

  defp validate_pause_seconds(seconds)
       when is_float(seconds) and seconds >= 1.0 and seconds <= 30.0,
       do: seconds

  defp validate_pause_seconds(_), do: nil

  @doc "Formats a shadow-reading pause in seconds, e.g. `3.0` -> `\"3s\"`."
  def format_pause_seconds(seconds) when is_number(seconds),
    do: format_speed(seconds) <> "s"

  def format_pause_seconds(_), do: "3s"

  @doc "Parses a boolean preference value."
  def parse_boolean(value) when is_boolean(value), do: value
  def parse_boolean("true"), do: true
  def parse_boolean("false"), do: false
  def parse_boolean(_), do: nil

  @doc """
  Percent complete (0.0..100.0) for a chapter/sentence position across all
  chapters of a story. Returns 0.0 when the story (or current chapter) has no
  sentences.
  """
  def percent_complete(chapters, chapter_id, sentence_id) do
    total =
      chapters
      |> Enum.map(fn chapter -> length(Map.get(chapter, :sentences) || []) end)
      |> Enum.sum()

    chapter_index =
      Enum.find_index(chapters, fn chapter -> Map.get(chapter, :id) == chapter_id end) || 0

    chapter_sentences =
      chapters
      |> Enum.at(chapter_index, %{})
      |> Map.get(:sentences)
      |> Kernel.||([])

    if total == 0 or chapter_sentences == [] do
      0.0
    else
      before =
        chapters
        |> Enum.take(chapter_index)
        |> Enum.map(fn chapter -> length(Map.get(chapter, :sentences) || []) end)
        |> Enum.sum()

      sentence_index =
        Enum.find_index(chapter_sentences, fn sentence ->
          Map.get(sentence, :id) == sentence_id
        end) || 0

      percent = Float.round((before + sentence_index + 1) / total * 100, 1)
      percent |> max(0.0) |> min(100.0)
    end
  end

  defp token_offset(token, key) do
    Map.get(token, key)
  end

  defp clamp_offset(offset, minimum, maximum) when is_integer(offset) do
    offset |> max(minimum) |> min(maximum)
  end

  defp clamp_offset(_offset, minimum, _maximum), do: minimum

  defp append_gap(acc, from, to, _graphemes) when to <= from, do: {acc, from}

  defp append_gap(acc, from, to, graphemes) do
    text = slice_text(graphemes, from, to)

    if text == "" do
      {acc, to}
    else
      {[%{type: :text, text: text} | acc], to}
    end
  end

  defp slice_text(graphemes, from, to) do
    graphemes
    |> Enum.slice(from, max(to - from, 0))
    |> Enum.join()
  end
end
