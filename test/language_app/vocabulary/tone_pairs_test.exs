defmodule LanguageApp.Vocabulary.TonePairsTest do
  use LanguageApp.DataCase

  alias LanguageApp.Vocabulary.TonePairs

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
end
