defmodule LanguageApp.Library.ListeningRounds do
  @moduledoc """
  Builds listening-game rounds from published official story sentences,
  grouped by HSK category.

  Each HSK category keeps a randomized pool of up to 200 usable sentences, and
  a session draws its rounds from a fresh shuffle of that pool. Optional
  `:focus_sentence_ids` (for example the learner's persisted listening misses)
  are placed first, then the remaining slots are filled from the seeded fresh
  pool. Rounds are selected deterministically from the session seed and focus
  ids so reloading the same session URL restores the exact same ten sentences.
  Only published, non-custom stories with non-empty Chinese and English
  sentence text are eligible. Very short utterances and greeting/thanks-only
  answers (for example 你好, 谢谢, standalone short yes/no replies, and 有
  alone) are filtered out so the game does not ask trivial listening questions.

  When `:last_seen_by_sentence_id` is supplied, focus sentences are still
  reserved first (so unresolved misses govern the next game), then remaining
  slots prefer unseen sentences in seeded shuffled order, followed by seen
  sentences from least recently listened to most recently listened. A sentence
  just practiced therefore drops behind unseen and older regular sentences
  instead of repeating immediately. Tie-breaking within the same timestamp
  stays deterministic for the seed.

  `:sentence_ids` restores an exact previously chosen session order, keeping an
  in-progress game stable even after grading updates the learner's recency
  history.

  `list_rounds/1` accepts:

    * `:hsk_level` - required level within the language's level range (HSK
      1..9 for Chinese, CEFR 1..6 for Spanish/Russian/French); restricts
      sentences to that level
    * `:language` - language code (default `"zh"`); filters stories by
      `language_code`
    * `:seed` - non-negative integer (or numeric string) used for deterministic
      shuffling; omit for a random order
    * `:limit` - maximum number of rounds (default 10)
    * `:focus_sentence_ids` - optional ordered sentence ids (for example the
      learner's unresolved misses) placed first before seeded fresh sentences
    * `:exclude_sentence_ids` - optional sentence ids excluded from the
      non-focus fill pool (e.g. unresolved misses beyond the per-game focus cap)
    * `:last_seen_by_sentence_id` - optional `%{sentence_id => DateTime | integer}`
      map enabling unseen-first / least-recently-seen ordering
    * `:sentence_ids` - optional ordered sentence ids snapshot to restore exactly

  `available_counts/1` returns the number of usable sentences per level for the
  language (HSK 1..9 for Chinese, CEFR 1..6 for Spanish/Russian/French) so the
  setup screen can show counts and disable categories that cannot supply a full
  ten-question game.
  """

  import Ecto.Query

  alias LanguageApp.Languages
  alias LanguageApp.Library.{Chapter, Sentence, Story}
  alias LanguageApp.Repo

  @default_limit 10
  @minimum_questions 10
  @pool_limit 200
  @minimum_listening_han 3
  @minimum_spanish_words 3
  @minimum_spanish_letters 8

  # Tokens that only appear in greeting/thanks/leave-taking or trivial replies.
  @spanish_greeting_tokens MapSet.new(~w(
    hola buenas buenos dias tardes noches gracias muchas adios por favor de nada
    perdon disculpa lo siento si no vale claro bueno hasta luego pronto nos
    vemos bienvenido bienvenida bienvenidos bienvenidas mucho gusto encantado
    encantada que tal como estas esta a todos todas
  ))

  @spanish_excluded_utterances MapSet.new(~w(
    hola buenos dias buenas tardes buenas noches gracias muchas gracias adios
    por favor de nada perdon lo siento si no claro vale bueno hasta luego
    hasta pronto nos vemos bienvenido bienvenidos mucho gusto encantado
    encantada que tal como estas como esta
  ))

  @minimum_french_words 3
  @minimum_french_letters 8

  # Tokens that only appear in French greeting/thanks/leave-taking or trivial replies.
  @french_greeting_tokens MapSet.new(~w(
    bonjour bonsoir salut coucou merci beaucoup au revoir a bientot demain plus tard
    bon bonne journee soiree nuit chance voyage appetit sante
    oui non si pardon desole desolee excusez excuse moi
    s il vous te plait de rien je en prie
    bienvenue enchante enchantee
    comment allez vas vais va tu ca
    tres bien sur pas probleme d accord daccord c est
    quoi neuf tous toutes aussi
  ))

  @french_excluded_utterances MapSet.new([
                                "bonjour",
                                "bonsoir",
                                "salut",
                                "coucou",
                                "merci",
                                "merci beaucoup",
                                "au revoir",
                                "a bientot",
                                "a demain",
                                "a plus tard",
                                "bonne journee",
                                "bonne soiree",
                                "bonne nuit",
                                "bonne chance",
                                "bon voyage",
                                "bon appetit",
                                "bonne sante",
                                "de rien",
                                "je vous en prie",
                                "pardon",
                                "desole",
                                "desolee",
                                "excusez moi",
                                "oui",
                                "non",
                                "si",
                                "s il vous plait",
                                "s il te plait",
                                "bienvenue",
                                "enchante",
                                "enchantee",
                                "comment allez vous",
                                "comment vas tu",
                                "comment ca va",
                                "ca va",
                                "tres bien",
                                "c est bien",
                                "c est tres bien",
                                "d accord",
                                "bien sur",
                                "pas de probleme",
                                "quoi de neuf"
                              ])

  @excluded_greeting_fragments ~w(
    你好 您好 大家好 早上好 上午好 中午好 下午好 晚上好 晚安
    谢谢 多谢 感谢 不客气 不用客气 不用谢 别客气
    再见 拜拜 对不起 没关系 不好意思 欢迎光临
  )

  @trivial_utterances ~w(
    明天见 一会儿见 回头见 待会儿见 不见不散
    太好了 好主意 真厉害 真的吗 没问题 当然可以 我知道了 原来是这样
  )

  @type round :: %{
          question_key: String.t(),
          sentence: Sentence.t()
        }

  @doc "Number of questions in one listening game."
  @spec minimum_questions() :: pos_integer()
  def minimum_questions, do: @minimum_questions

  @doc "Default maximum number of rounds returned by `list_rounds/1`."
  @spec default_limit() :: pos_integer()
  def default_limit, do: @default_limit

  @doc "Maximum number of sentences kept in each HSK category pool."
  @spec pool_limit() :: pos_integer()
  def pool_limit, do: @pool_limit

  @doc """
  Builds a deterministic (when `:seed` is given) list of listening rounds for
  the given HSK level.
  """
  @spec list_rounds(keyword()) :: [round()]
  def list_rounds(opts \\ []) do
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit)) |> min(@pool_limit)
    language = normalize_language(Keyword.get(opts, :language, "zh"))
    hsk_level = normalize_hsk_level(Keyword.get(opts, :hsk_level), language)
    seed = normalize_seed(Keyword.get(opts, :seed))
    focus_ids = normalize_focus_ids(Keyword.get(opts, :focus_sentence_ids))
    exclude_ids = normalize_focus_ids(Keyword.get(opts, :exclude_sentence_ids))
    snapshot_ids = normalize_sentence_ids(Keyword.get(opts, :sentence_ids))

    if is_nil(hsk_level) or limit == 0 do
      []
    else
      sentences = fetch_sentences(hsk_level, language)

      selected =
        cond do
          snapshot_ids != [] ->
            select_snapshot_sentences(sentences, snapshot_ids, limit)

          Keyword.has_key?(opts, :last_seen_by_sentence_id) ->
            last_seen =
              opts
              |> Keyword.get(:last_seen_by_sentence_id)
              |> normalize_last_seen()

            recency_sentences(sentences, focus_ids, exclude_ids, last_seen, seed, limit)

          true ->
            default_sentences(sentences, focus_ids, exclude_ids, seed, limit)
        end

      selected
      |> Enum.with_index()
      |> Enum.map(fn {sentence, index} ->
        %{question_key: "#{index}-#{sentence.id}", sentence: sentence}
      end)
    end
  end

  @doc """
  Returns usable sentence counts keyed by the language's levels (HSK 1..9 for
  Chinese, CEFR 1..6 for Spanish/Russian/French).
  """
  @spec available_counts(String.t()) :: %{required(integer()) => non_neg_integer()}
  def available_counts(language \\ "zh") do
    language = normalize_language(language)

    counts =
      from(s in Sentence,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: story in Story,
        on: story.id == c.story_id,
        where: story.status == "published" and story.source != "custom",
        where: story.language_code == ^language,
        select: {coalesce(s.hsk_level, story.hsk_level), s}
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn {level, sentence}, acc ->
        if usable_sentence?(sentence, language) do
          Map.update(acc, level, 1, &(&1 + 1))
        else
          acc
        end
      end)

    Map.new(level_range(language), fn level -> {level, Map.get(counts, level, 0)} end)
  end

  defp fetch_sentences(hsk_level, language) do
    from(s in Sentence,
      join: c in Chapter,
      on: c.id == s.chapter_id,
      join: story in Story,
      on: story.id == c.story_id,
      where: story.status == "published" and story.source != "custom",
      where: story.language_code == ^language,
      where: coalesce(s.hsk_level, story.hsk_level) == ^hsk_level,
      where: not is_nil(s.zh_text) and s.zh_text != "",
      where: not is_nil(s.en_text) and s.en_text != "",
      order_by: [asc: story.id, asc: c.position, asc: s.position, asc: s.id],
      select: s
    )
    |> Repo.all()
    |> Enum.filter(&usable_sentence?(&1, language))
  end

  defp default_sentences(sentences, focus_ids, exclude_ids, seed, limit) do
    {focus, regular} = split_focus_sentences(sentences, focus_ids, limit)
    regular = exclude_regular(regular, exclude_ids)

    {shuffled, rng} = seeded_shuffle(regular, seed_rng(seed))

    {pool, _rng} =
      shuffled
      |> Enum.take(@pool_limit)
      |> seeded_shuffle(rng)

    remaining = max(limit - length(focus), 0)

    (focus ++ Enum.take(pool, remaining))
    |> Enum.take(limit)
  end

  defp recency_sentences(sentences, focus_ids, exclude_ids, last_seen, seed, limit) do
    {focus, regular} = split_focus_sentences(sentences, focus_ids, limit)
    regular = exclude_regular(regular, exclude_ids)

    {shuffled, rng} = seeded_shuffle(regular, seed_rng(seed))
    {pool, _rng} = seeded_shuffle(shuffled, rng)

    remaining =
      pool
      |> Enum.with_index()
      |> Enum.sort_by(fn {sentence, index} ->
        case Map.get(last_seen, sentence.id) do
          nil -> {0, 0, index}
          seen_at -> {1, seen_at, index}
        end
      end)
      |> Enum.map(fn {sentence, _index} -> sentence end)

    (focus ++ remaining)
    |> Enum.take(limit)
  end

  defp select_snapshot_sentences(sentences, snapshot_ids, limit) do
    by_id = Map.new(sentences, &{&1.id, &1})

    snapshot_ids
    |> Enum.map(&Map.get(by_id, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(limit)
  end

  defp normalize_last_seen(%{} = last_seen) do
    last_seen
    |> Enum.flat_map(fn
      {id, value} when is_integer(id) ->
        case normalize_seen_value(value) do
          nil -> []
          timestamp -> [{id, timestamp}]
        end

      _other ->
        []
    end)
    |> Map.new()
  end

  defp normalize_last_seen(_last_seen), do: %{}

  defp normalize_seen_value(%DateTime{} = dt), do: DateTime.to_unix(dt, :microsecond)

  defp normalize_seen_value(%NaiveDateTime{} = dt),
    do: NaiveDateTime.diff(dt, ~N[1970-01-01 00:00:00], :microsecond)

  defp normalize_seen_value(value) when is_integer(value), do: value
  defp normalize_seen_value(_value), do: nil

  defp normalize_sentence_ids(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp normalize_sentence_ids(_ids), do: []

  defp split_focus_sentences(sentences, focus_ids, limit) do
    by_id = Map.new(sentences, &{&1.id, &1})

    focus =
      focus_ids
      |> Enum.map(&Map.get(by_id, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.take(limit)

    focus_set = MapSet.new(focus, & &1.id)
    regular = Enum.reject(sentences, &MapSet.member?(focus_set, &1.id))

    {focus, regular}
  end

  defp exclude_regular(regular, exclude_ids) do
    exclude_set = MapSet.new(exclude_ids)
    Enum.reject(regular, &MapSet.member?(exclude_set, &1.id))
  end

  defp normalize_focus_ids(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp normalize_focus_ids(_ids), do: []

  defp usable_sentence?(%{zh_text: zh_text, en_text: en_text}, language) do
    usable_text?(zh_text) and usable_text?(en_text) and listening_content?(zh_text, language)
  end

  defp usable_sentence?(_sentence, _language), do: false

  defp listening_content?(text, language) when is_binary(text) do
    case normalize_language(language) do
      "zh" -> listening_content_zh?(text)
      "fr" -> listening_content_fr?(text)
      "es" -> listening_content_es?(text)
      _ -> false
    end
  end

  defp listening_content?(_text, _language), do: false

  defp listening_content_zh?(zh_text) do
    han = String.replace(zh_text, ~r/[^\x{4E00}-\x{9FFF}\x{3400}-\x{4DBF}]/u, "")

    String.length(han) >= @minimum_listening_han and
      han not in @trivial_utterances and
      not Enum.any?(@excluded_greeting_fragments, &String.contains?(han, &1))
  end

  defp listening_content_fr?(text) do
    trimmed = String.trim(text)
    words = String.split(trimmed, ~r/\s+/u, trim: true)
    letters = String.replace(text, ~r/[^\p{L}]/u, "")
    normalized = normalize_french_text(text)

    length(words) >= @minimum_french_words and
      String.length(letters) >= @minimum_french_letters and
      not MapSet.member?(@french_excluded_utterances, normalized) and
      not greeting_only_french?(normalized)
  end

  defp listening_content_es?(text) do
    trimmed = String.trim(text)
    words = String.split(trimmed, ~r/\s+/u, trim: true)
    letters = String.replace(text, ~r/[^\p{L}]/u, "")
    normalized = normalize_spanish_text(text)

    length(words) >= @minimum_spanish_words and
      String.length(letters) >= @minimum_spanish_letters and
      not MapSet.member?(@spanish_excluded_utterances, normalized) and
      not greeting_only_spanish?(normalized)
  end

  defp greeting_only_spanish?(normalized) do
    tokens = String.split(normalized, " ", trim: true)
    tokens != [] and Enum.all?(tokens, &MapSet.member?(@spanish_greeting_tokens, &1))
  end

  defp greeting_only_french?(normalized) do
    tokens = String.split(normalized, " ", trim: true)
    tokens != [] and Enum.all?(tokens, &MapSet.member?(@french_greeting_tokens, &1))
  end

  defp normalize_spanish_text(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}+/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  defp normalize_french_text(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}+/u, "")
    |> String.downcase()
    |> String.replace("œ", "oe")
    |> String.replace("æ", "ae")
    |> String.replace(~r/[^a-z0-9]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  defp normalize_language(language) when is_atom(language) and not is_nil(language),
    do: normalize_language(Atom.to_string(language))

  defp normalize_language(language) when is_binary(language) do
    Languages.normalize(language) || "zh"
  end

  defp normalize_language(_language), do: "zh"

  defp level_range(language) do
    case Languages.get(language) do
      nil -> 1..9
      module -> module.level_range()
    end
  end

  defp normalize_hsk_level(level, language) do
    Languages.parse_level(language, level)
  end

  defp usable_text?(text) when is_binary(text), do: String.trim(text) != ""
  defp usable_text?(_text), do: false

  defp normalize_limit(limit) when is_integer(limit) and limit >= 0, do: limit
  defp normalize_limit(_limit), do: @default_limit

  defp normalize_seed(seed) when is_integer(seed) and seed >= 0 do
    rem(seed, 1_000_000_000)
  end

  defp normalize_seed(seed) when is_binary(seed) do
    case Integer.parse(String.trim(seed)) do
      {parsed, ""} when parsed >= 0 -> rem(parsed, 1_000_000_000)
      _ -> random_seed()
    end
  end

  defp normalize_seed(_seed), do: random_seed()

  defp random_seed, do: :rand.uniform(999_999_999)

  defp seed_rng(seed) do
    :rand.seed_s(:exsss, {seed, seed + 1, seed + 2})
  end

  defp seeded_shuffle(list, rng) do
    tuple = List.to_tuple(list)
    {tuple, rng} = shuffle_tuple(tuple, tuple_size(tuple) - 1, rng)
    {Tuple.to_list(tuple), rng}
  end

  defp shuffle_tuple(tuple, index, rng) when index <= 0, do: {tuple, rng}

  defp shuffle_tuple(tuple, index, rng) do
    {pick, rng} = :rand.uniform_s(index + 1, rng)
    tuple = swap(tuple, index, pick - 1)
    shuffle_tuple(tuple, index - 1, rng)
  end

  defp swap(tuple, index, index), do: tuple

  defp swap(tuple, index, other_index) do
    tuple
    |> put_elem(index, elem(tuple, other_index))
    |> put_elem(other_index, elem(tuple, index))
  end
end
