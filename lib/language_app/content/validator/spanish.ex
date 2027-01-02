defmodule LanguageApp.Content.Validator.Spanish do
  @moduledoc """
  Deterministic validation for generated Spanish graded-reader stories.

  Mirrors the result contract of `LanguageApp.Content.Validator` so the
  pipeline/verifier can be shared: checks schema/structure, Spanish-only
  target text (Latin letters with accents plus Spanish punctuation; no Han or
  Cyrillic), Latin-script Spanish reading aid (stress marks are optional),
  English translation, tokenization via `Tokenizer.Spanish`,
  dictionary/level coverage, required words, and cast/speaker integrity.
  """

  alias LanguageApp.Content.Validator, as: SharedValidator
  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer

  @chapter_count 3
  @min_sentences 4
  @max_sentences 6
  @min_tokens_per_sentence 2
  @min_tokens_total 24
  @max_title_length 200
  @max_characters 3
  @default_max_out_of_level_tokens 100
  @default_max_level_delta 6
  @default_max_unknown_words 100
  @default_max_missing_level_words 50

  @allowed_text_regex ~r/^[\p{Latin}\p{M}\s\d.,!?;:()«»"—–\-…¿¡'"’]+$/u
  @allowed_reading_regex ~r/^[\p{Latin}\p{M}\s\d.,!?;:()«»"—–\-…¿¡'"’]+$/u
  @latin_regex ~r/\p{Latin}/u
  @han_regex ~r/\p{Han}/u
  @cyrillic_regex ~r/\p{Cyrillic}/u

  @type error :: %{code: atom(), path: String.t(), message: String.t()}

  @spec validate(term(), integer(), SpanishTokenizer.index() | nil, keyword()) :: map()
  def validate(story, level, index \\ nil, opts \\ []) do
    index = index || SpanishTokenizer.load_index()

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
      feedback: SharedValidator.build_feedback(errors),
      stats: stats,
      tokens: chapters_tokens
    }
  end

  defp validate_story(story, level, index, opts) when is_map(story) do
    errors = []
    min_tokens_total = Keyword.get(opts, :min_tokens_total) || @min_tokens_total
    max_tokens_total = Keyword.get(opts, :max_tokens_total)
    {errors, chapters} = validate_story_fields(story, errors, opts)

    narrator_gender =
      fetch(story, "narrator_gender") || cast_gender(story, "narrator")

    errors = validate_narrator_gender(errors, narrator_gender)

    {errors, characters} =
      validate_characters(fetch(story, "characters") || cast_characters(story), errors, opts)

    {errors, chapters_tokens, total_sentences, all_tokens, speakers} =
      validate_chapters(chapters, level, index, characters, errors, opts)

    errors = validate_character_usage(characters, speakers, errors)

    errors =
      validate_token_count(errors, all_tokens, min_tokens_total, max_tokens_total, "chapters")

    errors = apply_level_tolerance(errors, all_tokens, level, opts)
    errors = apply_unknown_tolerance(errors, all_tokens, opts)
    sentence_tokens = Enum.flat_map(chapters_tokens, & &1)
    errors = validate_required_words(errors, sentence_tokens, opts)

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

  defp validate_sentence(sentence, path, level, index, characters, errors, opts)
       when is_map(sentence) do
    text = fetch(sentence, "zh_text")
    reading = fetch(sentence, "pinyin")
    translation = fetch(sentence, "en_text")
    speaker = normalize_speaker(fetch(sentence, "speaker"))

    errors =
      cond do
        not is_binary(text) or String.trim(text) == "" ->
          add_error(
            errors,
            :missing_field,
            path <> ".zh_text",
            "zh_text must be a non-empty string"
          )

        Regex.match?(@han_regex, text) ->
          add_error(
            errors,
            :invalid_text,
            path <> ".zh_text",
            "Spanish text must not contain Chinese characters"
          )

        Regex.match?(@cyrillic_regex, text) ->
          add_error(
            errors,
            :invalid_text,
            path <> ".zh_text",
            "Spanish text must not contain Cyrillic characters"
          )

        not Regex.match?(@allowed_text_regex, text) ->
          add_error(
            errors,
            :invalid_text,
            path <> ".zh_text",
            "Spanish text contains disallowed characters"
          )

        not Regex.match?(@latin_regex, text) ->
          add_error(
            errors,
            :invalid_text,
            path <> ".zh_text",
            "Spanish text must contain Latin letters"
          )

        true ->
          errors
      end

    errors =
      cond do
        not is_binary(reading) or String.trim(reading) == "" ->
          add_error(
            errors,
            :missing_field,
            path <> ".pinyin",
            "pinyin/reading must be a non-empty string"
          )

        Regex.match?(@han_regex, reading) or Regex.match?(@cyrillic_regex, reading) ->
          add_error(
            errors,
            :invalid_reading,
            path <> ".pinyin",
            "Spanish reading must use Latin letters with Spanish accents, not Cyrillic/Chinese"
          )

        not Regex.match?(@latin_regex, reading) ->
          add_error(
            errors,
            :invalid_reading,
            path <> ".pinyin",
            "Spanish reading must contain Latin letters"
          )

        not Regex.match?(@allowed_reading_regex, reading) ->
          add_error(
            errors,
            :invalid_reading,
            path <> ".pinyin",
            "Spanish reading contains disallowed characters"
          )

        true ->
          errors
      end

    errors =
      cond do
        not is_binary(translation) or String.trim(translation) == "" ->
          add_error(
            errors,
            :missing_field,
            path <> ".en_text",
            "en_text must be a non-empty string"
          )

        Regex.match?(@cyrillic_regex, translation) or Regex.match?(@han_regex, translation) ->
          add_error(
            errors,
            :invalid_translation,
            path <> ".en_text",
            "en_text must be English, not Cyrillic/Chinese"
          )

        not Regex.match?(@latin_regex, translation) ->
          add_error(
            errors,
            :invalid_translation,
            path <> ".en_text",
            "en_text must contain English"
          )

        true ->
          errors
      end

    errors =
      if speaker == "narrator" or speaker in characters do
        errors
      else
        add_error(
          errors,
          :invalid_speaker,
          path <> ".speaker",
          "speaker \"#{speaker}\" is not narrator or a listed character"
        )
      end

    tokens =
      if is_binary(text) do
        SpanishTokenizer.tokenize(text, index)
      else
        []
      end

    # For a sentence in a dialogue, speakers can be characters even if not in word dictionary.
    errors = validate_tokens(errors, tokens, path, level, opts)

    errors =
      validate_token_count(
        errors,
        tokens,
        Keyword.get(opts, :min_tokens_per_sentence, @min_tokens_per_sentence),
        nil,
        path
      )

    {errors, tokens, speaker}
  end

  defp validate_sentence(sentence, path, _level, _index, _characters, errors, _opts) do
    {add_error(
       errors,
       :invalid_schema,
       path,
       "sentence must be an object: #{inspect(sentence, limit: 10)}"
     ), [], "narrator"}
  end

  defp validate_tokens(errors, tokens, path, level, opts) do
    allow_unknown? = Keyword.get(opts, :allow_unknown_words, false)

    Enum.reduce(Enum.with_index(tokens), errors, fn {token, idx}, errs ->
      token_path = "#{path}.tokens[#{idx}]"

      cond do
        is_nil(token.dictionary_entry_id) and not allow_unknown? ->
          add_error(
            errs,
            :unknown_word,
            token_path,
            "word \"#{token.surface}\" is not in the Spanish dictionary"
          )

        is_nil(token.dictionary_entry_id) ->
          errs

        is_nil(token.hsk_level) ->
          add_error(
            errs,
            :missing_level,
            token_path,
            "word \"#{token.surface}\" has no CEFR level"
          )

        token.hsk_level > level ->
          add_error(
            errs,
            :out_of_level,
            token_path,
            "word \"#{token.surface}\" is above #{LanguageApp.Languages.level_label("es", level)} (level #{level})"
          )

        true ->
          errs
      end
    end)
  end

  defp apply_level_tolerance(errors, all_tokens, level, opts) do
    max_out = Keyword.get(opts, :max_out_of_level_tokens, @default_max_out_of_level_tokens)
    max_delta = Keyword.get(opts, :max_level_delta, @default_max_level_delta)

    out_of_level =
      Enum.filter(all_tokens, fn token ->
        is_integer(token.hsk_level) and token.hsk_level > level
      end)

    within_count? = length(out_of_level) <= max_out
    within_delta? = Enum.all?(out_of_level, &(&1.hsk_level <= level + max_delta))

    if within_count? and within_delta? do
      Enum.reject(errors, &(&1.code == :out_of_level))
    else
      errors
    end
  end

  defp apply_unknown_tolerance(errors, all_tokens, opts) do
    if Keyword.get(opts, :allow_unknown_words, false) do
      Enum.reject(errors, &(&1.code in [:unknown_word, :missing_level]))
    else
      unknown_surfaces =
        all_tokens
        |> Enum.filter(&is_nil(&1.dictionary_entry_id))
        |> Enum.map(& &1.surface)
        |> Enum.uniq()

      missing_level_surfaces =
        all_tokens
        |> Enum.filter(&(not is_nil(&1.dictionary_entry_id) and is_nil(&1.hsk_level)))
        |> Enum.map(& &1.surface)
        |> Enum.uniq()

      max_unknown = Keyword.get(opts, :max_unknown_words, @default_max_unknown_words)
      max_missing = Keyword.get(opts, :max_missing_level_words, @default_max_missing_level_words)

      errors =
        if length(unknown_surfaces) <= max_unknown do
          Enum.reject(errors, &(&1.code == :unknown_word))
        else
          errors
        end

      if length(missing_level_surfaces) <= max_missing do
        Enum.reject(errors, &(&1.code == :missing_level))
      else
        errors
      end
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
      |> Enum.map(&SpanishTokenizer.normalize_form/1)
      |> Enum.uniq()

    surfaces_by_sentence =
      Enum.map(sentence_tokens, fn tokens ->
        Enum.map(tokens, &SpanishTokenizer.normalize_form(&1.surface))
      end)

    present = Enum.filter(required, &phrase_present?(surfaces_by_sentence, &1, " "))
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
    value = fetch(word, "simplified") || fetch(word, "headword")
    if is_binary(value), do: String.trim(value), else: nil
  end

  defp required_word_name(_), do: nil

  defp validate_token_count(errors, tokens, min_tokens, max_tokens, path) do
    count = length(tokens)

    errors =
      if is_integer(min_tokens) and count < min_tokens do
        add_error(
          errors,
          :too_few_tokens,
          path,
          "expected at least #{min_tokens} tokens, got #{count}"
        )
      else
        errors
      end

    if is_integer(max_tokens) and count > max_tokens do
      add_error(
        errors,
        :too_many_tokens,
        path,
        "expected at most #{max_tokens} tokens, got #{count}"
      )
    else
      errors
    end
  end

  defp cast_characters(story) do
    case fetch(story, "cast") do
      %{} = cast ->
        case fetch(cast, "characters") do
          list when is_list(list) -> list
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp cast_gender(story, speaker) do
    with %{} = cast <- fetch(story, "cast"),
         %{} = genders <- fetch(cast, "genders") do
      fetch(genders, speaker)
    else
      _ -> nil
    end
  end

  defp validate_characters(nil, errors, _opts), do: {errors, []}

  defp validate_characters(characters, errors, opts) when is_list(characters) do
    max_characters = Keyword.get(opts, :max_characters, @max_characters)

    errors =
      if length(characters) > max_characters do
        add_error(
          errors,
          :too_many_characters,
          "characters",
          "at most #{max_characters} characters are allowed"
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
               "character must be a non-empty string or object"
             ), acc}

          true ->
            name = String.trim(name)
            errs = validate_character_gender(errs, name, gender, object?, path)

            if name in acc do
              {add_error(errs, :duplicate_character, path, "duplicate character \"#{name}\""),
               acc}
            else
              {errs, acc ++ [name]}
            end
        end
      end)

    {errors, names}
  end

  defp validate_characters(other, errors, _opts) do
    {add_error(
       errors,
       :invalid_schema,
       "characters",
       "characters must be a list, got: #{inspect(other, limit: 10)}"
     ), []}
  end

  defp character_entry(value) when is_binary(value), do: {value, nil, false}

  defp character_entry(%{} = entry) do
    name = fetch(entry, "name") || fetch(entry, "character") || fetch(entry, "role")
    {name, fetch(entry, "gender"), true}
  end

  defp character_entry(_), do: {nil, nil, false}

  defp validate_character_gender(errors, _name, _gender, false, _path), do: errors

  defp validate_character_gender(errors, name, gender, true, path) do
    if gender in ["male", "female"] do
      errors
    else
      add_error(
        errors,
        :invalid_character_gender,
        path <> ".gender",
        "character \"#{name}\" must have gender \"male\" or \"female\""
      )
    end
  end

  defp validate_narrator_gender(errors, nil), do: errors

  defp validate_narrator_gender(errors, gender) do
    if gender in ["male", "female"] do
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

  defp validate_character_usage(characters, speakers, errors) do
    Enum.reduce(characters, errors, fn character, errs ->
      if MapSet.member?(speakers, character) do
        errs
      else
        add_error(
          errs,
          :unused_character,
          "characters",
          "character \"#{character}\" never speaks"
        )
      end
    end)
  end

  defp validate_optional_strings(map, path, errors) do
    Enum.reduce(["title_zh", "title_en"], errors, fn field, errs ->
      case fetch(map, field) do
        nil ->
          errs

        value when is_binary(value) ->
          if String.length(value) > @max_title_length do
            add_error(errs, :invalid_schema, "#{path}.#{field}", "#{field} is too long")
          else
            errs
          end

        _ ->
          add_error(errs, :invalid_schema, "#{path}.#{field}", "#{field} must be a string")
      end
    end)
  end

  defp normalize_speaker(value) when is_binary(value) do
    case String.trim(value) do
      "" -> "narrator"
      trimmed -> trimmed
    end
  end

  defp normalize_speaker(_), do: "narrator"

  defp add_error(errors, code, path, message) do
    errors ++ [%{code: code, path: path, message: message}]
  end

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp safe_atom("title_zh"), do: :title_zh
  defp safe_atom("title_en"), do: :title_en
  defp safe_atom("description"), do: :description
  defp safe_atom("characters"), do: :characters
  defp safe_atom("name"), do: :name
  defp safe_atom("character"), do: :character
  defp safe_atom("role"), do: :role
  defp safe_atom("gender"), do: :gender
  defp safe_atom("narrator_gender"), do: :narrator_gender
  defp safe_atom("chapters"), do: :chapters
  defp safe_atom("sentences"), do: :sentences
  defp safe_atom("zh_text"), do: :zh_text
  defp safe_atom("pinyin"), do: :pinyin
  defp safe_atom("en_text"), do: :en_text
  defp safe_atom("speaker"), do: :speaker
  defp safe_atom("simplified"), do: :simplified
  defp safe_atom("headword"), do: :headword
  defp safe_atom(_), do: nil
end
