defmodule LanguageApp.Content.PromptsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{Prompts, Tokenizer}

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
