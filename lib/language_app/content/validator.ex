defmodule LanguageApp.Content.Validator do
  @moduledoc """
  Deterministic validation of generated story JSON.

  Runs before any AI verification and before persistence/publishing. Checks:

    * story schema (`title_zh`, `title_en`, `description`, chapters);
    * exactly 3 chapters (configurable via `:chapter_count`), each with the
      configured sentence range (default 4..6);
    * each sentence has non-empty `zh_text`, `pinyin`, `en_text`; `zh_text`
      contains only Han characters and Chinese punctuation/whitespace (no
      latin letters, digits or pinyin); pinyin has latin letters and no Han;
      English has latin letters and no Han;
    * tokenization with `LanguageApp.Content.Tokenizer` (longest match);
    * every token resolves to a dictionary entry with an HSK level;
    * tokens stay close to the target HSK level: a small tolerance
      (`:max_out_of_level_tokens`, default 5 token occurrences) of words up to
      `:max_level_delta` levels above the target (default 2) is accepted so a
      story can be slightly harder than its nominal level. Words above that
      tolerance or more than the delta are rejected;
    * token counts: at least 2 tokens per sentence, at least 24 tokens per
      story by default (`:min_tokens_total`), and at most `:max_tokens_total`
      when configured (HSK 1..9 sample stories have 12 sentences).

  Unknown/non-dictionary tokens are always rejected: every story token must
  resolve to a dictionary entry so the reader can show pinyin/definitions,
  which avoids ungraded names/proper nouns. (If a future feature needs names,
  add an explicit, documented allowlist option here rather than silently
  passing `nil` tokens.)

  Returns a map:

      %{
        valid?: boolean(),
        errors: [%{code: atom(), path: String.t(), message: String.t()}],
        feedback: String.t(),
        stats: %{chapters: integer(), sentences: integer(), total_tokens: integer(),
                 distinct_tokens: integer(), max_hsk_level: integer() | nil},
        tokens: [[[Tokenizer.token()]]]
      }

  `tokens` is shaped `chapters -> sentences -> tokens` and is filled for every
  sentence that could be tokenized (even when other validation errors exist)
  so the pipeline can retry with precise feedback.
  """

  alias LanguageApp.Content.{Cast, Tokenizer}

  @chapter_count 3
  @min_sentences 4
  @max_sentences 6
  @min_tokens_per_sentence 2
  @min_tokens_total 24
  @max_sentence_graphemes 80
  @max_title_length 200
  @max_prompt_errors 30
  @max_characters 3

  # Common role nouns that are compound dictionary words (e.g. 服务 + 员)
  # rather than a single dictionary headword. They are still valid characters
  # when every component is an HSK dictionary word at or below the target level.
  @compound_role_nouns ~w(服务员 营业员 售票员 邮递员)
  @default_max_out_of_level_tokens 5
  @default_max_level_delta 2

  @allowed_zh_regex ~r/^[\p{Han}，。！？；：、（）《》“”‘’…—·\s,.!?;:()"'~～-]+$/u
  @latin_regex ~r/[A-Za-z]/
  @han_regex ~r/\p{Han}/u

  @type error :: %{code: atom(), path: String.t(), message: String.t()}

  @type required_word_stats :: %{
          required: non_neg_integer(),
          present: non_neg_integer(),
          missing: [String.t()],
          words: [String.t()],
          present_words: [String.t()]
        }

  @type result :: %{
          valid?: boolean(),
          errors: [error()],
          feedback: String.t(),
          stats: %{
            chapters: non_neg_integer(),
            sentences: non_neg_integer(),
            total_tokens: non_neg_integer(),
            distinct_tokens: non_neg_integer(),
            max_hsk_level: integer() | nil,
            required_words: required_word_stats(),
            target_words: required_word_stats()
          },
          tokens: [[[Tokenizer.token()]]]
        }

  @doc """
  Validates `story` against discrete `level` (1..9) using the dictionary
  `index` (see `Tokenizer.build_index/1` / `Tokenizer.load_index/0`).

  Options:

    * `:min_tokens_total` - minimum token count per story (default 24)
    * `:max_tokens_total` - optional maximum token count per story
    * `:chapter_count` - expected chapter count (default 3)
    * `:min_sentences_per_chapter` / `:max_sentences_per_chapter` - per-chapter
      sentence count bounds (defaults 4 and 6)
    * `:max_out_of_level_tokens` - tolerated token occurrences above `level`
      (default 5); pass `0` for strict level checking
    * `:max_level_delta` - how many HSK levels above `level` a single token
      may go within that tolerance (default 2)
    * `:required_words` - optional list of words (Simplified strings or maps
      with `simplified`) that must each appear at least once as a dictionary
      token; used by coverage-targeted seed generation
    * `:max_missing_required_words` - tolerated missing required words
      (default 0: every required word must appear)
    * `:allow_unknown_words` - when true, unknown/non-dictionary tokens are
      tolerated (used for authored imports with proper names); default false
    * `:allow_custom_characters` - when true, character labels may be proper
      names or other non-dictionary labels (with explicit genders); default
      false
    * `:max_characters` - maximum cast size (default 3)
    * `:min_tokens_per_sentence` - minimum tokens per sentence (default 2)
    * `:authored_source` - optional parsed authored source map (with
      `sentences`, `characters`, `narrator_gender`) used to verify that the
      generated JSON preserved the source text, speakers and cast exactly
  """
  @spec validate(term(), 1..9, Tokenizer.index() | nil, keyword()) :: result()
  def validate(story, level, index \\ nil, opts \\ []) when level in 1..9 do
    index = index || Tokenizer.load_index()

    {errors, chapters_tokens, sentences_count, all_tokens} =
      validate_story(story, level, index, opts)

    errors = Enum.reverse(errors)
    sentence_tokens = Enum.flat_map(chapters_tokens, & &1)

    {distinct, max_level} =
      case all_tokens do
        [] ->
          {0, nil}

        tokens ->
          distinct = tokens |> Enum.map(& &1.surface) |> Enum.uniq() |> length()

          max_level =
            tokens
            |> Enum.map(& &1.hsk_level)
            |> Enum.reject(&is_nil/1)
            |> Enum.max(fn -> nil end)

          {distinct, max_level}
      end

    stats = %{
      chapters: length(chapters_tokens),
      sentences: sentences_count,
      total_tokens: length(all_tokens),
      distinct_tokens: distinct,
      max_hsk_level: max_level,
      required_words: required_word_stats(sentence_tokens, opts),
      target_words: target_word_stats(sentence_tokens, opts)
    }

    %{
      valid?: errors == [],
      errors: errors,
      feedback: build_feedback(errors),
      stats: stats,
      tokens: chapters_tokens
    }
  end

  @doc "Maximum grapheme length allowed for a single Chinese sentence."
  @spec max_sentence_graphemes() :: pos_integer()
  def max_sentence_graphemes, do: @max_sentence_graphemes

  @doc "Formats validation errors into compact prompt feedback."
  @spec build_feedback([error()]) :: String.t()
  def build_feedback([]), do: ""

  def build_feedback(errors) do
    shown = Enum.take(errors, @max_prompt_errors)

    lines =
      Enum.map(shown, fn error ->
        "- [#{error.code}] #{error.path}: #{error.message}"
      end)

    remaining = length(errors) - length(shown)

    suffix =
      if remaining > 0 do
        ["- ... and #{remaining} more error(s)"]
      else
        []
      end

    """
    Deterministic validation failed with #{length(errors)} error(s). Fix every error:
    #{Enum.join(lines ++ suffix, "\n")}
    """
    |> String.trim()
  end

  ## Internal validation

  defp validate_story(story, level, index, opts) when is_map(story) do
    errors = []
    min_tokens_total = Keyword.get(opts, :min_tokens_total) || @min_tokens_total
    max_tokens_total = Keyword.get(opts, :max_tokens_total)

    {errors, chapters} = validate_story_fields(story, errors, opts)
    errors = validate_narrator_gender(errors, fetch(story, "narrator_gender"))

    {errors, characters} =
      validate_characters(fetch(story, "characters"), level, index, errors, opts)

    {errors, chapters_tokens, total_sentences, all_tokens, speakers} =
      validate_chapters(chapters, level, index, characters, errors, opts)

    errors = validate_character_usage(characters, speakers, errors)

    errors =
      validate_token_count(errors, length(all_tokens), min_tokens_total, max_tokens_total)

    errors = apply_hsk_tolerance(errors, all_tokens, level, opts)
    sentence_tokens = Enum.flat_map(chapters_tokens, & &1)
    errors = validate_required_words(errors, sentence_tokens, opts)
    errors = validate_authored_source(story, errors, opts)

    {errors, chapters_tokens, total_sentences, all_tokens}
  end

  defp validate_story(story, _level, _index, _opts) do
    errors = [
      %{
        code: :invalid_schema,
        path: "story",
        message: "story must be a JSON object, got: #{inspect(story, limit: 20)}"
      }
    ]

    {errors, [], 0, []}
  end

  defp apply_hsk_tolerance(errors, all_tokens, level, opts) do
    max_out_of_level =
      Keyword.get(opts, :max_out_of_level_tokens, @default_max_out_of_level_tokens)

    max_delta = Keyword.get(opts, :max_level_delta, @default_max_level_delta)

    out_of_level =
      Enum.filter(all_tokens, fn token ->
        is_integer(token.hsk_level) and token.hsk_level > level
      end)

    within_count? = length(out_of_level) <= max_out_of_level
    within_delta? = Enum.all?(out_of_level, &(&1.hsk_level <= level + max_delta))

    if within_count? and within_delta? do
      Enum.reject(errors, &(&1.code == :out_of_level))
    else
      errors
    end
  end

  defp validate_required_words(errors, sentence_tokens, opts) do
    stats = required_word_stats(sentence_tokens, opts)
    max_missing = Keyword.get(opts, :max_missing_required_words, 0)

    if length(stats.missing) <= max_missing do
      errors
    else
      Enum.reduce(stats.missing, errors, fn word, acc ->
        add_error(
          acc,
          :missing_required_word,
          "required_words",
          "required word \"#{word}\" must appear at least once as a dictionary token in zh_text"
        )
      end)
    end
  end

  defp target_word_stats(sentence_tokens, opts) do
    required_word_stats(
      sentence_tokens,
      Keyword.put(opts, :required_words, Keyword.get(opts, :target_words, []))
    )
  end

  defp required_word_stats(sentence_tokens, opts) do
    required =
      opts
      |> Keyword.get(:required_words, [])
      |> List.wrap()
      |> Enum.map(&required_word_name/1)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    surfaces_by_sentence =
      Enum.map(sentence_tokens, fn tokens -> Enum.map(tokens, & &1.surface) end)

    present =
      Enum.filter(required, &phrase_present?(surfaces_by_sentence, &1, ""))

    missing = Enum.reject(required, &(&1 in present))

    %{
      required: length(required),
      present: length(present),
      missing: missing,
      words: required,
      present_words: present
    }
  end

  defp phrase_present?(surfaces_by_sentence, target, join_sep) do
    Enum.any?(surfaces_by_sentence, fn surfaces ->
      max_len = length(surfaces)

      max_len > 0 and
        Enum.any?(1..max_len, fn len ->
          surfaces
          |> Enum.chunk_every(len, 1, :discard)
          |> Enum.any?(fn chunk -> Enum.join(chunk, join_sep) == target end)
        end)
    end)
  end

  defp required_word_name(word) when is_binary(word), do: String.trim(word)

  defp required_word_name(%{} = word) do
    value = Map.get(word, :simplified) || Map.get(word, "simplified")
    if is_binary(value), do: String.trim(value), else: nil
  end

  defp required_word_name(_), do: nil

  defp validate_token_count(errors, total_tokens, min_tokens_total, max_tokens_total) do
    errors =
      if total_tokens < min_tokens_total do
        add_error(
          errors,
          :too_few_tokens_total,
          "chapters",
          "story has #{total_tokens} tokens, minimum is #{min_tokens_total}"
        )
      else
        errors
      end

    if is_integer(max_tokens_total) and total_tokens > max_tokens_total do
      add_error(
        errors,
        :too_many_tokens_total,
        "chapters",
        "story has #{total_tokens} tokens, maximum is #{max_tokens_total}"
      )
    else
      errors
    end
  end

  defp validate_story_fields(story, errors, opts) do
    chapter_count = Keyword.get(opts, :chapter_count) || @chapter_count

    errors =
      ["title_zh", "title_en", "description"]
      |> Enum.reduce(errors, fn field, acc ->
        value = fetch(story, field)

        cond do
          not is_binary(value) or String.trim(value) == "" ->
            add_error(acc, :missing_field, field, "#{field} must be a non-empty string")

          field == "title_zh" and String.length(value) > @max_title_length ->
            add_error(acc, :invalid_schema, field, "title_zh is too long")

          true ->
            acc
        end
      end)

    chapters = fetch(story, "chapters")

    cond do
      not is_list(chapters) ->
        {add_error(errors, :missing_field, "chapters", "chapters must be a list"), []}

      length(chapters) != chapter_count ->
        {add_error(
           errors,
           :invalid_chapter_count,
           "chapters",
           "expected exactly #{chapter_count} chapters, got #{length(chapters)}"
         ), chapters}

      true ->
        {errors, chapters}
    end
  end

  defp validate_chapters(chapters, level, index, characters, errors, opts)
       when is_list(chapters) do
    min_sentences = Keyword.get(opts, :min_sentences_per_chapter) || @min_sentences
    max_sentences = Keyword.get(opts, :max_sentences_per_chapter) || @max_sentences

    {errors, chapters_tokens, total_sentences, all_tokens, speakers} =
      chapters
      |> Enum.with_index()
      |> Enum.reduce({errors, [], 0, [], MapSet.new()}, fn {chapter, chapter_idx},
                                                           {errs, chapter_acc, sentence_count_acc,
                                                            tokens_acc, speakers_acc} ->
        path = "chapters[#{chapter_idx}]"

        if is_map(chapter) do
          errs = validate_optional_strings(chapter, path, errs)
          sentences = fetch(chapter, "sentences")

          if is_list(sentences) do
            errs =
              if length(sentences) < min_sentences or length(sentences) > max_sentences do
                add_error(
                  errs,
                  :invalid_sentence_count,
                  path <> ".sentences",
                  "expected #{min_sentences}..#{max_sentences} sentences, got #{length(sentences)}"
                )
              else
                errs
              end

            {errs, sentence_tokens_list, count, speakers_acc} =
              sentences
              |> Enum.with_index()
              |> Enum.reduce({errs, [], 0, speakers_acc}, fn {sentence, sentence_idx},
                                                             {inner_errs, inner_acc, c, sp_acc} ->
                sentence_path = path <> ".sentences[#{sentence_idx}]"

                {inner_errs, tokens, speaker} =
                  validate_sentence(
                    sentence,
                    sentence_path,
                    level,
                    index,
                    characters,
                    inner_errs,
                    opts
                  )

                sp_acc = if is_binary(speaker), do: MapSet.put(sp_acc, speaker), else: sp_acc

                {inner_errs, [tokens | inner_acc], c + 1, sp_acc}
              end)

            sentence_tokens_list = Enum.reverse(sentence_tokens_list)
            flat = List.flatten(sentence_tokens_list)

            {errs, [sentence_tokens_list | chapter_acc], sentence_count_acc + count,
             tokens_acc ++ flat, speakers_acc}
          else
            errs =
              add_error(errs, :missing_field, path <> ".sentences", "sentences must be a list")

            {errs, [[] | chapter_acc], sentence_count_acc, tokens_acc, speakers_acc}
          end
        else
          errs = add_error(errs, :invalid_schema, path, "chapter must be an object")
          {errs, [[] | chapter_acc], sentence_count_acc, tokens_acc, speakers_acc}
        end
      end)

    {errors, Enum.reverse(chapters_tokens), total_sentences, all_tokens, speakers}
  end

  defp validate_chapters(_chapters, _level, _index, _characters, errors, _opts) do
    {errors, [], 0, [], MapSet.new()}
  end

  defp validate_characters(nil, _level, _index, errors, _opts), do: {errors, []}

  defp validate_characters(characters, level, index, errors, opts) when is_list(characters) do
    max_characters = Keyword.get(opts, :max_characters, @max_characters)

    errors =
      if length(characters) > max_characters do
        add_error(
          errors,
          :too_many_characters,
          "characters",
          "at most #{max_characters} characters are allowed, got #{length(characters)}"
        )
      else
        errors
      end

    {errors, names} =
      characters
      |> Enum.with_index()
      |> Enum.reduce({errors, []}, fn {character, idx}, {errs, acc} ->
        path = "characters[#{idx}]"
        {name, gender, object?} = character_entry(character)

        cond do
          not is_binary(name) or String.trim(name) == "" ->
            {add_error(
               errs,
               :invalid_character,
               path,
               "character must be a non-empty string or an object with name and gender"
             ), acc}

          true ->
            name = String.trim(name)
            {errs, valid?} = validate_character_name(errs, name, path, level, index, opts)
            errs = validate_character_gender(errs, name, gender, object?, path)

            cond do
              not valid? ->
                {errs, acc}

              name in acc ->
                {add_error(errs, :duplicate_character, path, "duplicate character \"#{name}\""),
                 acc}

              true ->
                {errs, acc ++ [name]}
            end
        end
      end)

    {errors, names}
  end

  defp validate_characters(other, _level, _index, errors, _opts) do
    {add_error(
       errors,
       :invalid_schema,
       "characters",
       "characters must be a list, got: #{inspect(other, limit: 10)}"
     ), []}
  end

  defp character_entry(value) when is_binary(value), do: {value, nil, false}

  defp character_entry(%{} = entry) do
    name =
      fetch(entry, "name") || fetch(entry, "character") || fetch(entry, "role")

    {name, fetch(entry, "gender"), true}
  end

  defp character_entry(_), do: {nil, nil, false}

  defp validate_character_gender(errors, _name, _gender, false, _path), do: errors

  defp validate_character_gender(errors, name, gender, true, path) do
    normalized =
      case Cast.normalize_gender(gender) do
        nil -> nil
        value -> Atom.to_string(value)
      end

    cond do
      is_nil(normalized) ->
        add_error(
          errors,
          :invalid_character_gender,
          path <> ".gender",
          "character \"#{name}\" must have gender \"male\" or \"female\""
        )

      true ->
        case Cast.gender_for_role(name) do
          expected when is_binary(expected) and expected != normalized ->
            add_error(
              errors,
              :character_gender_mismatch,
              path <> ".gender",
              "character \"#{name}\" is #{expected} from its role noun, but gender is \"#{normalized}\""
            )

          _ ->
            errors
        end
    end
  end

  defp validate_narrator_gender(errors, nil), do: errors

  defp validate_narrator_gender(errors, gender) do
    if Cast.normalize_gender(gender) do
      errors
    else
      add_error(
        errors,
        :invalid_narrator_gender,
        "narrator_gender",
        "narrator_gender must be \"male\" or \"female\""
      )
    end
  end

  defp validate_character_name(errors, name, path, level, index, opts) do
    allow_custom? = Keyword.get(opts, :allow_custom_characters, false)

    cond do
      name == "narrator" ->
        {add_error(
           errors,
           :invalid_character,
           path,
           "\"narrator\" is reserved and must not be listed in characters"
         ), false}

      String.length(name) > 20 ->
        {add_error(errors, :invalid_character, path, "character name is too long"), false}

      allow_custom? ->
        {errors, true}

      true ->
        tokens = Tokenizer.tokenize(name, index)
        graphemes = String.graphemes(name)

        case tokens do
          [token] ->
            cond do
              token.char_start != 0 or token.char_end != length(graphemes) ->
                {add_error(
                   errors,
                   :invalid_character,
                   path,
                   "character \"#{name}\" must be a single HSK role-noun word"
                 ), false}

              is_nil(token.dictionary_entry_id) or is_nil(token.hsk_level) ->
                {add_error(
                   errors,
                   :unknown_character,
                   path,
                   "character \"#{name}\" is not in the HSK dictionary; use HSK role nouns (no names)"
                 ), false}

              token.hsk_level > level ->
                {add_error(
                   errors,
                   :out_of_level_character,
                   path,
                   "character \"#{name}\" (#{token.pinyin}) is HSK #{token.hsk_level}, above target HSK #{level}"
                 ), false}

              true ->
                {errors, true}
            end

          _ ->
            validate_compound_character_name(errors, name, path, level, tokens, length(graphemes))
        end
    end
  end

  defp validate_compound_character_name(errors, name, path, level, tokens, grapheme_count) do
    cond do
      String.trim(name) not in @compound_role_nouns ->
        {add_error(
           errors,
           :invalid_character,
           path,
           "character \"#{name}\" must be a single HSK role-noun word"
         ), false}

      not full_token_coverage?(tokens, grapheme_count) ->
        {add_error(
           errors,
           :invalid_character,
           path,
           "character \"#{name}\" must be a single HSK role-noun word"
         ), false}

      Enum.any?(tokens, &(is_nil(&1.dictionary_entry_id) or is_nil(&1.hsk_level))) ->
        {add_error(
           errors,
           :unknown_character,
           path,
           "character \"#{name}\" is not in the HSK dictionary; use HSK role nouns (no names)"
         ), false}

      tokens |> Enum.map(& &1.hsk_level) |> Enum.max() > level ->
        max_level = tokens |> Enum.map(& &1.hsk_level) |> Enum.max()

        {add_error(
           errors,
           :out_of_level_character,
           path,
           "character \"#{name}\" is HSK #{max_level}, above target HSK #{level}"
         ), false}

      true ->
        {errors, true}
    end
  end

  defp full_token_coverage?(tokens, grapheme_count) do
    first = List.first(tokens)
    last = List.last(tokens)

    first != nil and last != nil and first.char_start == 0 and last.char_end == grapheme_count and
      Enum.all?(Enum.zip(tokens, tl(tokens)), fn {left, right} ->
        left.char_end == right.char_start
      end)
  end

  defp validate_character_usage(characters, speakers, errors) do
    Enum.reduce(characters, errors, fn character, acc ->
      if MapSet.member?(speakers, character) do
        acc
      else
        add_error(
          acc,
          :unused_character,
          "characters",
          "character \"#{character}\" never speaks; use it as a sentence speaker or remove it"
        )
      end
    end)
  end

  defp validate_sentence(sentence, path, level, index, characters, errors, opts)
       when is_map(sentence) do
    zh = fetch(sentence, "zh_text")
    pinyin = fetch(sentence, "pinyin")
    en = fetch(sentence, "en_text")

    {errors, speaker} = validate_speaker(errors, fetch(sentence, "speaker"), path, characters)
    {errors, _zh} = validate_zh_text(errors, zh, path)
    errors = validate_pinyin(errors, pinyin, path)
    errors = validate_english(errors, en, path)

    min_tokens_per_sentence =
      Keyword.get(opts, :min_tokens_per_sentence, @min_tokens_per_sentence)

    tokens =
      if is_binary(zh) and String.trim(zh) != "" do
        Tokenizer.tokenize(zh, index)
      else
        []
      end

    errors =
      cond do
        tokens == [] ->
          add_error(errors, :empty_sentence, path, "zh_text contains no dictionary words")

        length(tokens) < min_tokens_per_sentence ->
          add_error(
            errors,
            :too_few_tokens,
            path,
            "sentence has #{length(tokens)} token(s), minimum is #{min_tokens_per_sentence}"
          )

        true ->
          errors
      end

    allow_unknown? = Keyword.get(opts, :allow_unknown_words, false)

    errors =
      Enum.reduce(tokens, errors, fn token, acc ->
        cond do
          is_nil(token.dictionary_entry_id) or is_nil(token.hsk_level) ->
            if allow_unknown? do
              acc
            else
              add_error(
                acc,
                :unknown_word,
                path,
                "unknown word \"#{token.surface}\" at char #{token.char_start}..#{token.char_end} is not in the HSK dictionary; use only dictionary words (no names)"
              )
            end

          token.hsk_level > level ->
            add_error(
              acc,
              :out_of_level,
              path,
              "word \"#{token.surface}\" (#{token.pinyin}) is HSK #{token.hsk_level}, above target HSK #{level}"
            )

          true ->
            acc
        end
      end)

    {errors, tokens, speaker}
  end

  defp validate_sentence(sentence, path, _level, _index, _characters, errors, _opts) do
    {add_error(
       errors,
       :invalid_schema,
       path,
       "sentence must be an object, got: #{inspect(sentence, limit: 10)}"
     ), [], nil}
  end

  defp validate_speaker(errors, nil, _path, _characters), do: {errors, "narrator"}

  defp validate_speaker(errors, speaker, path, characters) when is_binary(speaker) do
    trimmed = String.trim(speaker)

    cond do
      trimmed in ["", "narrator"] ->
        {errors, "narrator"}

      trimmed in characters ->
        {errors, trimmed}

      String.length(trimmed) > 50 ->
        {add_error(
           errors,
           :invalid_speaker,
           path <> ".speaker",
           "speaker must be \"narrator\" or one of the listed characters"
         ), nil}

      true ->
        {add_error(
           errors,
           :unknown_speaker,
           path <> ".speaker",
           "speaker \"#{trimmed}\" is not \"narrator\" or listed in characters"
         ), nil}
    end
  end

  defp validate_speaker(errors, _speaker, path, _characters) do
    {add_error(
       errors,
       :invalid_speaker,
       path <> ".speaker",
       "speaker must be \"narrator\" or one of the listed characters"
     ), nil}
  end

  defp validate_zh_text(errors, zh, path) do
    cond do
      not is_binary(zh) or String.trim(zh) == "" ->
        {add_error(errors, :empty_sentence, path, "zh_text must be a non-empty string"), zh}

      String.length(zh) > @max_sentence_graphemes ->
        {add_error(
           errors,
           :too_long_sentence,
           path,
           "zh_text has #{String.length(zh)} characters, maximum is #{@max_sentence_graphemes}"
         ), zh}

      not Regex.match?(@allowed_zh_regex, zh) ->
        {add_error(
           errors,
           :invalid_chars,
           path,
           "zh_text may contain only Han characters and Chinese punctuation/whitespace (no latin letters or digits): #{inspect(zh)}"
         ), zh}

      not Regex.match?(@han_regex, zh) ->
        {add_error(errors, :empty_sentence, path, "zh_text must contain Han characters"), zh}

      true ->
        {errors, zh}
    end
  end

  defp validate_pinyin(errors, pinyin, path) do
    cond do
      not is_binary(pinyin) or String.trim(pinyin) == "" ->
        add_error(errors, :invalid_pinyin, path, "pinyin must be a non-empty string")

      Regex.match?(@han_regex, pinyin) ->
        add_error(errors, :invalid_pinyin, path, "pinyin must not contain Han characters")

      not Regex.match?(@latin_regex, pinyin) ->
        add_error(
          errors,
          :invalid_pinyin,
          path,
          "pinyin must contain latin letters with tone marks"
        )

      String.length(pinyin) > 400 ->
        add_error(errors, :invalid_pinyin, path, "pinyin is too long")

      true ->
        errors
    end
  end

  defp validate_english(errors, en, path) do
    cond do
      not is_binary(en) or String.trim(en) == "" ->
        add_error(errors, :invalid_en_text, path, "en_text must be a non-empty string")

      Regex.match?(@han_regex, en) ->
        add_error(errors, :invalid_en_text, path, "en_text must not contain Han characters")

      not Regex.match?(@latin_regex, en) ->
        add_error(errors, :invalid_en_text, path, "en_text must contain English text")

      String.length(en) > 600 ->
        add_error(errors, :invalid_en_text, path, "en_text is too long")

      true ->
        errors
    end
  end

  defp validate_optional_strings(chapter, path, errors) do
    Enum.reduce(["title_zh", "title_en"], errors, fn field, acc ->
      case fetch(chapter, field) do
        nil ->
          acc

        value when is_binary(value) ->
          if String.length(value) > @max_title_length do
            add_error(acc, :invalid_schema, path <> "." <> field, "#{field} is too long")
          else
            acc
          end

        _ ->
          add_error(
            acc,
            :invalid_schema,
            path <> "." <> field,
            "#{field} must be a string when present"
          )
      end
    end)
  end

  defp validate_authored_source(story, errors, opts) do
    case Keyword.get(opts, :authored_source) do
      %{} = source ->
        expected_sentences = fetch(source, "sentences") || []
        expected_characters = fetch(source, "characters") || []

        actual_sentences =
          (fetch(story, "chapters") || [])
          |> Enum.flat_map(fn chapter ->
            if is_map(chapter) do
              fetch(chapter, "sentences") || []
            else
              []
            end
          end)
          |> Enum.map(fn sentence ->
            if is_map(sentence) do
              %{
                "speaker" => normalize_speaker(fetch(sentence, "speaker")),
                "zh_text" => normalize_text(fetch(sentence, "zh_text"))
              }
            else
              %{"speaker" => nil, "zh_text" => nil}
            end
          end)

        normalized_expected =
          Enum.map(expected_sentences, fn sentence ->
            %{
              "speaker" => normalize_speaker(fetch(sentence, "speaker")),
              "zh_text" => normalize_text(fetch(sentence, "zh_text"))
            }
          end)

        errors =
          if actual_sentences == normalized_expected do
            errors
          else
            add_error(
              errors,
              :authored_text_mismatch,
              "chapters",
              "authored import must preserve every source sentence and speaker exactly; expected #{length(normalized_expected)} sentence(s), got #{length(actual_sentences)}"
            )
          end

        actual_characters =
          (fetch(story, "characters") || [])
          |> Enum.map(&character_entry/1)
          |> Enum.map(fn {name, gender, _object?} ->
            %{
              "name" => name && String.trim(name),
              "gender" => normalize_gender(gender)
            }
          end)

        normalized_expected_characters =
          Enum.map(expected_characters, fn character ->
            {name, gender, _object?} = character_entry(character)

            %{
              "name" => name && String.trim(name),
              "gender" => normalize_gender(gender)
            }
          end)

        if actual_characters == normalized_expected_characters do
          errors
        else
          add_error(
            errors,
            :authored_characters_mismatch,
            "characters",
            "authored import must preserve the source cast names and genders exactly"
          )
        end

      _ ->
        errors
    end
  end

  defp normalize_speaker(nil), do: "narrator"

  defp normalize_speaker(speaker) when is_binary(speaker) do
    case String.trim(speaker) do
      "" -> "narrator"
      "narrator" -> "narrator"
      trimmed -> trimmed
    end
  end

  defp normalize_speaker(_), do: nil

  defp normalize_text(text) when is_binary(text), do: String.trim(text)
  defp normalize_text(_), do: nil

  defp normalize_gender(nil), do: nil

  defp normalize_gender(gender) do
    case Cast.normalize_gender(gender) do
      nil -> nil
      value -> Atom.to_string(value)
    end
  end

  defp add_error(errors, code, path, message) do
    [%{code: code, path: path, message: message} | errors]
  end

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp safe_atom("zh_text"), do: :zh_text
  defp safe_atom("pinyin"), do: :pinyin
  defp safe_atom("en_text"), do: :en_text
  defp safe_atom("chapters"), do: :chapters
  defp safe_atom("sentences"), do: :sentences
  defp safe_atom("title_zh"), do: :title_zh
  defp safe_atom("title_en"), do: :title_en
  defp safe_atom("description"), do: :description
  defp safe_atom("characters"), do: :characters
  defp safe_atom("name"), do: :name
  defp safe_atom("character"), do: :character
  defp safe_atom("role"), do: :role
  defp safe_atom("gender"), do: :gender
  defp safe_atom("narrator_gender"), do: :narrator_gender
  defp safe_atom("speaker"), do: :speaker
  defp safe_atom(_), do: nil
end
