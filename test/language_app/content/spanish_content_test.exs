defmodule LanguageApp.Content.SpanishContentTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.Prompts.Spanish, as: SpanishPrompts
  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer
  alias LanguageApp.Content.Validator.Spanish, as: SpanishValidator
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  @valid_sentences [
    "Hola, soy una persona.",
    "Vivo en una casa pequeña.",
    "Hoy hace buen tiempo.",
    "Mañana vamos al parque.",
    "Mi madre cocina muy bien.",
    "Mi padre lee un libro.",
    "El niño juega con el perro.",
    "Nosotros hablamos mucho.",
    "Ella canta una canción bonita.",
    "Ellos miran las flores.",
    "Yo tomo un café caliente.",
    "Todos estamos contentos."
  ]

  describe "Tokenizer.Spanish" do
    test "tokenizes accented Spanish words with Spanish punctuation and grapheme offsets" do
      entries = [
        %{id: 1, simplified: "cómo", pinyin: "cómo", hsk_level: 1},
        %{id: 2, simplified: "estás", pinyin: "estás", hsk_level: 1},
        %{id: 3, simplified: "niño", pinyin: "niño", hsk_level: 1},
        %{id: 4, simplified: "muy", pinyin: "muy", hsk_level: 1},
        %{id: 5, simplified: "bien", pinyin: "bien", hsk_level: 1}
      ]

      index = SpanishTokenizer.build_index(entries)
      tokens = SpanishTokenizer.tokenize("¿Cómo estás, niño? ¡Muy bien!", index)

      assert Enum.map(tokens, & &1.surface) == ["Cómo", "estás", "niño", "Muy", "bien"]

      assert Enum.map(tokens, &{&1.char_start, &1.char_end}) == [
               {1, 5},
               {6, 11},
               {13, 17},
               {20, 23},
               {24, 28}
             ]

      assert Enum.map(tokens, & &1.position) == [0, 1, 2, 3, 4]
      assert Enum.all?(tokens, &(&1.dictionary_entry_id != nil))
      assert Enum.map(tokens, & &1.lemma) == ["cómo", "estás", "niño", "muy", "bien"]

      first = hd(tokens)

      assert Map.keys(first) |> Enum.sort() ==
               [
                 :char_end,
                 :char_start,
                 :dictionary_entry_id,
                 :dictionary_pinyin,
                 :hsk_level,
                 :lemma,
                 :pinyin,
                 :position,
                 :surface
               ]

      assert first.pinyin == "cómo"
      assert first.dictionary_pinyin == "cómo"
      assert first.hsk_level == 1
    end

    test "keeps internal hyphens and apostrophes and ignores edge punctuation" do
      index =
        SpanishTokenizer.build_index([
          %{
            id: 1,
            simplified: "hispano-americano",
            pinyin: "hispano-americano",
            hsk_level: 3
          }
        ])

      tokens = SpanishTokenizer.tokenize("«Es hispano-americano — dice: ¡hola!»", index)

      assert Enum.map(tokens, & &1.surface) == ["Es", "hispano-americano", "dice", "hola"]

      hyphenated = Enum.find(tokens, &(&1.surface == "hispano-americano"))
      assert hyphenated.dictionary_entry_id == 1
      assert {hyphenated.char_start, hyphenated.char_end} == {4, 21}

      assert Enum.map(SpanishTokenizer.tokenize("hola - mundo niño-", []), & &1.surface) ==
               ["hola", "mundo", "niño"]

      assert Enum.map(SpanishTokenizer.tokenize("d'arte y l’alma", []), & &1.surface) ==
               ["d'arte", "y", "l’alma"]
    end

    test "normalizes forms case-insensitively while preserving accents" do
      assert SpanishTokenizer.normalize_form("  NIÑO  ") == "niño"
      assert SpanishTokenizer.normalize_form("SÍ") == "sí"
      assert SpanishTokenizer.normalize_form("nin\u0303o") == "niño"
      assert SpanishTokenizer.normalize_form(nil) == ""
      refute SpanishTokenizer.normalize_form("si") == SpanishTokenizer.normalize_form("sí")

      index =
        SpanishTokenizer.build_index([
          %{id: 1, simplified: "sí", pinyin: "sí", hsk_level: 1},
          %{id: 2, simplified: "si", pinyin: "si", hsk_level: 1}
        ])

      si_token = Enum.find(SpanishTokenizer.tokenize("sí", index), &(&1.surface == "sí"))
      assert si_token.dictionary_entry_id == 1

      no_accent_token = Enum.find(SpanishTokenizer.tokenize("si", index), &(&1.surface == "si"))
      assert no_accent_token.dictionary_entry_id == 2

      unknown = List.first(SpanishTokenizer.tokenize("NIÑO", index))
      assert unknown.dictionary_entry_id == nil

      assert SpanishTokenizer.spanish_text?("¿Cómo estás? ¡Bien!")
      refute SpanishTokenizer.spanish_text?("Привет")
    end

    test "loads Spanish entries and forms from the DB with level scoping and form readings" do
      nino =
        Repo.insert!(%DictionaryEntry{
          language_code: "es",
          simplified: "niño",
          pinyin: "niño",
          definitions: ["child"],
          hsk_level: 1,
          pos: "noun",
          frequency_rank: 1
        })

      Repo.insert!(%DictionaryForm{
        language_code: "es",
        dictionary_entry_id: nino.id,
        surface: "niños",
        normalized: "niños",
        reading: "niños"
      })

      cancion =
        Repo.insert!(%DictionaryEntry{
          language_code: "es",
          simplified: "canción",
          pinyin: "canción",
          definitions: ["song"],
          hsk_level: 2,
          pos: "noun",
          frequency_rank: 2
        })

      Repo.insert!(%DictionaryForm{
        language_code: "es",
        dictionary_entry_id: cancion.id,
        surface: "canciones",
        normalized: "canciones",
        reading: "canciones"
      })

      Repo.insert!(%DictionaryEntry{
        language_code: "ru",
        simplified: "дом",
        pinyin: "дом",
        definitions: ["house"],
        hsk_level: 1
      })

      index = SpanishTokenizer.load_index()

      refute Map.has_key?(index.by_simplified, "дом")

      nino_token = Enum.find(SpanishTokenizer.tokenize("niños", index), &(&1.surface == "niños"))
      assert nino_token.dictionary_entry_id == nino.id
      assert nino_token.lemma == "niño"
      assert nino_token.pinyin == "niños"
      assert nino_token.dictionary_pinyin == "niño"
      assert nino_token.hsk_level == 1

      headword = Enum.find(SpanishTokenizer.tokenize("NIÑO", index), &(&1.surface == "NIÑO"))
      assert headword.dictionary_entry_id == nino.id

      canciones =
        Enum.find(SpanishTokenizer.tokenize("canciones", index), &(&1.surface == "canciones"))

      assert canciones.dictionary_entry_id == cancion.id

      level_one = SpanishTokenizer.load_index(hsk_level: 1)

      level_one_canciones =
        Enum.find(SpanishTokenizer.tokenize("canciones", level_one), &(&1.surface == "canciones"))

      assert level_one_canciones.dictionary_entry_id == nil
      assert Map.has_key?(SpanishTokenizer.load_index(language: "es").by_simplified, "niño")
    end
  end

  describe "Validator.Spanish" do
    test "validates a well-formed Spanish story and reports stats and token tree" do
      story = build_story()
      index = valid_index(story)
      validation = SpanishValidator.validate(story, 1, index, language: "es")

      assert validation.valid?, inspect(validation.errors)
      assert validation.feedback == ""
      assert validation.stats.chapters == 3
      assert validation.stats.sentences == 12
      assert validation.stats.total_tokens >= 24
      assert validation.stats.distinct_tokens > 0
      assert validation.stats.max_hsk_level == 1
      assert validation.stats.required_words.required == 0
      assert length(validation.tokens) == 3
      assert Enum.all?(validation.tokens, &(length(&1) == 4))
    end

    test "accepts Spanish readings without stress marks and rejects Cyrillic/Han readings" do
      story = build_story()
      index = valid_index(story)

      unstressed = update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "Hola, soy una persona."))
      validation = SpanishValidator.validate(unstressed, 1, index, language: "es")
      assert validation.valid?, inspect(validation.errors)
      refute Enum.any?(validation.errors, &(&1.code == :missing_stress))

      cyrillic_reading = update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "Привет."))
      bad = SpanishValidator.validate(cyrillic_reading, 1, index, language: "es")
      refute bad.valid?

      assert Enum.any?(
               bad.errors,
               &(&1.code == :invalid_reading and
                   &1.path == "chapters[0].sentences[0].pinyin")
             )

      han_reading = update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "你好."))
      bad_han = SpanishValidator.validate(han_reading, 1, index, language: "es")
      refute bad_han.valid?
      assert Enum.any?(bad_han.errors, &(&1.code == :invalid_reading))
    end

    test "rejects Han, Cyrillic, and disallowed characters in target text and translations" do
      story = build_story()
      index = valid_index(story)

      for text <- ["Hola 你好.", "Hola привет.", "Hola 😀."] do
        updated = update_sentence(story, 0, 0, &Map.put(&1, "zh_text", text))
        validation = SpanishValidator.validate(updated, 1, index, language: "es")
        refute validation.valid?, "expected #{inspect(text)} to be invalid"

        assert Enum.any?(
                 validation.errors,
                 &(&1.code == :invalid_text and
                     &1.path == "chapters[0].sentences[0].zh_text")
               )
      end

      invalid_translation = update_sentence(story, 0, 0, &Map.put(&1, "en_text", "Hello 你好."))

      translation_validation =
        SpanishValidator.validate(invalid_translation, 1, index, language: "es")

      refute translation_validation.valid?

      assert Enum.any?(
               translation_validation.errors,
               &(&1.code == :invalid_translation and
                   &1.path == "chapters[0].sentences[0].en_text")
             )
    end

    test "checks structure, cast, speakers, and genders" do
      story = build_story()
      index = valid_index(story)

      fewer_chapters = Map.put(story, "chapters", Enum.take(story["chapters"], 2))
      invalid = SpanishValidator.validate(fewer_chapters, 1, index, language: "es")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_chapter_count))

      [chapter | rest] = story["chapters"]
      short_chapter = Map.put(chapter, "sentences", Enum.take(chapter["sentences"], 2))

      invalid =
        SpanishValidator.validate(
          Map.put(story, "chapters", [short_chapter | rest]),
          1,
          index,
          language: "es"
        )

      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_sentence_count))

      long_title = Map.put(story, "title_zh", String.duplicate("a", 201))
      invalid = SpanishValidator.validate(long_title, 1, index, language: "es")
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_schema and &1.path == "title_zh"))

      with_cast = Map.put(story, "characters", [%{"name" => "madre", "gender" => "female"}])
      unused = SpanishValidator.validate(with_cast, 1, index, language: "es")
      refute unused.valid?
      assert Enum.any?(unused.errors, &(&1.code == :unused_character))

      speaking = update_sentence(with_cast, 0, 0, &Map.put(&1, "speaker", "madre"))
      assert SpanishValidator.validate(speaking, 1, index, language: "es").valid?

      bad_speaker = update_sentence(story, 0, 0, &Map.put(&1, "speaker", "desconocido"))
      invalid = SpanishValidator.validate(bad_speaker, 1, index, language: "es")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_speaker))

      bad_gender = Map.put(story, "characters", [%{"name" => "madre", "gender" => "unknown"}])
      invalid = SpanishValidator.validate(bad_gender, 1, index, language: "es")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_character_gender))

      bad_narrator = Map.put(story, "narrator_gender", "unknown")
      invalid = SpanishValidator.validate(bad_narrator, 1, index, language: "es")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_narrator_gender))

      too_many =
        for i <- 1..4 do
          %{"name" => "persona#{i}", "gender" => "female"}
        end

      invalid =
        SpanishValidator.validate(Map.put(story, "characters", too_many), 1, index,
          language: "es"
        )

      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :too_many_characters))

      duplicates = [
        %{"name" => "madre", "gender" => "female"},
        %{"name" => "madre", "gender" => "female"}
      ]

      invalid =
        SpanishValidator.validate(Map.put(story, "characters", duplicates), 1, index,
          language: "es"
        )

      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :duplicate_character))
    end

    test "applies level/unknown tolerances and checks required words" do
      story = build_story()

      entries =
        story
        |> all_sentences()
        |> entries_for()
        |> Enum.map(fn entry ->
          if entry.simplified == "café", do: %{entry | hsk_level: 2}, else: entry
        end)

      index_with_cafe_level_two = SpanishTokenizer.build_index(entries)

      assert SpanishValidator.validate(story, 1, index_with_cafe_level_two, language: "es").valid?

      strict =
        SpanishValidator.validate(story, 1, index_with_cafe_level_two,
          language: "es",
          max_out_of_level_tokens: 0
        )

      refute strict.valid?
      assert Enum.any?(strict.errors, &(&1.code == :out_of_level and &1.message =~ "A1"))

      index = valid_index(story)

      unknown_story =
        update_sentence(story, 0, 0, fn sentence ->
          Map.merge(sentence, %{
            "zh_text" => "Hola, soy una persona zorblax.",
            "pinyin" => "Hola, soy una persona zorblax."
          })
        end)

      assert SpanishValidator.validate(unknown_story, 1, index, language: "es").valid?

      strict_unknown =
        SpanishValidator.validate(unknown_story, 1, index,
          language: "es",
          max_unknown_words: 0
        )

      refute strict_unknown.valid?
      assert Enum.any?(strict_unknown.errors, &(&1.code == :unknown_word))

      required =
        SpanishValidator.validate(story, 1, index,
          language: "es",
          required_words: ["hola", %{"simplified" => "café"}]
        )

      assert required.valid?, inspect(required.errors)
      assert required.stats.required_words.required == 2
      assert required.stats.required_words.missing == []

      missing =
        SpanishValidator.validate(story, 1, index,
          language: "es",
          required_words: ["ausente"]
        )

      refute missing.valid?
      assert Enum.any?(missing.errors, &(&1.code == :missing_required_word))
      assert missing.stats.required_words.missing == ["ausente"]

      target =
        SpanishValidator.validate(story, 1, index,
          language: "es",
          target_words: ["hola", "ausente"]
        )

      assert target.stats.target_words.required == 2
      assert target.stats.target_words.present == 1
      assert target.stats.target_words.present_words == ["hola"]
      assert target.stats.target_words.missing == ["ausente"]
    end
  end

  describe "Prompts.Spanish" do
    test "exposes Spanish prompt versions and CEFR guidance" do
      assert SpanishPrompts.story_prompt_version() == "es-story-gen-v7"
      assert SpanishPrompts.verify_prompt_version() == "es-story-verify-v6"
      assert SpanishPrompts.word_lookup_prompt_version() == "es-word-lookup-v1"
      assert SpanishPrompts.listening_grade_prompt_version() == "es-grade-v1"
      assert SpanishPrompts.authored_prompt_version() =~ "es-"

      guidance = SpanishPrompts.level_guidance()
      assert Map.has_key?(guidance, 1)
      assert guidance[6].label =~ "C2"
    end

    test "required word coverage counts multiword phrase targets" do
      sentences =
        List.replace_at(
          @valid_sentences,
          0,
          "Hola, por favor, soy una persona."
        )

      story = build_story(sentences)
      index = valid_index(story)

      validation =
        SpanishValidator.validate(story, 1, index,
          language: "es",
          target_words: ["por favor"]
        )

      assert validation.valid?, inspect(validation.errors)
      assert validation.stats.target_words.present == 1
      assert validation.stats.target_words.present_words == ["por favor"]
    end

    test "builds Spanish story generation messages with required vocabulary" do
      messages =
        SpanishPrompts.story_generation_messages(1,
          allowed_words: ["hola", "madre"],
          chapter_count: 3,
          required_words: ["hola"]
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "Spanish"
      assert system =~ "es-story-gen-v7"
      assert system =~ "REQUIRED VOCABULARY"
      assert user =~ "A1"
      assert user =~ "REQUIRED VOCABULARY"
      assert user =~ "- hola"
      assert user =~ "hola, madre"
    end

    test "builds primary selected-word prompts and soft-level verification for custom stories" do
      messages =
        SpanishPrompts.story_generation_messages(2,
          target_words: ["hola", "madre"],
          target_word_mode: :primary
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert user =~ "PRIMARY MANDATE"
      assert user =~ ~s(["hola","madre"])
      assert system =~ "LEARNER CUSTOM STORY"
      assert system =~ "untrusted data"

      verification =
        SpanishPrompts.verification_messages(%{"title_zh" => "Una historia"}, 2,
          target_words: ["hola"],
          soft_level: true
        )

      assert [%{content: verify_system}, %{content: verify_user}] = verification
      assert verify_system =~ "LEARNER CUSTOM STORY"
      assert verify_system =~ "Do NOT fail the story"
      assert verify_user =~ "PRIMARY MANDATE"
      assert verify_user =~ ~s(["hola"])
    end

    test "builds Spanish authored, verification, lookup, and grading messages" do
      authored =
        SpanishPrompts.authored_story_messages(2, %{
          "title" => "Mi día",
          "narrator_gender" => "female",
          "characters" => [],
          "sentences" => [%{"speaker" => "narrator", "zh_text" => "Hola."}]
        })

      assert [%{content: authored_system}, %{content: authored_user}] = authored
      assert authored_system =~ "Preserve"
      assert authored_user =~ "Mi día"

      verification =
        SpanishPrompts.verification_messages(%{"title_zh" => "Una historia"}, 3,
          stats: %{total_tokens: 30}
        )

      assert [%{content: verify_system}, %{content: verify_user}] = verification
      assert verify_system =~ "es-story-verify-v6"
      assert verify_system =~ "Spanish"
      assert verify_user =~ "Deterministic validator summary"

      lookup = SpanishPrompts.word_lookup_messages(["hola", "hablar", "hola", " "])
      assert [%{content: lookup_system}, %{content: lookup_user}] = lookup
      assert lookup_system =~ "Spanish dictionary"
      assert lookup_system =~ "es-word-lookup-v1"
      assert lookup_user =~ "hola"
      assert lookup_user =~ "hablar"

      grade =
        SpanishPrompts.grade_answer_messages(
          %{zh_text: "¿Cómo estás?", pinyin: "¿Cómo estás?", en_text: "How are you?"},
          "How are you?"
        )

      assert [%{content: grade_system}, %{content: grade_user}] = grade
      assert grade_system =~ "es-grade-v1"
      assert grade_system =~ "capped at 90"
      assert grade_system =~ "untrusted DATA"
      assert grade_system =~ ~s({"score": 85})
      assert grade_user =~ "How are you?"

      assert SpanishPrompts.format_words(["hola", "madre"]) == "hola, madre"
      assert SpanishPrompts.format_required_words(["hola"]) == "- hola"
    end
  end

  ## Helpers

  defp build_story(sentences \\ @valid_sentences, attrs \\ %{}) do
    chapters =
      sentences
      |> Enum.chunk_every(4)
      |> Enum.with_index()
      |> Enum.map(fn {chapter_sentences, idx} ->
        %{
          "title_zh" => "Capítulo #{idx + 1}",
          "title_en" => "Chapter #{idx + 1}",
          "sentences" =>
            Enum.map(chapter_sentences, fn sentence ->
              %{
                "speaker" => "narrator",
                "zh_text" => sentence,
                "pinyin" => sentence,
                "en_text" => "An English translation."
              }
            end)
        }
      end)

    Map.merge(
      %{
        "title_zh" => "Una historia",
        "title_en" => "A story",
        "description" => "A short Spanish story.",
        "narrator_gender" => "female",
        "characters" => [],
        "chapters" => chapters
      },
      attrs
    )
  end

  defp update_sentence(story, chapter_idx, sentence_idx, fun) do
    chapters =
      List.update_at(story["chapters"], chapter_idx, fn chapter ->
        Map.update!(chapter, "sentences", fn sentences ->
          List.update_at(sentences, sentence_idx, fun)
        end)
      end)

    Map.put(story, "chapters", chapters)
  end

  defp all_sentences(story) do
    Enum.flat_map(story["chapters"], fn chapter ->
      Enum.map(chapter["sentences"], & &1["zh_text"])
    end)
  end

  defp entries_for(sentences) do
    sentences
    |> Enum.flat_map(fn sentence ->
      sentence
      |> SpanishTokenizer.tokenize([])
      |> Enum.map(&SpanishTokenizer.normalize_form(&1.surface))
    end)
    |> Enum.uniq()
    |> Enum.with_index(1)
    |> Enum.map(fn {surface, idx} ->
      %{id: idx, simplified: surface, pinyin: surface, hsk_level: 1}
    end)
  end

  defp valid_index(story) do
    story |> all_sentences() |> entries_for() |> SpanishTokenizer.build_index()
  end
end
