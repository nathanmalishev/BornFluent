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

  describe "lookup_many/1" do
    test "batches simplified, traditional, and character lookups" do
      insert_cedict!(%{
        traditional: "同學",
        simplified: "同学",
        pinyin: "tóng xué",
        pinyin_numbered: "tong2 xue2",
        definitions: ["classmate"]
      })

      insert_cedict!(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["good"]
      })

      result = Cedict.lookup_many(["同学", "同學", "好", "同学", "", "不存在"])

      assert map_size(result) == 3
      assert result["同学"].simplified == "同学"
      assert result["同學"].traditional == "同學"
      assert result["同學"].simplified == "同学"
      assert result["好"].definitions == ["good"]
      refute Map.has_key?(result, "不存在")
    end

    test "returns an empty map for no usable terms" do
      assert Cedict.lookup_many([]) == %{}
      assert Cedict.lookup_many(["", "   "]) == %{}
    end

    test "prefers the known reading for polyphonic terms" do
      insert_cedict!(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      insert_cedict!(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      assert %{"行" => %{definitions: ["row", "line"]}} =
               Cedict.lookup_many(["行"], readings: %{"行" => "háng"})

      assert %{"行" => %{definitions: ["to walk"]}} =
               Cedict.lookup_many(["行"], readings: %{"行" => "xíng"})

      # A reading that matches neither entry falls back to deterministic order.
      assert %{"行" => %{definitions: ["to walk"]}} =
               Cedict.lookup_many(["行"], readings: %{"行" => "bù"})
    end

    test "readings_for/1 returns distinct readings for simplified and traditional terms" do
      insert_cedict!(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      insert_cedict!(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row"]
      })

      insert_cedict!(%{
        traditional: "銀",
        simplified: "银",
        pinyin: "yín",
        pinyin_numbered: "yin2",
        definitions: ["silver"]
      })

      readings = Cedict.readings_for(["行", "銀", "行", "", "不存在"])

      assert Enum.sort(readings["行"]) == ["háng", "xíng"]
      assert readings["銀"] == ["yín"]
      assert readings["银"] == ["yín"]
      refute Map.has_key?(readings, "不存在")
    end

    test "prefers an exact tonal reading over the simplified-form preference" do
      insert_cedict!(%{
        traditional: "乾",
        simplified: "乾",
        pinyin: "qián",
        pinyin_numbered: "qian2",
        definitions: ["heaven"]
      })

      insert_cedict!(%{
        traditional: "乾",
        simplified: "干",
        pinyin: "gān",
        pinyin_numbered: "gan1",
        definitions: ["dry"]
      })

      assert %{"乾" => %{pinyin: "gān", definitions: ["dry"]}} =
               Cedict.lookup_many(["乾"], readings: %{"乾" => "gān"})

      # Without a reading, the simplified-form match still wins.
      assert %{"乾" => %{pinyin: "qián", definitions: ["heaven"]}} = Cedict.lookup_many(["乾"])
    end

    test "prefers an exact tonal reading over a base-pinyin match" do
      insert_cedict!(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["good"]
      })

      insert_cedict!(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hào",
        pinyin_numbered: "hao4",
        definitions: ["to be fond of"]
      })

      assert %{"好" => %{definitions: ["to be fond of"]}} =
               Cedict.lookup_many(["好"], readings: %{"好" => "hào"})

      assert %{"好" => %{definitions: ["good"]}} =
               Cedict.lookup_many(["好"], readings: %{"好" => "hǎo"})
    end

    test "chunks large term lists and resolves terms in earlier and later chunks" do
      insert_cedict!(%{
        traditional: "词",
        simplified: "词",
        pinyin: "cí",
        pinyin_numbered: "ci2",
        definitions: ["word"]
      })

      insert_cedict!(%{
        traditional: "语",
        simplified: "语",
        pinyin: "yǔ",
        pinyin_numbered: "yu3",
        definitions: ["language"]
      })

      terms = ["词"] ++ Enum.map(1..299, &"missing#{&1}") ++ ["语"]

      assert %{"词" => %{definitions: ["word"]}, "语" => %{definitions: ["language"]}} =
               Cedict.lookup_many(terms)
    end
  end
end
