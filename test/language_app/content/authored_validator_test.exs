defmodule LanguageApp.Content.AuthoredValidatorTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{AuthoredMarkdown, Tokenizer, Validator}
  alias LanguageApp.ContentFixtures

  @markdown """
  ## HSK 1

  ### 对话 / Dialogues

  #### 1. 你好！

  思齐：你好！

  大卫：你好！
  """

  defp entry do
    [entry] = AuthoredMarkdown.parse(@markdown)
    entry
  end

  defp story_for(source) do
    %{
      "title_zh" => source.title,
      "title_en" => "Hello",
      "description" => "A greeting dialogue.",
      "narrator_gender" => source.narrator_gender,
      "characters" => source.characters,
      "chapters" => [
        %{
          "title_zh" => source.title,
          "title_en" => "Hello",
          "sentences" =>
            Enum.map(source.sentences, fn sentence ->
              Map.merge(sentence, %{"pinyin" => "Nǐ hǎo.", "en_text" => "Hello."})
            end)
        }
      ]
    }
  end

  defp index do
    ContentFixtures.valid_story_index()
    |> Tokenizer.augment_index(AuthoredMarkdown.custom_entries())
  end

  defp authored_opts(source, extra \\ []) do
    Keyword.merge(
      [
        chapter_count: 1,
        min_sentences_per_chapter: 1,
        max_sentences_per_chapter: 10,
        min_tokens_total: 1,
        min_tokens_per_sentence: 1,
        max_out_of_level_tokens: 100_000,
        max_level_delta: 9,
        allow_unknown_words: true,
        allow_custom_characters: true,
        max_characters: 10,
        authored_source: source
      ],
      extra
    )
  end

  test "accepts authored text with proper-name characters and preserves source exactly" do
    source = entry()
    result = Validator.validate(story_for(source), 1, index(), authored_opts(source))

    assert result.valid?
    assert result.errors == []
  end

  test "rejects a changed sentence or cast in authored mode" do
    source = entry()

    changed_text =
      story_for(source)
      |> update_in(["chapters", Access.at(0), "sentences", Access.at(0), "zh_text"], fn _ ->
        "您好！"
      end)

    text_result = Validator.validate(changed_text, 1, index(), authored_opts(source))
    refute text_result.valid?
    assert Enum.any?(text_result.errors, &(&1.code == :authored_text_mismatch))

    changed_cast =
      story_for(source)
      |> Map.put("characters", [
        %{"name" => "思齐", "gender" => "male"},
        %{"name" => "大卫", "gender" => "male"}
      ])

    cast_result = Validator.validate(changed_cast, 1, index(), authored_opts(source))
    refute cast_result.valid?
    assert Enum.any?(cast_result.errors, &(&1.code == :authored_characters_mismatch))
  end

  test "default mode still rejects custom characters and unknown words" do
    source = entry()

    default_result =
      Validator.validate(
        story_for(source),
        1,
        index(),
        chapter_count: 1,
        min_sentences_per_chapter: 1,
        max_sentences_per_chapter: 10,
        min_tokens_total: 1,
        min_tokens_per_sentence: 1,
        max_out_of_level_tokens: 100_000,
        max_level_delta: 9
      )

    refute default_result.valid?
    assert Enum.any?(default_result.errors, &(&1.code == :unknown_character))
    assert Enum.any?(default_result.errors, &(&1.code == :unknown_word))
  end

  test "proper names tokenize with custom pinyin but no dictionary entry id" do
    [token | _] = Tokenizer.tokenize("思齐你好！", index())
    assert token.surface == "思齐"
    assert token.pinyin == "sīqí"
    assert token.dictionary_entry_id == nil
    assert token.hsk_level == nil
  end
end
