defmodule LanguageApp.Practice.Pinyin do
  @moduledoc """
  Deterministic pinyin utilities for the Practice feature.

  ## Conversions

    * Tone-marked pinyin ↔ numeric pinyin (`to_display/1`, `to_numeric/1`,
      `syllable_to_display/1`, `syllable_to_numeric/1`, `apply_tone/2`).
    * `ü` / `v` / `u:` are accepted interchangeably; canonical numeric output
      uses ASCII `v` (e.g. `lǜ` → `lv4`), display output uses `ü`.
    * Unmarked syllables are neutral tone 5 (`ma` → `ma5`).
    * Punctuation and spacing between syllables are preserved by
      `to_display/1` / `to_numeric/1` and stripped by `strip_punctuation/1`.

  ## Segmentation

  `split_syllables/2` segments tone-marked or numeric pinyin strings (including
  concatenated forms such as `nǐhǎo` / `àihào` / `ni3hao3`) using the standard
  Mandarin syllable inventory plus a tone-mark-aware dynamic program. Erhua
  syllables such as `diǎnr` are recognized (trailing `r`).

  ## Alignment

  `syllables_from_text_and_pinyin/2` and `citation_tones_from_tokens/1` align
  pinyin syllables to Hanzi and return
  `[%{hanzi: String.t(), citation_pinyin: String.t(), citation_tone: 1..5}]`.
  They return `{:error, reason}` instead of guessing when counts, tokens, or
  pinyin fail to align. Punctuation and whitespace in the Hanzi text are not
  syllables and are ignored during alignment.

  Erhua (`一点儿` / `yīdiǎnr`): the erhua syllable maps to the preceding Hanzi
  with the full erhua pinyin (`diǎnr`, tone 3), and the following `儿` gets
  `citation_pinyin: "r"`, `citation_tone: 2` so Hanzi alignment stays 1:1.
  Live TonePerfect validation (2026-12-18) returned `er2` for the erhua `儿`
  in 一点儿; `Practice.Sandhi` accepts both 2 and neutral 5 for 儿.
  """

  @han_regex ~r/^\p{Han}$/u

  @base_mark_characters %{
    "a" => {"ā", "á", "ǎ", "à"},
    "e" => {"ē", "é", "ě", "è"},
    "i" => {"ī", "í", "ǐ", "ì"},
    "o" => {"ō", "ó", "ǒ", "ò"},
    "u" => {"ū", "ú", "ǔ", "ù"},
    "v" => {"ǖ", "ǘ", "ǚ", "ǜ"}
  }

  @tone_mark_to_base (for {base, marks} <- @base_mark_characters,
                          {mark, tone} <- Enum.zip(Tuple.to_list(marks), [1, 2, 3, 4]),
                          into: %{} do
                        {mark, {base, tone}}
                      end)

  @base_tone_to_mark (for {base, marks} <- @base_mark_characters,
                          {mark, tone} <- Enum.zip(Tuple.to_list(marks), [1, 2, 3, 4]),
                          into: %{} do
                        {{base, tone}, mark}
                      end)

  @inventory_list ~w(
    a ai an ang ao
    ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu
    ca cai can cang cao ce cen ceng ci cong cou cu cuan cui cun cuo
    cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo
    da dai dan dang dao de dei den deng di dian diao die ding diu dong dou du duan dui dun duo
    e ei en eng er
    fa fan fang fei fen feng fo fou fu
    ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo
    ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo
    ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun
    ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo
    la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu lv luan lve lun luo
    ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu
    na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nv nuan nve nun nuo
    o ou
    pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu
    qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun
    ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo
    sa sai san sang sao se sen seng si song sou su suan sui sun suo
    sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo
    ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo
    wa wai wan wang wei wen weng wo wu
    xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun
    ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun
    za zai zan zang zao ze zei zen zeng zi zong zou zu zuan zui zun zuo
    zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo
  )

  @inventory MapSet.new(@inventory_list)

  @type citation_entry :: %{
          hanzi: String.t(),
          citation_pinyin: String.t(),
          citation_tone: 1..5
        }

  @type format :: :display | :numeric

  @type parsed_syllable :: %{
          base: String.t(),
          tone: 1..5,
          erhua?: boolean()
        }

  ## Public conversion API

  @doc """
  Converts tone-marked or numeric pinyin to display (tone-marked) pinyin.

  Returns `{:ok, string}` or `{:error, reason}`. Syllables within one
  concatenated run are separated by a single space; punctuation and spaces
  between runs are preserved.
  """
  @spec to_display(String.t()) :: {:ok, String.t()} | {:error, term()}
  def to_display(pinyin) when is_binary(pinyin), do: format_string(pinyin, :display)

  @doc "Converts tone-marked or numeric pinyin to space-separated numeric pinyin."
  @spec to_numeric(String.t()) :: {:ok, String.t()} | {:error, term()}
  def to_numeric(pinyin) when is_binary(pinyin), do: format_string(pinyin, :numeric)

  @doc "Converts a single syllable to display pinyin (e.g. `\"ni3\"` → `\"nǐ\"`)."
  @spec syllable_to_display(String.t()) :: String.t()
  def syllable_to_display(syllable) when is_binary(syllable) do
    syllable
    |> parse_single_syllable!()
    |> format_display()
  end

  @doc "Converts a single syllable to numeric pinyin (e.g. `\"nǐ\"` → `\"ni3\"`)."
  @spec syllable_to_numeric(String.t()) :: String.t()
  def syllable_to_numeric(syllable) when is_binary(syllable) do
    syllable
    |> parse_single_syllable!()
    |> format_numeric()
  end

  @doc """
  Replaces the tone of a single syllable and returns display pinyin.

  `apply_tone("ni3", 2)` → `"ní"`, `apply_tone("nǐ", 2)` → `"ní"`.
  """
  @spec apply_tone(String.t(), 1..5) :: String.t()
  def apply_tone(syllable, tone) when is_binary(syllable) and tone in 1..5 do
    parsed = parse_single_syllable!(syllable)
    format_display(%{parsed | tone: tone})
  end

  @doc "Returns the tone number (1–5) of a single syllable (unmarked → 5)."
  @spec tone_of(String.t()) :: 1..5
  def tone_of(syllable) when is_binary(syllable) do
    parse_single_syllable!(syllable).tone
  end

  @doc "Strips punctuation from pinyin while preserving spaces and tone marks."
  @spec strip_punctuation(String.t()) :: String.t()
  def strip_punctuation(pinyin) when is_binary(pinyin) do
    pinyin
    |> String.normalize(:nfc)
    |> String.downcase()
    |> String.replace("u:", "ü")
    |> String.replace(~r/['’\-_]/u, " ")
    |> String.replace(~r/[^a-zāáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜüv1-5\s]/u, "")
    |> String.trim()
  end

  @doc """
  Splits a tone-marked or numeric pinyin string into syllables.

  Options:

    * `:format` - `:display` (default, tone-marked) or `:numeric`

  Returns `{:ok, [syllable]}` or `{:error, reason}` when a run cannot be
  segmented against the Mandarin syllable inventory.
  """
  @spec split_syllables(String.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def split_syllables(pinyin, opts \\ []) when is_binary(pinyin) do
    format = Keyword.get(opts, :format, :display)

    with {:ok, syllables} <- parse_syllables(pinyin) do
      formatted =
        Enum.map(syllables, fn syllable ->
          case format do
            :numeric -> format_numeric(syllable)
            _ -> format_display(syllable)
          end
        end)

      {:ok, formatted}
    end
  end

  ## Alignment API

  @doc """
  Aligns Hanzi in `text` with pinyin syllables.

  Returns `[%{hanzi, citation_pinyin, citation_tone}]` or `{:error, reason}`
  when the pinyin is invalid or the syllable count does not match the Hanzi
  count. Punctuation/whitespace in `text` is ignored; `citation_pinyin` is
  display (tone-marked) pinyin.
  """
  @spec syllables_from_text_and_pinyin(String.t(), String.t()) ::
          {:ok, [citation_entry()]} | {:error, term()}
  def syllables_from_text_and_pinyin(text, pinyin)
      when is_binary(text) and is_binary(pinyin) do
    with {:ok, syllables} <- parse_syllables(pinyin),
         hanzi = hanzi_graphemes(text),
         {:ok, entries} <- align_hanzi(hanzi, syllables) do
      {:ok, entries}
    end
  end

  @doc """
  Builds per-Hanzi citation pinyin/tones from sentence tokens.

  Uses `tokens[].surface`, `tokens[].pinyin`, and `tokens[].char_start` /
  `tokens[].char_end` (validated when present). Returns
  `[%{hanzi, citation_pinyin, citation_tone}]` or `{:error, reason}` when a
  token has missing/invalid pinyin or offsets or syllables fail to align.
  """
  @spec citation_tones_from_tokens([map()]) :: {:ok, [citation_entry()]} | {:error, term()}
  def citation_tones_from_tokens(tokens) when is_list(tokens) do
    ordered = order_tokens(tokens)

    result =
      Enum.reduce_while(ordered, {:ok, []}, fn token, {:ok, acc} ->
        surface = token_field(token, :surface)
        pinyin = token_field(token, :pinyin)
        char_start = token_field(token, :char_start)
        char_end = token_field(token, :char_end)

        cond do
          not is_binary(surface) ->
            {:cont, {:ok, acc}}

          invalid_offsets?(char_start, char_end, surface) ->
            {:halt, {:error, {:invalid_token_offsets, surface, char_start, char_end}}}

          hanzi_graphemes(surface) == [] ->
            {:cont, {:ok, acc}}

          not is_binary(pinyin) or String.trim(pinyin) == "" ->
            {:halt, {:error, {:missing_pinyin, surface}}}

          true ->
            with {:ok, syllables} <- parse_syllables(pinyin),
                 {:ok, entries} <- align_hanzi(hanzi_graphemes(surface), syllables) do
              {:cont, {:ok, acc ++ entries}}
            else
              {:error, reason} -> {:halt, {:error, {:token_alignment_failed, surface, reason}}}
            end
        end
      end)

    result
  end

  def citation_tones_from_tokens(_), do: {:error, :invalid_tokens}

  ## Parsing internals

  defp format_string(pinyin, format) do
    with {:ok, items} <- parse_items(pinyin) do
      output =
        items
        |> Enum.map(fn
          {:sep, separator} ->
            separator

          {:run, syllables} ->
            Enum.map_join(syllables, " ", &format_syllable(&1, format))
        end)
        |> Enum.join()

      {:ok, output}
    end
  end

  defp parse_syllables(pinyin) when is_binary(pinyin) do
    with {:ok, items} <- parse_items(pinyin) do
      syllables =
        for {:run, syllables} <- items,
            syllable <- syllables,
            do: syllable

      {:ok, syllables}
    end
  end

  defp parse_single_syllable!(syllable) when is_binary(syllable) do
    case parse_syllables(syllable) do
      {:ok, [parsed]} ->
        parsed

      {:ok, _many} ->
        raise ArgumentError, "expected a single pinyin syllable, got: #{inspect(syllable)}"

      {:error, reason} ->
        raise ArgumentError, "invalid pinyin syllable #{inspect(syllable)}: #{inspect(reason)}"
    end
  end

  defp parse_items(pinyin) do
    tokens = extract_tokens(pinyin)
    items = split_items(tokens)

    Enum.reduce_while(items, {:ok, []}, fn
      {:sep, separator}, {:ok, acc} ->
        {:cont, {:ok, [{:sep, separator} | acc]}}

      {:run, run_tokens}, {:ok, acc} ->
        case parse_run(run_tokens) do
          {:ok, syllables} -> {:cont, {:ok, [{:run, syllables} | acc]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp extract_tokens(pinyin) do
    pinyin
    |> String.normalize(:nfc)
    |> String.downcase()
    |> String.replace("u:", "ü")
    |> String.graphemes()
    |> Enum.map(fn char ->
      cond do
        Map.has_key?(@tone_mark_to_base, char) ->
          {base, tone} = Map.fetch!(@tone_mark_to_base, char)
          {:letter, base, tone}

        char == "ü" or char == "v" ->
          {:letter, "v", nil}

        Regex.match?(~r/^[a-z]$/, char) ->
          {:letter, char, nil}

        Regex.match?(~r/^[1-5]$/, char) ->
          {:digit, String.to_integer(char), nil}

        true ->
          {:other, char, nil}
      end
    end)
  end

  defp split_items(tokens) do
    tokens
    |> Enum.chunk_by(fn
      {:other, _, _} -> :separator
      _ -> :run
    end)
    |> Enum.map(fn chunk ->
      case hd(chunk) do
        {:other, _, _} ->
          {:sep, Enum.map_join(chunk, fn {:other, char, _} -> char end)}

        _ ->
          {:run, chunk}
      end
    end)
  end

  defp parse_run(run_tokens) do
    if Enum.any?(run_tokens, fn
         {:digit, _, _} -> true
         _ -> false
       end) do
      parse_numeric_run(run_tokens)
    else
      parse_marked_run(run_tokens)
    end
  end

  defp parse_numeric_run(run_tokens) do
    {syllables, remaining} =
      Enum.reduce(run_tokens, {[], []}, fn
        {:digit, tone, _}, {syllables, current} ->
          case close_letters(current, tone) do
            {:ok, syllable} -> {[syllable | syllables], []}
            {:error, _} = error -> throw({:pinyin_error, error})
            :empty -> {syllables, []}
          end

        {:letter, base, mark_tone}, {syllables, current} ->
          {syllables, [{base, mark_tone} | current]}
      end)

    syllables = Enum.reverse(syllables)

    case Enum.reverse(remaining) do
      [] ->
        {:ok, syllables}

      rest ->
        case parse_marked_run(Enum.map(rest, fn {base, tone} -> {:letter, base, tone} end)) do
          {:ok, trailing} -> {:ok, syllables ++ trailing}
          error -> error
        end
    end
  catch
    {:pinyin_error, error} -> error
  end

  defp close_letters([], _tone), do: :empty

  defp close_letters(letters_reversed, tone) do
    base = letters_reversed |> Enum.reverse() |> Enum.map_join(&elem(&1, 0))
    build_parsed_syllable(base, tone)
  end

  defp parse_marked_run(tokens) do
    base_chars =
      tokens
      |> Enum.map(fn {:letter, base, _} -> base end)
      |> List.to_tuple()

    marks =
      tokens
      |> Enum.map(fn {:letter, _, tone} -> tone end)
      |> List.to_tuple()

    count = tuple_size(base_chars)

    if count == 0 do
      {:ok, []}
    else
      dp =
        Enum.reduce(Enum.to_list((count - 1)..0//-1), %{count => {:ok, []}}, fn pos, dp ->
          max_len = min(7, count - pos)

          candidates =
            Enum.reduce(1..max_len, [], fn len, acc ->
              candidate = try_segment(pos, len, base_chars, marks, dp)
              if candidate, do: [candidate | acc], else: acc
            end)

          case candidates do
            [] ->
              Map.put(dp, pos, :error)

            list ->
              {_len, syllables} =
                Enum.min_by(list, fn {len, syllables} -> {length(syllables), -len} end)

              Map.put(dp, pos, {:ok, syllables})
          end
        end)

      case Map.fetch!(dp, 0) do
        {:ok, syllables} ->
          {:ok, syllables}

        :error ->
          base = base_chars |> Tuple.to_list() |> Enum.join()
          {:error, {:invalid_pinyin, base}}
      end
    end
  end

  defp try_segment(pos, len, base_chars, marks, dp) do
    tail = Map.get(dp, pos + len, :error)
    segment_marks = slice_marks(marks, pos, len)

    with true <- count_marks(segment_marks) <= 1,
         {:ok, tail_syllables} <- tail,
         base <- slice_chars(base_chars, pos, len),
         {:ok, syllable} <- build_parsed_syllable(base, first_mark(segment_marks)) do
      {len, [syllable | tail_syllables]}
    else
      _ -> nil
    end
  end

  defp slice_chars(chars, pos, len) do
    pos..(pos + len - 1)//1
    |> Enum.map_join(fn index -> elem(chars, index) end)
  end

  defp slice_marks(marks, pos, len) do
    pos..(pos + len - 1)//1
    |> Enum.map(fn index -> elem(marks, index) end)
  end

  defp count_marks(marks), do: Enum.count(marks, &(not is_nil(&1)))
  defp first_mark(marks), do: Enum.find(marks, &(not is_nil(&1)))

  defp build_parsed_syllable(base, tone) do
    tone = if is_integer(tone) and tone in 1..5, do: tone, else: 5

    cond do
      MapSet.member?(@inventory, base) ->
        {:ok, %{base: base, tone: tone, erhua?: false}}

      erhua_base(base) != nil ->
        {:ok, %{base: erhua_base(base), tone: tone, erhua?: true}}

      true ->
        {:error, {:invalid_pinyin, base}}
    end
  end

  defp erhua_base(base) do
    with true <- String.ends_with?(base, "r"),
         false <- base in ["r", "er"],
         stripped = String.slice(base, 0, String.length(base) - 1),
         true <- MapSet.member?(@inventory, stripped) do
      stripped
    else
      _ -> nil
    end
  end

  ## Formatting

  defp format_syllable(syllable, :numeric), do: format_numeric(syllable)
  defp format_syllable(syllable, _format), do: format_display(syllable)

  defp format_display(%{base: base, tone: tone, erhua?: erhua}) do
    display_base(base, tone) <> if(erhua, do: "r", else: "")
  end

  defp format_numeric(%{base: base, tone: tone, erhua?: erhua}) do
    base <> if(erhua, do: "r", else: "") <> Integer.to_string(tone)
  end

  defp display_base(base, 5) do
    String.replace(base, "v", "ü")
  end

  defp display_base(base, tone) do
    graphemes = String.graphemes(base)
    target_index = mark_target_index(graphemes)

    case target_index do
      nil ->
        String.replace(base, "v", "ü")

      index ->
        target = Enum.at(graphemes, index)
        marked = Map.fetch!(@base_tone_to_mark, {target, tone})
        graphemes = List.replace_at(graphemes, index, marked)

        graphemes
        |> Enum.join()
        |> String.replace("v", "ü")
    end
  end

  defp mark_target_index(graphemes) do
    cond do
      index = Enum.find_index(graphemes, &(&1 == "a")) ->
        index

      index = Enum.find_index(graphemes, &(&1 == "o")) ->
        index

      index = Enum.find_index(graphemes, &(&1 == "e")) ->
        index

      true ->
        graphemes
        |> Enum.with_index()
        |> Enum.filter(fn {char, _} -> char in ["i", "u", "v"] end)
        |> List.last()
        |> case do
          {_char, index} -> index
          nil -> nil
        end
    end
  end

  ## Hanzi alignment

  defp align_hanzi(hanzi, syllables) do
    total_hanzi = length(hanzi)
    total_syllables = length(syllables)

    case do_align_hanzi(hanzi, syllables, []) do
      {:ok, acc} ->
        {:ok, Enum.reverse(acc)}

      :error ->
        {:error, {:syllable_mismatch, total_hanzi, total_syllables}}
    end
  end

  defp do_align_hanzi([], [], acc), do: {:ok, acc}

  defp do_align_hanzi([hanzi | rest_hanzi], [syllable | rest_syllables], acc) do
    entry = %{
      hanzi: hanzi,
      citation_pinyin: format_display(syllable),
      citation_tone: syllable.tone
    }

    case {syllable.erhua?, rest_hanzi} do
      {true, ["儿" | after_erhua]} ->
        erhua_entry = %{hanzi: "儿", citation_pinyin: "r", citation_tone: 2}

        case do_align_hanzi(after_erhua, rest_syllables, [erhua_entry, entry | acc]) do
          {:ok, result} -> {:ok, result}
          :error -> :error
        end

      _ ->
        case do_align_hanzi(rest_hanzi, rest_syllables, [entry | acc]) do
          {:ok, result} -> {:ok, result}
          :error -> :error
        end
    end
  end

  defp do_align_hanzi(_, _, _), do: :error

  defp hanzi_graphemes(text) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.filter(&Regex.match?(@han_regex, &1))
  end

  defp hanzi_graphemes(_), do: []

  ## Token helpers

  defp order_tokens(tokens) do
    starts = Enum.map(tokens, &token_field(&1, :char_start))

    if Enum.all?(starts, &is_integer/1) do
      tokens
      |> Enum.with_index()
      |> Enum.sort_by(fn {token, order} -> {token_field(token, :char_start), order} end)
      |> Enum.map(&elem(&1, 0))
    else
      tokens
    end
  end

  defp invalid_offsets?(char_start, char_end, surface) do
    if is_integer(char_start) and is_integer(char_end) do
      char_end < char_start or char_end - char_start != String.length(surface)
    else
      false
    end
  end

  defp token_field(token, key) when is_map(token) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(token, key) -> Map.get(token, key)
      Map.has_key?(token, string_key) -> Map.get(token, string_key)
      true -> nil
    end
  end

  defp token_field(_, _), do: nil
end
