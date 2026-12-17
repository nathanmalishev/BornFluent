defmodule LanguageApp.Content.Timing do
  @moduledoc """
  Normalizes TTS word-boundary timings and maps them onto our tokenizer's
  tokens.

  ## Why character offsets instead of string equality

  Azure's lexicon segments Mandarin differently from our dictionary longest
  match: it may merge `吃` + `午饭` into one `吃午饭` boundary, or split a
  dictionary word. We therefore map exclusively by **grapheme character
  ranges** (`char_start`/`char_end`, end exclusive, from the tokenizer).

  ## Mapping rules

  For each token `T = [ts, te)` and each vendor boundary `W = [ws, we)` with
  timing `[w_start, w_end)`:

    * If `T` overlaps `W` on characters `[os, oe)`, the token receives the
      proportional sub-interval of `W`:

          sub_start = w_start + (os - ws) / (we - ws) * (w_end - w_start)
          sub_end   = w_start + (oe - ws) / (we - ws) * (w_end - w_start)

      A token spanning several overlapping boundaries gets the union: minimum
      `sub_start` to maximum `sub_end` (rounded to integer milliseconds,
      clamped to `0..duration_ms`). Thus a 3-character vendor word split into a
      1-character and 2-character token is divided 1/3 and 2/3 by characters,
      not equally and not with duplicated full ranges.

    * If a token has **no overlapping** vendor word (for example Azure skipped
      a character or mis-aligned a boundary), it is treated as a gap token:

        - between two boundaries: the gap `[prev.end_ms, next.start_ms]` is
          split proportionally by grapheme count among the consecutive tokens
          in that gap;
        - before the first boundary: `[0, first.start_ms]`, proportional;
        - after the last boundary: `[last.end_ms, duration_ms]`, proportional;
        - when the provider returned no usable boundaries at all: both
          `start_ms` and `end_ms` are `nil` (we never fabricate timings by
          dividing the whole duration).

  All timings are normalized to non-negative integer milliseconds; words are
  clamped to `audio_duration_ms`, and `end_ms >= start_ms`.
  """

  @type word :: %{
          required(:text) => String.t(),
          required(:char_start) => non_neg_integer(),
          required(:char_end) => non_neg_integer(),
          required(:start_ms) => non_neg_integer(),
          required(:end_ms) => non_neg_integer()
        }

  @type normalized :: %{
          optional(:voice) => String.t() | nil,
          optional(:audio_format) => String.t() | nil,
          optional(:text) => String.t() | nil,
          required(:audio_duration_ms) => non_neg_integer(),
          required(:words) => [word()]
        }

  @doc """
  Normalizes a raw timing payload (string- or atom-keyed map, typically the
  parsed output of `scripts/azure_tts_timing.py`).

  Returns `{:ok, %{audio_duration_ms: integer, words: [...]}}` or
  `{:error, reason}`. Words without a locatable character span in `text` are
  dropped from the timing list (gap filling still applies downstream).
  """
  @spec normalize(map(), keyword()) :: {:ok, normalized()} | {:error, term()}
  def normalize(payload, opts \\ [])

  def normalize(payload, opts) when is_map(payload) do
    duration_ms = fetch(payload, :audio_duration_ms)
    raw_words = fetch(payload, :words)
    text = fetch(payload, :text)

    cond do
      is_nil(duration_ms) ->
        {:error, {:missing_field, :audio_duration_ms}}

      not (is_number(duration_ms) and duration_ms > 0) ->
        {:error, :invalid_duration}

      not is_list(raw_words) ->
        {:error, {:missing_field, :words}}

      true ->
        duration_ms = round(duration_ms)
        graphemes = if is_binary(text), do: String.graphemes(text), else: []
        search_from = Keyword.get(opts, :search_from, 0)

        {words, _cursor} =
          Enum.reduce(raw_words, {[], search_from}, fn raw_word, {acc, cursor} ->
            case normalize_word(raw_word, graphemes, cursor, duration_ms) do
              {:ok, word, next_cursor} -> {[word | acc], next_cursor}
              :skip -> {acc, cursor}
            end
          end)

        {:ok,
         %{
           audio_duration_ms: duration_ms,
           words: Enum.reverse(words),
           voice: fetch(payload, :voice),
           audio_format: fetch(payload, :audio_format),
           text: text
         }}
    end
  end

  def normalize(_payload, _opts), do: {:error, :invalid_timings}

  @doc """
  Maps timing words onto tokens by grapheme character overlap.

  Returns tokens with `:start_ms` and `:end_ms` set (integers, or `nil` when no
  timing words were available). `duration_ms` is used to clamp timings.
  """
  @spec map_tokens([map()], [word()], non_neg_integer() | nil) :: [map()]
  def map_tokens(tokens, words, duration_ms \\ nil) when is_list(tokens) and is_list(words) do
    words = Enum.filter(words, &valid_word_span?/1)

    if words == [] do
      Enum.map(tokens, &Map.merge(&1, %{start_ms: nil, end_ms: nil}))
    else
      duration_ms =
        duration_ms ||
          words
          |> Enum.map(& &1.end_ms)
          |> Enum.max(fn -> 0 end)

      # First pass: tokens with direct character overlap.
      overlapped =
        Enum.map(tokens, fn token ->
          overlaps = overlapping_words(token, words)

          if overlaps == [] do
            {:gap, token}
          else
            {start_ms, end_ms} = overlap_interval(token, overlaps, duration_ms)
            {:timed, Map.merge(token, %{start_ms: start_ms, end_ms: end_ms})}
          end
        end)

      # Second pass: allocate gaps between nearest boundaries proportionally.
      allocate_gaps(overlapped, words, duration_ms)
    end
  end

  @doc """
  Computes cumulative `{audio_start_ms, audio_end_ms}` offsets for a list of
  clip durations (used to place sentence clips inside concatenated chapter
  audio). Offsets are integer milliseconds and start at 0.
  """
  @spec sentence_offsets([non_neg_integer()]) :: [
          %{audio_start_ms: non_neg_integer(), audio_end_ms: non_neg_integer()}
        ]
  def sentence_offsets(durations_ms) when is_list(durations_ms) do
    {offsets, _total} =
      Enum.map_reduce(durations_ms, 0, fn duration, cursor ->
        duration = max(0, round(duration || 0))
        offset = %{audio_start_ms: cursor, audio_end_ms: cursor + duration}
        {offset, cursor + duration}
      end)

    offsets
  end

  ## Internal helpers

  defp normalize_word(raw_word, graphemes, cursor, duration_ms) when is_map(raw_word) do
    text = fetch(raw_word, :text)
    offset_ms = fetch(raw_word, :offset_ms)
    duration_ms_raw = fetch(raw_word, :duration_ms)

    if is_binary(text) and is_number(offset_ms) and is_number(duration_ms_raw) and
         graphemes != [] do
      span = locate_span(raw_word, text, graphemes, cursor)

      case span do
        {char_start, char_end} ->
          start_ms = offset_ms |> round() |> max(0) |> min(duration_ms)
          raw_end = offset_ms + duration_ms_raw
          end_ms = raw_end |> round() |> max(start_ms) |> min(duration_ms)

          word = %{
            text: text,
            char_start: char_start,
            char_end: char_end,
            start_ms: start_ms,
            end_ms: max(start_ms, end_ms)
          }

          {:ok, word, max(cursor, char_end)}

        nil ->
          :skip
      end
    else
      :skip
    end
  end

  defp normalize_word(_, _, _, _), do: :skip

  defp locate_span(raw_word, text, graphemes, cursor) do
    word_graphemes = String.graphemes(text)
    length = length(word_graphemes)

    offset = fetch(raw_word, :text_offset)
    text_length = fetch(raw_word, :text_length)

    cond do
      is_integer(offset) and is_integer(text_length) and offset >= 0 and text_length > 0 and
          slice_matches?(graphemes, offset, text_length, text) ->
        {offset, offset + text_length}

      is_integer(offset) and offset >= 0 and
          slice_matches?(graphemes, offset, length, text) ->
        {offset, offset + length}

      true ->
        find_graphemes(graphemes, word_graphemes, cursor) ||
          find_graphemes(graphemes, word_graphemes, 0)
    end
  end

  defp slice_matches?(graphemes, offset, length, text) do
    if offset + length <= length(graphemes) do
      graphemes |> Enum.slice(offset, length) |> Enum.join() == text
    else
      false
    end
  end

  defp find_graphemes(graphemes, word_graphemes, from) do
    word_len = length(word_graphemes)
    total = length(graphemes)

    if word_len == 0 or from + word_len > total do
      nil
    else
      Enum.find_value(from..(total - word_len)//1, fn start ->
        if graphemes |> Enum.slice(start, word_len) |> Enum.join() ==
             Enum.join(word_graphemes) do
          {start, start + word_len}
        end
      end)
    end
  end

  defp valid_word_span?(%{char_start: s, char_end: e, start_ms: a, end_ms: b})
       when is_integer(s) and is_integer(e) and is_integer(a) and is_integer(b) and e > s do
    true
  end

  defp valid_word_span?(_), do: false

  defp overlapping_words(%{char_start: ts, char_end: te}, words) do
    Enum.filter(words, fn %{char_start: ws, char_end: we} ->
      ws < te and we > ts
    end)
  end

  defp overlap_interval(%{char_start: ts, char_end: te}, overlaps, duration_ms) do
    {starts, ends} =
      Enum.reduce(overlaps, {[], []}, fn word, {starts, ends} ->
        w_len = word.char_end - word.char_start
        w_duration = word.end_ms - word.start_ms

        os = max(ts, word.char_start)
        oe = min(te, word.char_end)

        sub_start = word.start_ms + (os - word.char_start) / w_len * w_duration
        sub_end = word.start_ms + (oe - word.char_start) / w_len * w_duration

        {[sub_start | starts], [sub_end | ends]}
      end)

    start_ms = starts |> Enum.min() |> round() |> max(0) |> min(duration_ms)
    end_ms = ends |> Enum.max() |> round() |> max(start_ms) |> min(duration_ms)
    {start_ms, max(start_ms, end_ms)}
  end

  defp allocate_gaps(entries, words, duration_ms) do
    # Group consecutive timed tokens and runs of consecutive gap tokens. Each
    # gap run is bounded by the nearest timed words before/after its character
    # range.
    entries
    |> Enum.chunk_by(fn
      {:timed, _token} -> :timed
      {:gap, _token} -> :gap
    end)
    |> Enum.flat_map(fn chunk ->
      case chunk do
        [{:timed, _token} | _] ->
          Enum.map(chunk, fn {:timed, token} -> token end)

        [{:gap, _token} | _] ->
          run = Enum.map(chunk, fn {:gap, token} -> token end)
          allocate_gap_run(run, words, duration_ms)
      end
    end)
  end

  defp allocate_gap_run(run, words, duration_ms) do
    first_token = hd(run)
    last_token = List.last(run)

    prev_word =
      words
      |> Enum.filter(&(&1.char_end <= first_token.char_start))
      |> Enum.max_by(&{&1.char_end, &1.end_ms}, fn -> nil end)

    next_word =
      words
      |> Enum.filter(&(&1.char_start >= last_token.char_end))
      |> Enum.min_by(&{&1.char_start, &1.start_ms}, fn -> nil end)

    interval_start = if prev_word, do: prev_word.end_ms, else: 0
    interval_end = if next_word, do: next_word.start_ms, else: duration_ms

    interval_start = interval_start |> max(0) |> min(duration_ms)
    interval_end = interval_end |> max(interval_start) |> min(duration_ms)

    allocate_run(run, interval_start, interval_end)
  end

  defp allocate_run(run, interval_start, interval_end) do
    total_weight =
      run
      |> Enum.map(&char_weight/1)
      |> Enum.sum()
      |> max(1)

    span = max(0, interval_end - interval_start)

    {allocated, _cursor} =
      Enum.map_reduce(run, 0, fn token, cumulative_weight ->
        weight = char_weight(token)
        start_offset = div(cumulative_weight * span, total_weight)
        next_cumulative = cumulative_weight + weight
        end_offset = div(next_cumulative * span, total_weight)

        start_ms = interval_start + start_offset
        end_ms = max(start_ms, interval_start + end_offset)

        {Map.merge(token, %{start_ms: start_ms, end_ms: end_ms}), next_cumulative}
      end)

    allocated
  end

  defp char_weight(%{char_start: s, char_end: e}) when is_integer(s) and is_integer(e) do
    max(1, e - s)
  end

  defp char_weight(_), do: 1

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        Map.get(map, Atom.to_string(key))
    end
  end
end
