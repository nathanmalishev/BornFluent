defmodule LanguageApp.Content.FrenchContentTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{Cast, Cover, Speech}
  alias LanguageApp.Content.Prompts.French, as: FrenchPrompts
  alias LanguageApp.Content.Tokenizer.French, as: FrenchTokenizer
  alias LanguageApp.Content.Validator.French, as: FrenchValidator
  alias LanguageApp.Languages.French, as: FrenchLanguage
  alias LanguageApp.Practice.WordAudio, as: PracticeWordAudio
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  @valid_sentences [
    "Bonjour, je suis une personne.",
    "J'habite dans une petite maison.",
    "Aujourd'hui, il fait très beau.",
    "Demain, nous allons au parc.",
    "Ma mère prépare un café chaud.",
    "Mon père lit un bon livre.",
    "L'enfant joue avec le chien.",
    "Nous parlons beaucoup ensemble.",
    "Elle chante une belle chanson.",
    "Ils regardent les jolies fleurs.",
    "Je prends un verre d'eau.",
    "Tout le monde est content."
  ]

  describe "Tokenizer.French" do
    test "tokenizes accented French words and splits at apostrophes and hyphens with grapheme offsets" do
      index =
        FrenchTokenizer.build_index([
          %{id: 1, simplified: "école", pinyin: "école", hsk_level: 1},
          %{id: 2, simplified: "aujourd", pinyin: "aujourd", hsk_level: 1},
          %{id: 3, simplified: "être", pinyin: "être", hsk_level: 1}
        ])

      text = "L'école d'aujourd'hui"
      tokens = FrenchTokenizer.tokenize(text, index)

      assert Enum.map(tokens, & &1.surface) == ["L", "école", "d", "aujourd", "hui"]

      assert Enum.map(tokens, &{&1.char_start, &1.char_end}) == [
               {0, 1},
               {2, 7},
               {8, 9},
               {10, 17},
               {18, 21}
             ]

      assert Enum.map(tokens, & &1.position) == [0, 1, 2, 3, 4]

      assert FrenchTokenizer.gaps(text, tokens) == [
               {1, 2, "'"},
               {7, 8, " "},
               {9, 10, "'"},
               {17, 18, "'"}
             ]

      ecole = Enum.find(tokens, &(&1.surface == "école"))
      assert ecole.dictionary_entry_id == 1
      assert ecole.lemma == "école"
      assert ecole.pinyin == "école"
      assert ecole.dictionary_pinyin == "école"
      assert ecole.hsk_level == 1

      assert Map.keys(ecole) |> Enum.sort() == [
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

      hyphen_text = "peut-être"
      hyphen_tokens = FrenchTokenizer.tokenize(hyphen_text, index)

      assert Enum.map(hyphen_tokens, & &1.surface) == ["peut", "être"]
      assert Enum.map(hyphen_tokens, &{&1.char_start, &1.char_end}) == [{0, 4}, {5, 9}]
      assert FrenchTokenizer.gaps(hyphen_text, hyphen_tokens) == [{4, 5, "-"}]
      assert Enum.find(hyphen_tokens, &(&1.surface == "être")).dictionary_entry_id == 3

      curly_tokens = FrenchTokenizer.tokenize("Aujourd’hui", index)

      assert Enum.map(curly_tokens, & &1.surface) == ["Aujourd", "hui"]
      assert Enum.map(curly_tokens, &{&1.char_start, &1.char_end}) == [{0, 7}, {8, 11}]
      assert FrenchTokenizer.gaps("Aujourd’hui", curly_tokens) == [{7, 8, "’"}]
    end

    test "normalizes forms case-insensitively while preserving accents and NFC" do
      assert FrenchTokenizer.normalize_form("  ÉCOLE  ") == "école"
      assert FrenchTokenizer.normalize_form("ŒUVRE") == "œuvre"
      assert FrenchTokenizer.normalize_form("e\u0301cole") == "école"
      assert FrenchTokenizer.normalize_form(nil) == ""
      refute FrenchTokenizer.normalize_form("cote") == FrenchTokenizer.normalize_form("côte")

      index =
        FrenchTokenizer.build_index([
          %{id: 1, simplified: "côte", pinyin: "côte", hsk_level: 1},
          %{id: 2, simplified: "cote", pinyin: "cote", hsk_level: 1},
          %{id: 3, simplified: "école", pinyin: "école", hsk_level: 1}
        ])

      cote_token = Enum.find(FrenchTokenizer.tokenize("Côte", index), &(&1.surface == "Côte"))
      assert cote_token.dictionary_entry_id == 1

      no_accent_token =
        Enum.find(FrenchTokenizer.tokenize("cote", index), &(&1.surface == "cote"))

      assert no_accent_token.dictionary_entry_id == 2

      ecole_token = Enum.find(FrenchTokenizer.tokenize("ÉCOLE", index), &(&1.surface == "ÉCOLE"))
      assert ecole_token.dictionary_entry_id == 3
    end

    test "recognizes French target text with accents and punctuation and rejects other scripts" do
      assert FrenchTokenizer.french_text?("L'école d'aujourd'hui — «Très bien!»")
      assert FrenchTokenizer.french_text?("Peut-être ? Élève, sœur, garçon…")
      assert FrenchTokenizer.french_text?("Il est 8h, 123.")
      refute FrenchTokenizer.french_text?("Привет")
      refute FrenchTokenizer.french_text?("你好")
      refute FrenchTokenizer.french_text?("Bonjour 😀")
      refute FrenchTokenizer.french_text?(nil)
    end

    test "loads French entries and forms from the DB with level scoping and form readings" do
      ecole =
        Repo.insert!(%DictionaryEntry{
          language_code: "fr",
          simplified: "école",
          pinyin: "école",
          definitions: ["school"],
          hsk_level: 1,
          pos: "noun",
          frequency_rank: 1
        })

      Repo.insert!(%DictionaryForm{
        language_code: "fr",
        dictionary_entry_id: ecole.id,
        surface: "écoles",
        normalized: "écoles",
        reading: "écoles"
      })

      bonjour =
        Repo.insert!(%DictionaryEntry{
          language_code: "fr",
          simplified: "bonjour",
          pinyin: "bonjour",
          definitions: ["hello"],
          hsk_level: 1,
          pos: "interjection",
          frequency_rank: 2
        })

      cote =
        Repo.insert!(%DictionaryEntry{
          language_code: "fr",
          simplified: "côte",
          pinyin: "côte",
          definitions: ["coast"],
          hsk_level: 2,
          pos: "noun",
          frequency_rank: 3
        })

      Repo.insert!(%DictionaryEntry{
        language_code: "ru",
        simplified: "дом",
        pinyin: "дом",
        definitions: ["house"],
        hsk_level: 1
      })

      index = FrenchTokenizer.load_index()
      refute Map.has_key?(index.by_simplified, "дом")

      ecoles_token =
        Enum.find(FrenchTokenizer.tokenize("écoles", index), &(&1.surface == "écoles"))

      assert ecoles_token.dictionary_entry_id == ecole.id
      assert ecoles_token.lemma == "école"
      assert ecoles_token.pinyin == "écoles"
      assert ecoles_token.dictionary_pinyin == "école"
      assert ecoles_token.hsk_level == 1

      headword = Enum.find(FrenchTokenizer.tokenize("ÉCOLE", index), &(&1.surface == "ÉCOLE"))
      assert headword.dictionary_entry_id == ecole.id

      bonjour_token =
        Enum.find(FrenchTokenizer.tokenize("Bonjour", index), &(&1.surface == "Bonjour"))

      assert bonjour_token.dictionary_entry_id == bonjour.id

      cote_token = Enum.find(FrenchTokenizer.tokenize("côte", index), &(&1.surface == "côte"))
      assert cote_token.dictionary_entry_id == cote.id

      plain_cote = Enum.find(FrenchTokenizer.tokenize("cote", index), &(&1.surface == "cote"))
      assert plain_cote.dictionary_entry_id == nil

      level_one = FrenchTokenizer.load_index(hsk_level: 1)

      level_one_cote =
        Enum.find(FrenchTokenizer.tokenize("côte", level_one), &(&1.surface == "côte"))

      assert level_one_cote.dictionary_entry_id == nil

      level_one_ecoles =
        Enum.find(FrenchTokenizer.tokenize("écoles", level_one), &(&1.surface == "écoles"))

      assert level_one_ecoles.dictionary_entry_id == ecole.id

      assert Map.has_key?(FrenchTokenizer.load_index(language: "fr").by_simplified, "école")
    end
  end

  describe "Validator.French" do
    test "validates a well-formed French story and reports stats and token tree" do
      story = build_story()
      index = valid_index(story)
      validation = FrenchValidator.validate(story, 1, index, language: "fr")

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

      first_sentence_tokens = validation.tokens |> hd() |> hd()

      assert Enum.map(first_sentence_tokens, & &1.surface) == [
               "Bonjour",
               "je",
               "suis",
               "une",
               "personne"
             ]
    end

    test "accepts French readings equal to the target text and rejects Cyrillic/Han readings" do
      story = build_story()
      index = valid_index(story)

      equal_reading =
        update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "Bonjour, je suis une personne."))

      validation = FrenchValidator.validate(equal_reading, 1, index, language: "fr")
      assert validation.valid?, inspect(validation.errors)
      refute Enum.any?(validation.errors, &(&1.code == :missing_stress))

      cyrillic_reading = update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "Привет."))
      bad = FrenchValidator.validate(cyrillic_reading, 1, index, language: "fr")
      refute bad.valid?

      assert Enum.any?(
               bad.errors,
               &(&1.code == :invalid_reading and
                   &1.path == "chapters[0].sentences[0].pinyin")
             )

      han_reading = update_sentence(story, 0, 0, &Map.put(&1, "pinyin", "你好."))
      bad_han = FrenchValidator.validate(han_reading, 1, index, language: "fr")
      refute bad_han.valid?
      assert Enum.any?(bad_han.errors, &(&1.code == :invalid_reading))
    end

    test "rejects Han, Cyrillic, and disallowed characters in target text and translations" do
      story = build_story()
      index = valid_index(story)

      for text <- ["Bonjour 你好.", "Bonjour привет.", "Bonjour 😀."] do
        updated = update_sentence(story, 0, 0, &Map.put(&1, "zh_text", text))
        validation = FrenchValidator.validate(updated, 1, index, language: "fr")
        refute validation.valid?, "expected #{inspect(text)} to be invalid"

        assert Enum.any?(
                 validation.errors,
                 &(&1.code == :invalid_text and
                     &1.path == "chapters[0].sentences[0].zh_text")
               )
      end

      for translation <- ["Hello 你好.", "Hello привет."] do
        invalid_translation = update_sentence(story, 0, 0, &Map.put(&1, "en_text", translation))

        translation_validation =
          FrenchValidator.validate(invalid_translation, 1, index, language: "fr")

        refute translation_validation.valid?

        assert Enum.any?(
                 translation_validation.errors,
                 &(&1.code == :invalid_translation and
                     &1.path == "chapters[0].sentences[0].en_text")
               )
      end
    end

    test "checks structure, cast, speakers, and genders" do
      story = build_story()
      index = valid_index(story)

      fewer_chapters = Map.put(story, "chapters", Enum.take(story["chapters"], 2))
      invalid = FrenchValidator.validate(fewer_chapters, 1, index, language: "fr")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_chapter_count))

      [chapter | rest] = story["chapters"]
      short_chapter = Map.put(chapter, "sentences", Enum.take(chapter["sentences"], 2))

      invalid =
        FrenchValidator.validate(
          Map.put(story, "chapters", [short_chapter | rest]),
          1,
          index,
          language: "fr"
        )

      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_sentence_count))

      long_title = Map.put(story, "title_zh", String.duplicate("a", 201))
      invalid = FrenchValidator.validate(long_title, 1, index, language: "fr")
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_schema and &1.path == "title_zh"))

      with_cast = Map.put(story, "characters", [%{"name" => "mère", "gender" => "female"}])
      unused = FrenchValidator.validate(with_cast, 1, index, language: "fr")
      refute unused.valid?
      assert Enum.any?(unused.errors, &(&1.code == :unused_character))

      speaking = update_sentence(with_cast, 0, 0, &Map.put(&1, "speaker", "mère"))
      assert FrenchValidator.validate(speaking, 1, index, language: "fr").valid?

      bad_speaker = update_sentence(story, 0, 0, &Map.put(&1, "speaker", "inconnu"))
      invalid = FrenchValidator.validate(bad_speaker, 1, index, language: "fr")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_speaker))

      bad_gender = Map.put(story, "characters", [%{"name" => "mère", "gender" => "unknown"}])
      invalid = FrenchValidator.validate(bad_gender, 1, index, language: "fr")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_character_gender))

      bad_narrator = Map.put(story, "narrator_gender", "unknown")
      invalid = FrenchValidator.validate(bad_narrator, 1, index, language: "fr")
      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :invalid_narrator_gender))

      too_many =
        for i <- 1..4 do
          %{"name" => "personne#{i}", "gender" => "female"}
        end

      invalid =
        FrenchValidator.validate(Map.put(story, "characters", too_many), 1, index, language: "fr")

      refute invalid.valid?
      assert Enum.any?(invalid.errors, &(&1.code == :too_many_characters))

      duplicates = [
        %{"name" => "mère", "gender" => "female"},
        %{"name" => "mère", "gender" => "female"}
      ]

      invalid =
        FrenchValidator.validate(Map.put(story, "characters", duplicates), 1, index,
          language: "fr"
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

      index_with_cafe_level_two = FrenchTokenizer.build_index(entries)

      assert FrenchValidator.validate(story, 1, index_with_cafe_level_two, language: "fr").valid?

      strict =
        FrenchValidator.validate(story, 1, index_with_cafe_level_two,
          language: "fr",
          max_out_of_level_tokens: 0
        )

      refute strict.valid?
      assert Enum.any?(strict.errors, &(&1.code == :out_of_level and &1.message =~ "A1"))

      index = valid_index(story)

      unknown_story =
        update_sentence(story, 0, 0, fn sentence ->
          Map.merge(sentence, %{
            "zh_text" => "Bonjour, je suis une personne zorblax.",
            "pinyin" => "Bonjour, je suis une personne zorblax."
          })
        end)

      assert FrenchValidator.validate(unknown_story, 1, index, language: "fr").valid?

      strict_unknown =
        FrenchValidator.validate(unknown_story, 1, index,
          language: "fr",
          max_unknown_words: 0
        )

      refute strict_unknown.valid?
      assert Enum.any?(strict_unknown.errors, &(&1.code == :unknown_word))

      required =
        FrenchValidator.validate(story, 1, index,
          language: "fr",
          required_words: ["bonjour", %{"simplified" => "café"}]
        )

      assert required.valid?, inspect(required.errors)
      assert required.stats.required_words.required == 2
      assert required.stats.required_words.missing == []

      missing =
        FrenchValidator.validate(story, 1, index,
          language: "fr",
          required_words: ["inconnu"]
        )

      refute missing.valid?
      assert Enum.any?(missing.errors, &(&1.code == :missing_required_word))
      assert missing.stats.required_words.missing == ["inconnu"]
    end
  end

  describe "Prompts.French" do
    test "exposes French prompt versions starting with fr- and CEFR A1-C2 guidance" do
      assert FrenchPrompts.story_prompt_version() =~ "fr-"
      assert FrenchPrompts.authored_prompt_version() =~ "fr-"
      assert FrenchPrompts.verify_prompt_version() =~ "fr-"
      assert FrenchPrompts.word_lookup_prompt_version() =~ "fr-"
      assert FrenchPrompts.listening_grade_prompt_version() =~ "fr-"

      guidance = FrenchPrompts.level_guidance()
      assert Map.keys(guidance) |> Enum.sort() == [1, 2, 3, 4, 5, 6]
      assert guidance[1].label =~ "A1"
      assert guidance[2].label =~ "A2"
      assert guidance[3].label =~ "B1"
      assert guidance[4].label =~ "B2"
      assert guidance[5].label =~ "C1"
      assert guidance[6].label =~ "C2"
      assert guidance[1].grammar =~ ~r/article/i
      assert guidance[2].grammar =~ ~r/passé composé/i
    end

    test "builds French story generation messages with French rules and required vocabulary" do
      messages =
        FrenchPrompts.story_generation_messages(1,
          allowed_words: ["bonjour", "mère"],
          chapter_count: 3,
          required_words: ["bonjour"]
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "French"
      assert system =~ "fr-story-gen-v1"
      assert system =~ "Latin letters and French accents"
      assert system =~ "REQUIRED VOCABULARY"
      assert system =~ "mère"
      assert user =~ "A1"
      assert user =~ "REQUIRED VOCABULARY"
      assert user =~ "- bonjour"
      assert user =~ "bonjour, mère"
    end

    test "builds French authored, verification, lookup, and grading messages" do
      authored =
        FrenchPrompts.authored_story_messages(2, %{
          "title" => "Ma journée",
          "narrator_gender" => "female",
          "characters" => [],
          "sentences" => [%{"speaker" => "narrator", "zh_text" => "Bonjour."}]
        })

      assert [%{content: authored_system}, %{content: authored_user}] = authored
      assert authored_system =~ "Preserve"
      assert authored_system =~ "French"
      assert authored_user =~ "Ma journée"

      verification =
        FrenchPrompts.verification_messages(%{"title_zh" => "Une histoire"}, 3,
          stats: %{total_tokens: 30}
        )

      assert [%{content: verify_system}, %{content: verify_user}] = verification
      assert verify_system =~ "fr-story-verify-v1"
      assert verify_system =~ "French"
      assert verify_user =~ "Deterministic validator summary"

      lookup = FrenchPrompts.word_lookup_messages(["bonjour", "parler", "bonjour", " "])
      assert [%{content: lookup_system}, %{content: lookup_user}] = lookup
      assert lookup_system =~ "French dictionary"
      assert lookup_system =~ "fr-word-lookup-v1"
      assert lookup_user =~ "bonjour"
      assert lookup_user =~ "parler"

      grade =
        FrenchPrompts.grade_answer_messages(
          %{zh_text: "Comment ça va ?", pinyin: "Comment ça va ?", en_text: "How are you?"},
          "How are you?"
        )

      assert [%{content: grade_system}, %{content: grade_user}] = grade
      assert grade_system =~ "fr-grade-v1"
      assert grade_system =~ "French or in English"
      assert grade_system =~ "capped at 90"
      assert grade_system =~ "untrusted DATA"
      assert grade_system =~ ~s({"score": 85})
      assert grade_user =~ "How are you?"
      assert grade_user =~ "Comment ça va ?"

      assert FrenchPrompts.format_words(["bonjour", "mère"]) == "bonjour, mère"
      assert FrenchPrompts.format_required_words(["bonjour"]) == "- bonjour"
    end
  end

  describe "Speech/Languages.French, Cast, and Cover" do
    test "uses French voices, SSML locale, role genders, and cover defaults" do
      assert FrenchLanguage.code() == "fr"
      assert FrenchLanguage.locale() == "fr-FR"
      assert FrenchLanguage.data()[:storage_prefix] == "fr/seed"
      assert FrenchLanguage.speech()[:default_word_voice] == "fr-FR-DeniseNeural"

      assert Speech.default_voice("fr") == "fr-FR-DeniseNeural"
      assert Speech.voices("fr", :male) == ["fr-FR-HenriNeural"]

      assert Speech.voices("fr", :female) == [
               "fr-FR-DeniseNeural",
               "fr-FR-EloiseNeural"
             ]

      assert Speech.valid_voice?("fr-FR-DeniseNeural", nil)
      assert Speech.valid_voice?("fr-FR-HenriNeural", "fr")
      refute Speech.valid_voice?("es-ES-ElviraNeural", "fr")

      ssml = PracticeWordAudio.build_ssml("école", "fr-FR-DeniseNeural")
      assert ssml =~ "xml:lang='fr-FR'"
      assert ssml =~ "école"

      assert Cast.role_gender("mère") == :female
      assert Cast.role_gender("père") == :male
      assert Cast.role_gender("professeure") == :female

      svg =
        Cover.svg(%{language: "fr", title_zh: "Une histoire très longue de France", hsk_level: 2})

      assert svg =~ "Une histoire"
      assert svg =~ "A2"

      default_svg = Cover.svg(%{language: "fr", hsk_level: 1})
      assert default_svg =~ "Histoire"
      assert default_svg =~ "A Graded Story"
      assert default_svg =~ "A1"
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
          "title_zh" => "Chapitre #{idx + 1}",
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
        "title_zh" => "Une histoire",
        "title_en" => "A story",
        "description" => "A short French story.",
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
      |> FrenchTokenizer.tokenize([])
      |> Enum.map(&FrenchTokenizer.normalize_form(&1.surface))
    end)
    |> Enum.uniq()
    |> Enum.with_index(1)
    |> Enum.map(fn {surface, idx} ->
      %{id: idx, simplified: surface, pinyin: surface, hsk_level: 1}
    end)
  end

  defp valid_index(story) do
    story |> all_sentences() |> entries_for() |> FrenchTokenizer.build_index()
  end
end
