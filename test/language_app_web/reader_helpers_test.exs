defmodule LanguageAppWeb.ReaderHelpersTest do
  use ExUnit.Case, async: true

  alias LanguageAppWeb.ReaderHelpers

  describe "group_segments/1" do
    test "keeps closing punctuation attached to the preceding token" do
      token1 = %{type: :token, token: %{id: 1}, surface: "你好"}
      comma = %{type: :text, text: "，"}
      token2 = %{type: :token, token: %{id: 2}, surface: "世界"}
      full_stop = %{type: :text, text: "。"}

      assert ReaderHelpers.group_segments([token1, comma, token2, full_stop]) == [
               [token1, comma],
               [token2, full_stop]
             ]
    end

    test "leaves whitespace gaps as their own group" do
      token1 = %{type: :token, token: %{id: 1}, surface: "你好"}
      space = %{type: :text, text: " "}
      token2 = %{type: :token, token: %{id: 2}, surface: "世界"}

      assert ReaderHelpers.group_segments([token1, space, token2]) == [
               [token1],
               [space],
               [token2]
             ]
    end

    test "handles a leading punctuation gap without crashing" do
      full_stop = %{type: :text, text: "。"}
      token = %{type: :token, token: %{id: 1}, surface: "好"}

      assert ReaderHelpers.group_segments([full_stop, token]) == [[full_stop], [token]]
    end
  end
end
