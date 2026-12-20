defmodule LanguageApp.Vocabulary.TonePairsTest do
  use LanguageApp.DataCase

  alias LanguageApp.Vocabulary.{TonePairs, TonePools}

  describe "base_pinyin/1 and tone_signature/1" do
    test "strips tone marks, case, spaces, and apostrophes" do
      assert TonePairs.base_pinyin("Běijīng") == "beijing"
      assert TonePairs.base_pinyin("bàn nián") == "bannian"
      assert TonePairs.base_pinyin("xī'ān") == "xian"
      assert TonePairs.base_pinyin("nǚ'ér") == "nüer"
      assert TonePairs.base_pinyin(nil) == ""
    end

    test "keeps ü distinct from u so lǜ does not collide with lù" do
      assert TonePairs.base_pinyin("lǜ") == "lü"
      assert TonePairs.base_pinyin("lù") == "lu"
      refute TonePairs.base_pinyin("lǜ") == TonePairs.base_pinyin("lù")
    end

    test "tone signatures ignore formatting but preserve tone marks" do
      assert TonePairs.tone_signature("Běi jīng") == TonePairs.tone_signature("běijīng")
      refute TonePairs.tone_signature("mā") == TonePairs.tone_signature("mǎ")
    end
  end

  describe "list_rounds/1" do
    test "pairs words with the same base pinyin and different tones" do
      ma = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā"})
      horse = dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ"})

      assert [round] = TonePairs.list_rounds()

      assert round.base == "ma"
      assert MapSet.new([round.left.id, round.right.id]) == MapSet.new([ma.id, horse.id])
      assert round.target_side in [:left, :right]
      assert TonePairs.base_pinyin(round.left.pinyin) == TonePairs.base_pinyin(round.right.pinyin)
      refute round.left.pinyin == round.right.pinyin
    end

    test "ignores same-tone homophones and polyphonic entries with the same written word" do
      dictionary_entry_fixture(%{simplified: "八", pinyin: "bā"})
      dictionary_entry_fixture(%{simplified: "疤", pinyin: "bā"})
      dictionary_entry_fixture(%{simplified: "背", pinyin: "bēi"})
      dictionary_entry_fixture(%{simplified: "背", pinyin: "bèi"})
      dictionary_entry_fixture(%{simplified: "猫", pinyin: "māo"})

      assert TonePairs.list_rounds() == []
    end

    test "ignores different pronunciations and respects the limit" do
      dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā"})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ"})
      dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù"})
      dictionary_entry_fixture(%{simplified: "猫", pinyin: "māo"})
      dictionary_entry_fixture(%{simplified: "毛", pinyin: "máo"})

      rounds = TonePairs.list_rounds(limit: 2)
      assert length(rounds) == 2
      assert Enum.all?(rounds, &(&1.base in ["ma", "shu", "mao"]))
      assert length(Enum.uniq_by(rounds, & &1.base)) == 2
    end

    test "filters by HSK level" do
      dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 2})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 2})

      assert [%{base: "ma"}] = TonePairs.list_rounds(hsk_level: 1)
      assert [%{base: "shu"}] = TonePairs.list_rounds(hsk_level: 2)
      assert TonePairs.list_rounds(hsk_level: 3) == []
    end

    test "returns the same rounds and target sides for the same seed" do
      for {a, pa, b, pb} <- [
            {"妈", "mā", "马", "mǎ"},
            {"书", "shū", "树", "shù"},
            {"猫", "māo", "毛", "máo"}
          ] do
        dictionary_entry_fixture(%{simplified: a, pinyin: pa})
        dictionary_entry_fixture(%{simplified: b, pinyin: pb})
      end

      first = TonePairs.list_rounds(seed: 42, limit: 3)
      second = TonePairs.list_rounds(seed: 42, limit: 3)

      assert Enum.map(first, &{&1.base, &1.left.id, &1.right.id, &1.target_side}) ==
               Enum.map(second, &{&1.base, &1.left.id, &1.right.id, &1.target_side})
    end

    test "filters by curated difficulty pool" do
      {left_word, right_word} = find_pool_pair(:easy)

      left =
        dictionary_entry_fixture(%{
          simplified: left_word.simplified,
          pinyin: left_word.pinyin,
          hsk_level: left_word.hsk_level
        })

      right =
        dictionary_entry_fixture(%{
          simplified: right_word.simplified,
          pinyin: right_word.pinyin,
          hsk_level: right_word.hsk_level
        })

      assert [round] = TonePairs.list_rounds(difficulty: :easy)

      assert MapSet.new([round.left.id, round.right.id]) ==
               MapSet.new([left.id, right.id])

      assert TonePairs.list_rounds(difficulty: :expert) == []
    end

    test "filters by entry ids" do
      ma = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā"})
      horse = dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ"})
      dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù"})

      assert [%{base: "ma"}] = TonePairs.list_rounds(entry_ids: [ma.id, horse.id])
      assert TonePairs.list_rounds(entry_ids: [ma.id]) == []
      assert TonePairs.list_rounds(entry_ids: []) == []
    end
  end

  defp find_pool_pair(level) do
    TonePools.words(level)
    |> Enum.group_by(&TonePairs.base_pinyin(&1.pinyin))
    |> Enum.find_value(fn {base, words} ->
      if base == "" do
        nil
      else
        Enum.find_value(words, fn left ->
          Enum.find_value(words, fn right ->
            if left.simplified != right.simplified and
                 TonePairs.tone_signature(left.pinyin) != TonePairs.tone_signature(right.pinyin) do
              {left, right}
            end
          end)
        end)
      end
    end)
  end
end
