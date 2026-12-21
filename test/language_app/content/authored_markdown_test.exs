defmodule LanguageApp.Content.AuthoredMarkdownTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{AuthoredMarkdown, Tokenizer}
  alias LanguageApp.ContentFixtures

  @sample """
  # Sample

  > ignored

  ## HSK 1

  ### 对话 / Dialogues

  #### 1. 你好！

  思齐：你好！我叫思齐。你叫什么名字？

  大卫：你好！我叫大卫。

  （过了一会儿）

  思齐：再见！

  ### 故事 / Stories

  #### 1. 我的家

  我家有爸爸和妈妈。

  我家在北京。

  ## HSK 2

  ### 对话 / Dialogues

  #### 1. 周末

  妈妈：你去哪儿？

  大卫：我去公园。
  """

  test "parses sections, dialogue speakers, stories, and skips stage directions" do
    entries = AuthoredMarkdown.parse(@sample)

    assert length(entries) == 3

    [dialogue, story, hsk2_dialogue] = entries

    assert dialogue.level == 1
    assert dialogue.kind == :dialogue
    assert dialogue.title == "你好！"
    assert dialogue.sequence == 1
    assert dialogue.slug == "authored-hsk1-01"
    assert dialogue.narrator_gender == "female"

    assert dialogue.characters == [
             %{"name" => "思齐", "gender" => "female"},
             %{"name" => "大卫", "gender" => "male"}
           ]

    assert dialogue.sentences == [
             %{"speaker" => "思齐", "zh_text" => "你好！"},
             %{"speaker" => "思齐", "zh_text" => "我叫思齐。"},
             %{"speaker" => "思齐", "zh_text" => "你叫什么名字？"},
             %{"speaker" => "大卫", "zh_text" => "你好！"},
             %{"speaker" => "大卫", "zh_text" => "我叫大卫。"},
             %{"speaker" => "思齐", "zh_text" => "再见！"}
           ]

    assert story.level == 1
    assert story.kind == :story
    assert story.slug == "authored-hsk1-02"
    assert story.characters == []
    assert story.narrator_gender in ["female", "male"]

    assert story.sentences == [
             %{"speaker" => "narrator", "zh_text" => "我家有爸爸和妈妈。"},
             %{"speaker" => "narrator", "zh_text" => "我家在北京。"}
           ]

    assert hsk2_dialogue.level == 2
    assert hsk2_dialogue.sequence == 1
    assert hsk2_dialogue.slug == "authored-hsk2-01"

    assert hsk2_dialogue.characters == [
             %{"name" => "妈妈", "gender" => "female"},
             %{"name" => "大卫", "gender" => "male"}
           ]
  end

  test "splits sentences while keeping punctuation and trailing quotes" do
    assert AuthoredMarkdown.split_sentences("她说：“谢谢你们！今天我很高兴。”") == [
             "她说：“谢谢你们！",
             "今天我很高兴。”"
           ]

    assert AuthoredMarkdown.split_sentences("真的吗？太好了！我们走吧。") == [
             "真的吗？",
             "太好了！",
             "我们走吧。"
           ]
  end

  test "provides custom tokenizer entries for names and places with pinyin" do
    base = ContentFixtures.valid_story_index()
    index = Tokenizer.augment_index(base, AuthoredMarkdown.custom_entries())

    assert [token] = Tokenizer.tokenize("思齐", index)
    assert token.surface == "思齐"
    assert token.pinyin == "sīqí"
    assert token.dictionary_entry_id == nil
    assert token.hsk_level == nil

    # Existing dictionary entries are not overwritten by custom entries.
    refute Map.has_key?(base.by_simplified, "思齐")
    assert Map.has_key?(index.by_simplified, "思齐")
  end
end
