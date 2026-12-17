defmodule LanguageApp.Content.PromptsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{Prompts, Tokenizer}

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
