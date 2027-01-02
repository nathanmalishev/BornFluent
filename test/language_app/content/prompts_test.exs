defmodule LanguageApp.Content.PromptsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{Prompts, Tokenizer}
  alias LanguageApp.ContentFixtures

  test "uses story vs dialogue format rules" do
    story_messages = Prompts.story_generation_messages(2, story_format: "story")
    dialogue_messages = Prompts.story_generation_messages(2, story_format: "dialogue")

    story_system = Enum.find(story_messages, &(&1.role == "system")).content
    dialogue_system = Enum.find(dialogue_messages, &(&1.role == "system")).content

    assert story_system =~ "SINGLE-NARRATOR STORY"
    assert story_system =~ "characters\" to []"
    refute story_system =~ "MULTI-VOICE DIALOGUE"

    assert dialogue_system =~ "MULTI-VOICE DIALOGUE"
    assert dialogue_system =~ "1 to 3 speaking characters"
    refute dialogue_system =~ "SINGLE-NARRATOR STORY"
  end

  test "includes a learner-provided story prompt in the generation prompt" do
    messages = Prompts.story_generation_messages(1, story_prompt: "A lost student in Beijing")
    user = Enum.find(messages, &(&1.role == "user"))

    assert user.content =~ "A lost student in Beijing"
    assert user.content =~ "story prompt / premise"
  end

  test "includes a learner-provided custom title in the generation prompt" do
    messages = Prompts.story_generation_messages(1, custom_title: "我的旅行")
    user = Enum.find(messages, &(&1.role == "user"))

    assert user.content =~ "我的旅行"
    assert user.content =~ "exact story name/title"
  end

  test "includes custom token limits and sentence bounds in generation and verification prompts" do
    generation =
      Prompts.story_generation_messages(1,
        min_tokens_total: 30,
        max_tokens_total: 80,
        min_sentences_per_chapter: 2,
        max_sentences_per_chapter: 4
      )

    [%{role: "system", content: system}, %{role: "user", content: user}] = generation
    assert system =~ "each with 2 to 4 sentences"
    assert system =~ "between 30 and 80 Chinese word tokens total"
    assert user =~ "2 to 4 sentences"
    assert user =~ "Aim close to 80 tokens"

    verification =
      Prompts.verification_messages(ContentFixtures.valid_story(), 1,
        stats: %{total_tokens: 52},
        min_tokens_total: 30,
        max_tokens_total: 80,
        min_sentences_per_chapter: 2,
        max_sentences_per_chapter: 4
      )

    assert [%{role: "system", content: verify_system}, _] = verification
    assert verify_system =~ "exactly 3 chapters of 2-4 sentences"
    assert verify_system =~ "30-80 Chinese word tokens total"
  end

  test "includes required vocabulary in generation and verification prompts" do
    required = [
      %{simplified: "学校", pinyin: "xuéxiào", definitions: ["school"]},
      %{simplified: "咖啡", pinyin: "kāfēi", definitions: ["coffee"]}
    ]

    generation = Prompts.story_generation_messages(1, required_words: required)

    assert [%{role: "system", content: system}, %{role: "user", content: user}] = generation
    assert system =~ "REQUIRED VOCABULARY"
    assert user =~ "REQUIRED VOCABULARY (MANDATORY)"
    assert user =~ "学校 (xuéxiào) — school"
    assert user =~ "咖啡 (kāfēi) — coffee"

    verification =
      Prompts.verification_messages(ContentFixtures.valid_story(), 1, required_words: required)

    assert [_, %{role: "user", content: verify_user}] = verification
    assert verify_user =~ "Required vocabulary deliberately included"
    assert verify_user =~ "学校 (xuéxiào) — school"
  end

  test "makes selected target words the primary mandate and softens level rules for custom stories" do
    generation =
      Prompts.story_generation_messages(2,
        target_words: ["学校", "咖啡"],
        target_word_mode: :primary
      )

    assert [%{role: "system", content: system}, %{role: "user", content: user}] = generation
    assert user =~ "PRIMARY MANDATE"
    assert user =~ "学校"
    assert user =~ "咖啡"
    assert system =~ "LEARNER CUSTOM STORY"
    refute user =~ "it is a pool, not a checklist"

    verification =
      Prompts.verification_messages(ContentFixtures.valid_story(), 2,
        target_words: ["学校", "咖啡"],
        soft_level: true
      )

    assert [%{role: "system", content: verify_system}, %{role: "user", content: verify_user}] =
             verification

    assert verify_system =~ "LEARNER CUSTOM STORY"
    assert verify_system =~ "Do NOT fail the story"
    assert verify_user =~ "PRIMARY MANDATE"
  end

  test "level guidance cites only HSK words at or below that level" do
    entries = "priv/data/hsk_words.json" |> File.read!() |> Jason.decode!()
    index = Tokenizer.build_index(entries)

    for {level, guidance} <- Prompts.level_guidance() do
      text = guidance |> Map.values() |> Enum.join(" ")

      bad =
        text
        |> Tokenizer.tokenize(index)
        |> Enum.filter(fn token ->
          is_nil(token.hsk_level) or token.hsk_level > level
        end)
        |> Enum.map(fn token -> {token.surface, token.hsk_level} end)

      assert bad == [],
             "HSK #{level} guidance cites out-of-level or unknown words: #{inspect(bad)}"
    end
  end
end
