defmodule LanguageApp.Content.StoryLengthTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.StoryLength

  test "max_output_tokens scales the story token limit and clamps to the cap" do
    assert StoryLength.max_output_tokens(200) == 26_976
    assert StoryLength.max_output_tokens(60) == 25_296
    assert StoryLength.max_output_tokens(30) == 24_936
    assert StoryLength.max_output_tokens(500) == 30_576
    assert StoryLength.max_output_tokens(999) == 30_576
    assert StoryLength.max_output_tokens(nil) == 30_576
    assert StoryLength.max_output_tokens(30) > 512
  end

  test "options clamps the story token limit to the supported range" do
    assert Keyword.get(StoryLength.options(30), :max_tokens_total) == 30
    assert Keyword.get(StoryLength.options(500), :max_tokens_total) == 500
    assert Keyword.get(StoryLength.options(999), :max_tokens_total) == 500
    assert Keyword.get(StoryLength.options(nil), :max_tokens_total) == 90
  end
end
