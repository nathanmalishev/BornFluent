defmodule LanguageApp.Content.CedictTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.Cedict
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.CedictEntry

  defp insert_cedict!(attrs) do
    %CedictEntry{}
    |> CedictEntry.changeset(attrs)
    |> Repo.insert!()
  end

  test "looks up simplified and traditional forms" do
    insert_cedict!(%{
      traditional: "同學",
      simplified: "同学",
      pinyin: "tóng xué",
      pinyin_numbered: "tong2 xue2",
      definitions: ["classmate", "fellow student"]
    })

    assert {:ok, result} = Cedict.lookup("同学")
    assert result.traditional == "同學"
    assert result.pinyin == "tóng xué"
    assert result.definitions == ["classmate", "fellow student"]
    assert result.hsk_level == nil

    assert {:ok, %{simplified: "同学"}} = Cedict.lookup("同學")
  end

  test "prefers matching pinyin reading when provided" do
    insert_cedict!(%{
      traditional: "行",
      simplified: "行",
      pinyin: "xíng",
      pinyin_numbered: "xing2",
      definitions: ["to walk", "to go"]
    })

    insert_cedict!(%{
      traditional: "行",
      simplified: "行",
      pinyin: "háng",
      pinyin_numbered: "hang2",
      definitions: ["row", "line"]
    })

    assert {:ok, %{pinyin: "háng", definitions: ["row", "line"]}} =
             Cedict.lookup("行", pinyin: "háng")

    assert {:ok, %{pinyin: "xíng", definitions: ["to walk", "to go"]}} =
             Cedict.lookup("行", pinyin: "xíng")
  end

  test "prefers common lower-case readings over proper-noun entries" do
    insert_cedict!(%{
      traditional: "錢",
      simplified: "钱",
      pinyin: "qián",
      pinyin_numbered: "Qian2",
      definitions: ["surname Qian"]
    })

    insert_cedict!(%{
      traditional: "錢",
      simplified: "钱",
      pinyin: "qián",
      pinyin_numbered: "qian2",
      definitions: ["coin", "money"]
    })

    assert {:ok, %{definitions: ["coin", "money"]}} = Cedict.lookup("錢")
  end

  test "returns not_found for unknown words" do
    assert :not_found = Cedict.lookup("不存在词")
    assert :not_found = Cedict.lookup("")
  end
end
