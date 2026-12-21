defmodule LanguageApp.Content.AuthoredPromptsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{AuthoredMarkdown, Prompts}

  @markdown """
  ## HSK 1

  ### 对话 / Dialogues

  #### 1. 你好！

  思齐：你好！

  大卫：你好！
  """

  test "authored generation prompt requires exact source preservation" do
    [source] = AuthoredMarkdown.parse(@markdown)

    messages = Prompts.story_generation_messages(1, authored_source: source)
    assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages

    assert system =~ "story-authored-v1"
    assert system =~ "Preserve every source sentence EXACTLY"
    assert system =~ "Return exactly 1 chapter"
    assert system =~ "Characters may be proper names"
    assert user =~ "你好！"
    assert user =~ "思齐"
    assert user =~ "大卫"
  end

  test "authored generation prompt includes retry feedback" do
    [source] = AuthoredMarkdown.parse(@markdown)

    messages =
      Prompts.story_generation_messages(1,
        authored_source: source,
        feedback: "pinyin for sentence 1 is wrong"
      )

    user = Enum.find(messages, &(&1.role == "user"))
    assert user.content =~ "Previous attempt failed validation"
    assert user.content =~ "pinyin for sentence 1 is wrong"
  end

  test "authored verifier prompt does not penalize proper names or course vocabulary" do
    [source] = AuthoredMarkdown.parse(@markdown)

    story = %{
      "title_zh" => source.title,
      "characters" => source.characters,
      "chapters" => []
    }

    messages =
      Prompts.verification_messages(story, 1,
        authored: true,
        chapter_count: 1,
        min_sentences_per_chapter: 1,
        max_sentences_per_chapter: 10,
        stats: %{total_tokens: 4}
      )

    [%{role: "system", content: system}, %{role: "user", content: user}] = messages

    assert system =~ "PRE-AUTHORED course text"
    assert system =~ "proper names are intentional"
    assert system =~ "do not flag level compliance or proper names"
    assert system =~ "structure/coherence" or system =~ "Structure/coherence"
    assert user =~ "pre-authored" or user =~ "HSK level 1"
  end
end
