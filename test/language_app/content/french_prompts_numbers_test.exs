defmodule LanguageApp.Content.FrenchPromptsNumbersTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Prompts
  alias LanguageApp.Content.Prompts.French, as: FrenchPrompts
  alias LanguageApp.Numbers
  alias LanguageApp.Numbers.French, as: FrenchNumbers

  describe "Prompts.French versions and exports" do
    test "exposes version functions matching the es- prefix contract" do
      assert FrenchPrompts.story_prompt_version() == "fr-story-gen-v1"
      assert FrenchPrompts.authored_prompt_version() == "fr-story-authored-v1"
      assert FrenchPrompts.verify_prompt_version() == "fr-story-verify-v1"
      assert FrenchPrompts.word_lookup_prompt_version() == "fr-word-lookup-v1"
      assert FrenchPrompts.listening_grade_prompt_version() == "fr-grade-v1"
    end

    test "exports the same prompt pack surface as Prompts.Spanish" do
      Code.ensure_loaded!(FrenchPrompts)

      for {fun, arity} <- [
            {:story_prompt_version, 0},
            {:authored_prompt_version, 0},
            {:verify_prompt_version, 0},
            {:word_lookup_prompt_version, 0},
            {:listening_grade_prompt_version, 0},
            {:level_guidance, 0},
            {:story_generation_messages, 1},
            {:story_generation_messages, 2},
            {:authored_story_messages, 2},
            {:authored_story_messages, 3},
            {:verification_messages, 2},
            {:verification_messages, 3},
            {:word_lookup_messages, 1},
            {:grade_answer_messages, 2},
            {:format_words, 1},
            {:format_required_words, 1}
          ] do
        assert function_exported?(FrenchPrompts, fun, arity),
               "expected Prompts.French.#{fun}/#{arity} to be exported"
      end
    end

    test "provides French-specific CEFR A1-C2 level guidance" do
      guidance = FrenchPrompts.level_guidance()

      assert Map.keys(guidance) |> Enum.sort() == [1, 2, 3, 4, 5, 6]

      for {level, label} <- [{1, "A1"}, {2, "A2"}, {3, "B1"}, {4, "B2"}, {5, "C1"}, {6, "C2"}] do
        entry = guidance[level]
        assert entry.label =~ label
        assert is_binary(entry.sentence_length) and entry.sentence_length != ""
        assert is_binary(entry.grammar) and entry.grammar != ""
        assert is_binary(entry.style) and entry.style != ""
      end

      assert guidance[1].grammar =~ "Present"
      assert guidance[1].grammar =~ ~r/article/i
      assert guidance[2].grammar =~ ~r/passé composé/i
      assert guidance[2].grammar =~ "imparfait"
      assert guidance[2].grammar =~ ~r/futur proche/i
      assert guidance[3].grammar =~ ~r/subjonctif/i
      assert guidance[3].grammar =~ ~r/conditionnel/i
      assert guidance[3].grammar =~ ~r/relative/i
      assert guidance[4].grammar =~ ~r/passive/i
      assert guidance[5].grammar =~ ~r/idiomatic|idiomatique/i
      assert guidance[6].grammar =~ ~r/literary|littéraire/i
    end
  end

  describe "Prompts.French story generation messages" do
    test "builds a French story prompt that differs from the Chinese prompt" do
      messages = FrenchPrompts.story_generation_messages(1)
      chinese = Prompts.story_generation_messages(1)

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "French"
      assert system =~ "fr-story-gen-v1"
      assert system =~ "A1"
      assert system =~ "Latin letters and French accents"
      assert system =~ "é è ê ë à â î ï ô û ù ç œ æ"
      assert system =~ "Never put Cyrillic, Chinese characters, or emoji"
      assert system =~ "GENDER FROM CONTEXT"
      assert system =~ "narrator_gender"
      assert system =~ "mère"
      assert system =~ "professeur"
      assert system =~ "sœur"
      assert system =~ "étudiant"
      assert system =~ "Exactly 3 chapters, each with 4 to 6 sentences."
      assert system =~ "zh_text"

      assert user =~ "A1"
      assert user =~ "exactly 3 chapters"
      assert user =~ "4 to 6 sentences"

      assert messages != chinese

      [%{content: chinese_system} | _] = chinese
      refute chinese_system == system
      refute system == chinese_system
    end

    test "applies story vs dialogue format rules with French role nouns" do
      story =
        FrenchPrompts.story_generation_messages(2, story_format: "story")
        |> Enum.find(&(&1.role == "system"))

      dialogue =
        FrenchPrompts.story_generation_messages(2, story_format: "dialogue")
        |> Enum.find(&(&1.role == "system"))

      assert story.content =~ "SINGLE-NARRATOR STORY"
      assert story.content =~ ~s("characters" to [])
      refute story.content =~ "MULTI-VOICE DIALOGUE"

      assert dialogue.content =~ "MULTI-VOICE DIALOGUE"
      assert dialogue.content =~ "1 to 3 speaking characters"
      assert dialogue.content =~ "French role noun"
      assert dialogue.content =~ "mère"
      refute dialogue.content =~ "SINGLE-NARRATOR STORY"
    end

    test "includes required vocabulary, word options, prompt, title, feedback, and bounds" do
      required = [
        %{simplified: "bonjour", pinyin: "bonjour", definitions: ["hello", "good morning"]},
        %{simplified: "café", pinyin: "café", definitions: ["coffee"]}
      ]

      messages =
        FrenchPrompts.story_generation_messages(2,
          allowed_words: ["bonjour", "mère"],
          target_words: ["café", "maison"],
          preferred_words: ["livre"],
          avoid_words: ["extraordinaire"],
          required_words: required,
          story_prompt: "A lost student in Lyon",
          custom_title: "Mon voyage",
          feedback: "Missing required word.",
          chapter_count: 2,
          min_sentences_per_chapter: 3,
          max_sentences_per_chapter: 5,
          min_tokens_total: 30,
          max_tokens_total: 80
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "REQUIRED VOCABULARY"
      assert system =~ "A2"
      assert system =~ "Exactly 2 chapters, each with 3 to 5 sentences."
      assert system =~ "between 30 and 80 French word tokens total."

      assert user =~ "Allowed vocabulary"
      assert user =~ "bonjour, mère"
      assert user =~ "café, maison"
      assert user =~ "livre"
      assert user =~ "extraordinaire"
      assert user =~ "A lost student in Lyon"
      assert user =~ "Mon voyage"
      assert user =~ "Missing required word."
      assert user =~ "REQUIRED VOCABULARY (MANDATORY)"
      assert user =~ "- bonjour (bonjour) — hello; good morning"
      assert user =~ "- café (café) — coffee"
      assert user =~ "3 to 5 sentences"
    end

    test "omits optional sections by default" do
      [%{content: system}, %{content: user}] = FrenchPrompts.story_generation_messages(3)

      refute system =~ "REQUIRED VOCABULARY"
      refute system =~ "French word tokens total"
      refute user =~ "Allowed vocabulary"
      refute user =~ "story prompt / premise"
      refute user =~ "exact story name/title"
      refute user =~ "previous attempt failed validation"
    end
  end

  describe "Prompts.French authored, verification, lookup, and grading" do
    test "authored story messages preserve source text and cast" do
      authored =
        FrenchPrompts.authored_story_messages(
          2,
          %{
            "title" => "Ma journée",
            "narrator_gender" => "female",
            "characters" => [%{"name" => "mère", "gender" => "female"}],
            "sentences" => [%{"speaker" => "narrator", "zh_text" => "Bonjour."}]
          },
          feedback: "Fix accents."
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = authored
      assert system =~ "French editor and translator"
      assert system =~ "fr-story-authored-v1"
      assert system =~ "Preserve every source sentence EXACTLY"
      assert system =~ "Ma journée"
      assert system =~ "mère"
      assert user =~ "Ma journée"
      assert user =~ "Bonjour."
      assert user =~ "Fix accents."
    end

    test "verification messages include French review categories and options" do
      story = %{"title_zh" => "Une histoire", "chapters" => []}

      verification =
        FrenchPrompts.verification_messages(story, 3,
          stats: %{total_tokens: 30},
          target_words: ["café"],
          required_words: [%{simplified: "bonjour", pinyin: "bonjour", definitions: ["hello"]}]
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = verification
      assert system =~ "fr-story-verify-v1"
      assert system =~ "French language quality reviewer"
      assert system =~ "Grammar and naturalness"
      assert system =~ ~r/accents/i
      assert system =~ "Gender consistency"
      assert system =~ "passed"
      assert system =~ "exactly 3 chapter(s) of 4-6 sentences"
      assert user =~ "Deterministic validator summary"
      assert user =~ "café"
      assert user =~ "- bonjour (bonjour) — hello"
      assert user =~ "Une histoire"

      authored =
        FrenchPrompts.verification_messages(story, 3, authored: true)
        |> Enum.find(&(&1.role == "system"))

      assert authored.content =~ "PRE-AUTHORED text"
      assert authored.content =~ "must NOT be flagged"
    end

    test "word lookup messages filter input and request a French dictionary entry" do
      lookup = FrenchPrompts.word_lookup_messages(["bonjour", "parler", "bonjour", " "])

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = lookup
      assert system =~ "French dictionary editor"
      assert system =~ "fr-word-lookup-v1"
      assert system =~ ~s("simplified")
      assert system =~ "hsk_level"
      assert user =~ "bonjour"
      assert user =~ "parler"
      assert user =~ ~s(["bonjour","parler"])
    end

    test "grade answer messages use the French rubric and untrusted answer handling" do
      sentence = %{
        zh_text: "Comment ça va ?",
        pinyin: "Comment ça va ?",
        en_text: "How are you?"
      }

      grade = FrenchPrompts.grade_answer_messages(sentence, "How are you?")

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = grade
      assert system =~ "fr-grade-v1"
      assert system =~ "French listening-comprehension grader"
      assert system =~ "score of 100 is only allowed when the answer is written in correct French"
      assert system =~ "capped at 90"
      assert system =~ "untrusted DATA"
      assert system =~ ~s({"score": 85})
      assert user =~ ~s("correct_target":"Comment ça va ?")
      assert user =~ ~s("correct_en":"How are you?")
      assert user =~ "How are you?"

      string_keys = %{
        "zh_text" => "Bonjour.",
        "pinyin" => "Bonjour.",
        "en_text" => "Hello."
      }

      assert [_, %{content: string_user}] =
               FrenchPrompts.grade_answer_messages(string_keys, "Hello.")

      assert string_user =~ ~s("correct_target":"Bonjour.")
    end

    test "formats word and required word lists" do
      assert FrenchPrompts.format_words(["bonjour", "mère"]) == "bonjour, mère"
      assert FrenchPrompts.format_required_words(["bonjour"]) == "- bonjour"

      assert FrenchPrompts.format_required_words([
               %{simplified: "café", pinyin: "café", definitions: ["coffee", "café"]}
             ]) == "- café (café) — coffee; café"

      assert FrenchPrompts.format_required_words(%{headword: "maison"}) == "- maison"
      assert FrenchPrompts.format_required_words("") == ""
    end
  end

  describe "Numbers.French" do
    @cases [
      {0, "zéro"},
      {1, "un"},
      {2, "deux"},
      {4, "quatre"},
      {5, "cinq"},
      {6, "six"},
      {7, "sept"},
      {10, "dix"},
      {11, "onze"},
      {15, "quinze"},
      {16, "seize"},
      {17, "dix-sept"},
      {18, "dix-huit"},
      {19, "dix-neuf"},
      {20, "vingt"},
      {21, "vingt et un"},
      {22, "vingt-deux"},
      {30, "trente"},
      {31, "trente et un"},
      {40, "quarante"},
      {41, "quarante et un"},
      {50, "cinquante"},
      {51, "cinquante et un"},
      {60, "soixante"},
      {61, "soixante et un"},
      {70, "soixante-dix"},
      {71, "soixante et onze"},
      {72, "soixante-douze"},
      {75, "soixante-quinze"},
      {79, "soixante-dix-neuf"},
      {80, "quatre-vingts"},
      {81, "quatre-vingt-un"},
      {82, "quatre-vingt-deux"},
      {90, "quatre-vingt-dix"},
      {91, "quatre-vingt-onze"},
      {92, "quatre-vingt-douze"},
      {99, "quatre-vingt-dix-neuf"},
      {100, "cent"},
      {101, "cent un"},
      {110, "cent dix"},
      {121, "cent vingt et un"},
      {180, "cent quatre-vingts"},
      {181, "cent quatre-vingt-un"},
      {200, "deux cents"},
      {201, "deux cent un"},
      {280, "deux cent quatre-vingts"},
      {800, "huit cents"},
      {999, "neuf cent quatre-vingt-dix-neuf"},
      {1000, "mille"},
      {1001, "mille un"},
      {1010, "mille dix"},
      {1100, "mille cent"},
      {1200, "mille deux cents"},
      {2000, "deux mille"},
      {2001, "deux mille un"},
      {4000, "quatre mille"},
      {2080, "deux mille quatre-vingts"},
      {21_000, "vingt et un mille"},
      {21_080, "vingt et un mille quatre-vingts"},
      {21_875, "vingt et un mille huit cent soixante-quinze"},
      {71_000, "soixante et onze mille"},
      {80_000, "quatre-vingt mille"},
      {80_080, "quatre-vingt mille quatre-vingts"},
      {81_000, "quatre-vingt-un mille"},
      {90_000, "quatre-vingt-dix mille"},
      {99_999, "quatre-vingt-dix-neuf mille neuf cent quatre-vingt-dix-neuf"}
    ]

    test "converts 0..99,999 to standard French cardinal words" do
      for {number, words} <- @cases do
        assert FrenchNumbers.to_words(number) == words, "unexpected words for #{number}"
      end
    end

    test "variants returns lean distinct accepted spellings with the canonical form" do
      for {number, canonical} <- @cases do
        variants = FrenchNumbers.variants(number)
        assert canonical in variants
        assert variants == Enum.uniq(variants)
        assert length(variants) in 1..2
      end

      assert FrenchNumbers.variants(21) == ["vingt et un"]
      assert FrenchNumbers.variants(80) == ["quatre-vingts"]

      catalog = Enum.flat_map(Numbers.levels(), &Numbers.catalog/1)

      pregen_count =
        catalog
        |> Enum.flat_map(&FrenchNumbers.variants/1)
        |> Enum.uniq()
        |> length()

      assert pregen_count <= 500
    end

    test "parse_answer handles digits with separators and full-width digits" do
      assert FrenchNumbers.parse_answer("0") == 0
      assert FrenchNumbers.parse_answer("1234") == 1234
      assert FrenchNumbers.parse_answer(" 1 234 ") == 1234
      assert FrenchNumbers.parse_answer("1,234") == 1234
      assert FrenchNumbers.parse_answer("1.000") == 1000
      assert FrenchNumbers.parse_answer("34.445") == 34_445
      assert FrenchNumbers.parse_answer("1\u202F234") == 1234
      assert FrenchNumbers.parse_answer("１２３４") == 1234
      assert FrenchNumbers.parse_answer("１ ２３４") == 1234
      assert FrenchNumbers.parse_answer("") == nil
      assert FrenchNumbers.parse_answer("   ") == nil
      assert FrenchNumbers.parse_answer("1,5") == nil
      assert FrenchNumbers.parse_answer("1.5") == nil
      assert FrenchNumbers.parse_answer("bonjour") == nil
      assert FrenchNumbers.parse_answer(nil) == nil
    end

    test "parse_answer parses French number words accent- and case-insensitively" do
      for {number, words} <- @cases do
        assert FrenchNumbers.parse_answer(words) == number, "failed to parse #{inspect(words)}"
      end

      assert FrenchNumbers.parse_answer("quatre") == 4
      assert FrenchNumbers.parse_answer("quatre mille") == 4000
      assert FrenchNumbers.parse_answer("quatre cents") == 400
      assert FrenchNumbers.parse_answer("zero") == 0
      assert FrenchNumbers.parse_answer("ZÉRO") == 0
      assert FrenchNumbers.parse_answer("QUATRE-VINGT-DIX-NEUF") == 99
      assert FrenchNumbers.parse_answer("quatre vingt dix neuf") == 99
      assert FrenchNumbers.parse_answer("quatre-vingt") == 80
      assert FrenchNumbers.parse_answer("vingt et un") == 21
      assert FrenchNumbers.parse_answer("vingt-deux !") == 22
      assert FrenchNumbers.parse_answer("mille") == 1000
      assert FrenchNumbers.parse_answer("un mille") == 1000
      assert FrenchNumbers.parse_answer("cent un") == 101
      assert FrenchNumbers.parse_answer("deux cent un") == 201
      assert FrenchNumbers.parse_answer("deux cent") == 200

      assert FrenchNumbers.parse_answer("vingt et deux") == nil
      assert FrenchNumbers.parse_answer("quatre-vingts-un") == nil
      assert FrenchNumbers.parse_answer("deux cents un") == nil
      assert FrenchNumbers.parse_answer("cent cent") == nil
      assert FrenchNumbers.parse_answer("mille mille") == nil
    end

    test "matches? accepts digits and normalized French words and rejects wrong answers" do
      assert FrenchNumbers.matches?(1200, "1200")
      assert FrenchNumbers.matches?(1200, "1 200")
      assert FrenchNumbers.matches?(1200, "1,200")
      assert FrenchNumbers.matches?(22, "vingt-deux")
      assert FrenchNumbers.matches?(22, "VINGT-DEUX")
      assert FrenchNumbers.matches?(22, "vingt deux")
      assert FrenchNumbers.matches?(22, "« Vingt-deux ! »")
      assert FrenchNumbers.matches?(0, "zero")
      assert FrenchNumbers.matches?(0, "Zéro")
      assert FrenchNumbers.matches?(71, "soixante et onze")
      assert FrenchNumbers.matches?(71, "soixante-et-onze")
      assert FrenchNumbers.matches?(80, "quatre-vingts")
      assert FrenchNumbers.matches?(80, "quatre vingt")
      assert FrenchNumbers.matches?(81, "quatre-vingt-un")
      assert FrenchNumbers.matches?(91, "quatre-vingt-onze")
      assert FrenchNumbers.matches?(201, "deux cent un")
      assert FrenchNumbers.matches?(2000, "deux mille")
      assert FrenchNumbers.matches?(21_875, "vingt et un mille huit cent soixante-quinze")
      assert FrenchNumbers.matches?(21_875, "VINGT ET UN MILLE HUIT CENT SOIXANTE QUINZE !")

      for {number, words} <- @cases do
        assert FrenchNumbers.matches?(number, words)
        assert FrenchNumbers.matches?(number, Integer.to_string(number))
      end

      refute FrenchNumbers.matches?(22, "vingt et un")
      refute FrenchNumbers.matches?(99, "quatre-vingt-dix-huit")
      refute FrenchNumbers.matches?(80, "quatre-vingts-un")
      refute FrenchNumbers.matches?(105, "一百零五")
      refute FrenchNumbers.matches?(22, nil)
      refute FrenchNumbers.matches?(22, 22)
    end
  end
end
