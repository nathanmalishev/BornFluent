defmodule LanguageApp.Content.AuthoredMarkdown do
  @moduledoc """
  Parses pre-authored graded-reader Markdown into story source maps that can be
  fed through the content pipeline.

  Expected Markdown shape (the same shape used by the 360 course companion):

      ## HSK 1

      ### 对话 / Dialogues

      #### 1. 你好！

      思齐：你好！我叫思齐。

      雪丽：你好！我叫雪丽。

      ### 故事 / Stories

      #### 1. 我的家

      我家有五口人：爸爸、妈妈、姐姐、弟弟和我。

  Dialogue lines use a speaker label followed by a colon (`：` or `:`); story
  paragraphs are assigned to `"narrator"`. Stage directions in full-width
  parentheses are skipped. Sentence splitting keeps Chinese sentence-ending
  punctuation and closing quotes.

  Each returned entry is a map:

      %{
        level: 1,
        kind: :dialogue,
        number: 1,
        sequence: 1,
        slug: "authored-hsk1-01",
        title: "你好！",
        narrator_gender: "female",
        characters: [%{"name" => "思齐", "gender" => "female"}, ...],
        sentences: [%{"speaker" => "思齐", "zh_text" => "你好！"}, ...]
      }
  """

  alias LanguageApp.Content.Cast

  @female_speakers ~w(妈妈 阿姨 老师 售货员 服务员 雪丽 思齐 小美 诺敏 爱华 张迎迎 大家)
  @male_speakers ~w(大卫 马修 西田 王小天 李君 大夫)

  @name_pinyin %{
    "大卫" => "dàwèi",
    "马修" => "mǎxiū",
    "思齐" => "sīqí",
    "西田" => "xītián",
    "雪丽" => "xuělì",
    "王小天" => "wángxiǎotiān",
    "张迎迎" => "zhāngyíngyíng",
    "爱华" => "àihuá",
    "李君" => "lǐjūn",
    "诺敏" => "nuòmǐn",
    "小美" => "xiǎoměi",
    "小明" => "xiǎomíng",
    "小白" => "xiǎobái",
    "王老师" => "wánglǎoshī",
    "北京" => "běijīng",
    "北京大学" => "běijīng dàxué",
    "国家图书馆" => "guójiā túshūguǎn",
    "俄罗斯" => "éluósī",
    "日本" => "rìběn",
    "埃及" => "āijí",
    "澳大利亚" => "àodàlìyà",
    "巴西" => "bāxī",
    "法国" => "fǎguó",
    "韩国" => "hánguó",
    "加拿大" => "jiānádà",
    "美国" => "měiguó",
    "尼日利亚" => "nírìlìyà",
    "泰国" => "tàiguó",
    "英国" => "yīngguó",
    "中国" => "zhōngguó",
    "广州" => "guǎngzhōu",
    "杭州" => "hángzhōu",
    "昆明" => "kūnmíng",
    "莫斯科" => "mòsīkē",
    "上海" => "shànghǎi",
    "西安" => "xī'ān",
    "巴黎" => "bālí",
    "东京" => "dōngjīng",
    "桂林" => "guìlín",
    "拉萨" => "lāsà",
    "伦敦" => "lúndūn",
    "曼谷" => "màngǔ",
    "纽约" => "niǔyuē",
    "苏州" => "sūzhōu",
    "悉尼" => "xīní",
    "香港" => "xiānggǎng",
    "汉语" => "hànyǔ",
    "英语" => "yīngyǔ",
    "法语" => "fǎyǔ",
    "意大利语" => "yìdàlìyǔ",
    "意大利面" => "yìdàlìmiàn",
    "饭馆儿" => "fànguǎnr",
    "汉堡" => "hànbǎo",
    "橙子" => "chéngzi",
    "草莓" => "cǎoméi",
    "菠萝" => "bōluó",
    "普洱茶" => "pǔ'ěrchá",
    "爸妈" => "bàmā",
    "李哥哥" => "lǐgēge",
    "沙拉" => "shālā",
    "比萨" => "bǐsà",
    "靠窗" => "kàochuāng",
    "下午" => "xiàwǔ",
    "中午" => "zhōngwǔ",
    "玩儿" => "wánr",
    "好玩儿" => "hǎowánr",
    "意大利" => "yìdàlì"
  }

  @type sentence :: %{String.t() => String.t()}
  @type entry :: %{
          level: 1..9,
          kind: :dialogue | :story,
          number: non_neg_integer(),
          sequence: non_neg_integer(),
          slug: String.t(),
          title: String.t(),
          narrator_gender: String.t(),
          characters: [%{String.t() => String.t()}],
          sentences: [sentence()]
        }

  @doc "Parses a Markdown file into authored story entries."
  @spec parse_file(Path.t()) :: [entry()]
  def parse_file(path) when is_binary(path) do
    path |> File.read!() |> parse()
  end

  @doc "Parses Markdown text into authored story entries."
  @spec parse(String.t()) :: [entry()]
  def parse(markdown) when is_binary(markdown) do
    markdown
    |> String.split(~r/\r?\n/)
    |> Enum.reduce(
      %{level: nil, kind: nil, current: nil, entries: [], counters: %{}},
      &consume_line/2
    )
    |> finish()
  end

  @doc "Pinyin lookup for proper names/places used by the 360 companion."
  @spec name_pinyin() :: %{String.t() => String.t()}
  def name_pinyin, do: @name_pinyin

  @doc """
  Builds custom tokenizer entries for proper names and places so story tokens
  render with pinyin even though they are not in the HSK dictionary.
  """
  @spec custom_entries() :: [map()]
  def custom_entries do
    Enum.map(@name_pinyin, fn {simplified, pinyin} ->
      %{
        id: nil,
        simplified: simplified,
        traditional: simplified,
        pinyin: pinyin,
        hsk_level: nil,
        frequency_rank: nil
      }
    end)
  end

  ## Parsing

  defp consume_line(line, state) do
    line = String.trim_trailing(line)

    cond do
      match = Regex.run(~r/^##\s+HSK\s+(\d+)\s*$/, line) ->
        [_, level] = match
        state = finalize_current(state)
        %{state | level: String.to_integer(level), kind: nil, current: nil}

      Regex.match?(~r/^###\s+/, line) ->
        kind =
          cond do
            String.contains?(line, "对话") or String.contains?(line, "Dialogue") -> :dialogue
            String.contains?(line, "故事") or String.contains?(line, "Stories") -> :story
            true -> state.kind
          end

        state = finalize_current(state)
        %{state | kind: kind, current: nil}

      match = Regex.run(~r/^####\s+(\d+)\.\s+(.+?)\s*$/, line) ->
        [_, number, title] = match
        state = finalize_current(state)

        if is_integer(state.level) and state.kind != nil do
          sequence = Map.get(state.counters, state.level, 0) + 1

          entry = %{
            level: state.level,
            kind: state.kind,
            number: String.to_integer(number),
            sequence: sequence,
            title: String.trim(title),
            sentences: [],
            speakers: []
          }

          %{
            state
            | current: entry,
              counters: Map.put(state.counters, state.level, sequence)
          }
        else
          %{state | current: nil}
        end

      String.starts_with?(line, "#") or String.starts_with?(line, "---") or
          String.starts_with?(line, ">") ->
        state

      true ->
        add_body_line(state, line)
    end
  end

  defp add_body_line(%{current: nil} = state, _line), do: state

  defp add_body_line(%{current: current} = state, line) do
    trimmed = String.trim(line)

    cond do
      trimmed == "" ->
        state

      Regex.match?(~r/^（.*）$/u, trimmed) ->
        state

      current.kind == :dialogue ->
        case Regex.run(~r/^([^：:\s][^：:]{0,15})[：:]\s*(.+)$/u, trimmed) do
          [_, speaker, body] ->
            speaker = String.trim(speaker)

            sentences =
              body
              |> split_sentences()
              |> Enum.map(fn zh_text -> %{"speaker" => speaker, "zh_text" => zh_text} end)

            current =
              current
              |> Map.update!(:sentences, &(&1 ++ sentences))
              |> Map.put(:speakers, add_speaker(current.speakers, speaker))

            %{state | current: current}

          _ ->
            sentences =
              trimmed
              |> split_sentences()
              |> Enum.map(fn zh_text -> %{"speaker" => "narrator", "zh_text" => zh_text} end)

            current = Map.update!(current, :sentences, &(&1 ++ sentences))
            %{state | current: current}
        end

      true ->
        sentences =
          trimmed
          |> split_sentences()
          |> Enum.map(fn zh_text -> %{"speaker" => "narrator", "zh_text" => zh_text} end)

        current = Map.update!(current, :sentences, &(&1 ++ sentences))
        %{state | current: current}
    end
  end

  defp add_speaker(speakers, speaker) do
    if speaker in speakers or speaker == "narrator" do
      speakers
    else
      speakers ++ [speaker]
    end
  end

  defp finalize_current(%{current: nil} = state), do: state

  defp finalize_current(%{current: current} = state) do
    entry = finalize_entry(current)
    %{state | current: nil, entries: state.entries ++ [entry]}
  end

  defp finish(state) do
    state = finalize_current(state)
    state.entries
  end

  defp finalize_entry(current) do
    characters =
      current.speakers
      |> Enum.map(fn speaker ->
        %{"name" => speaker, "gender" => gender_for_speaker(speaker)}
      end)

    narrator_gender =
      case current.kind do
        :story -> narrator_gender_for(current.title)
        :dialogue -> "female"
      end

    seq = Integer.to_string(current.sequence)

    %{
      level: current.level,
      kind: current.kind,
      number: current.number,
      sequence: current.sequence,
      slug: "authored-hsk#{current.level}-#{String.pad_leading(seq, 2, "0")}",
      title: current.title,
      narrator_gender: narrator_gender,
      characters: characters,
      sentences: current.sentences
    }
  end

  defp gender_for_speaker(speaker) do
    cond do
      speaker in @female_speakers -> "female"
      speaker in @male_speakers -> "male"
      true -> Cast.gender_for_role(speaker) || "female"
    end
  end

  defp narrator_gender_for(title) do
    if rem(:erlang.phash2(title), 2) == 0, do: "female", else: "male"
  end

  @doc """
  Splits Chinese text into sentences while retaining terminal punctuation and
  trailing closing quotes.
  """
  @spec split_sentences(String.t()) :: [String.t()]
  def split_sentences(text) when is_binary(text) do
    ~r/[^。！？…]+(?:[。！？…]+[”’」』]?)+|[^。！？…]+$/u
    |> Regex.scan(text)
    |> Enum.map(fn [sentence] -> String.trim(sentence) end)
    |> Enum.reject(&(&1 == ""))
  end
end
