defmodule LanguageApp.Content.HskImportTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.HskImport
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  defp write_fixture(records) do
    dir = Path.join(System.tmp_dir!(), "hsk_import_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "hsk_words.json")
    File.write!(path, Jason.encode!(records))
    on_exit(fn -> File.rm_rf(dir) end)
    path
  end

  describe "import_file/2 with a small fixture" do
    setup do
      records = [
        %{
          "source_id" => "L1-0001",
          "simplified" => "好",
          "traditional" => "好",
          "pinyin" => "hǎo",
          "definitions" => ["good", "well"],
          "hsk_level" => 1,
          "pos" => "A",
          "frequency_rank" => 20
        },
        %{
          "source_id" => "L2-0001",
          "simplified" => "好",
          "traditional" => "好",
          "pinyin" => "hǎo",
          "definitions" => ["well", "to be fond of"],
          "hsk_level" => 2,
          "pos" => "V",
          "frequency_rank" => 5
        },
        %{
          "source_id" => "L1-0002",
          "simplified" => "爱",
          "traditional" => "愛",
          "pinyin" => "ài",
          "definitions" => ["to love"],
          "hsk_level" => 1,
          "pos" => "V",
          "frequency_rank" => nil
        },
        %{
          "source_id" => "L3-0001",
          "simplified" => "好",
          "traditional" => "好",
          "pinyin" => "hào",
          "definitions" => ["to like"],
          "hsk_level" => 3,
          "pos" => "V",
          "frequency_rank" => 900
        }
      ]

      %{path: write_fixture(records)}
    end

    test "maps fields, merges duplicate (simplified, pinyin) keys and verifies", %{path: path} do
      report = HskImport.import_file!(path)

      assert report.source_records == 4
      assert report.unique_entries == 3
      assert report.merged_duplicate_keys == 1
      assert report.merged_extra_rows == 1
      assert report.db_matched == 3
      assert report.count_by_level == %{1 => 2, 3 => 1}
      assert report.attribution =~ "CC-CEDICT"

      assert Repo.aggregate(DictionaryEntry, :count) == 3

      hao = Repo.get_by!(DictionaryEntry, simplified: "好", pinyin: "hǎo")
      assert hao.hsk_level == 1
      assert hao.frequency_rank == 5
      assert hao.traditional == "好"
      assert hao.pos == "A"
      # Union in deterministic order (level 1 row first, then level 2), deduped.
      assert hao.definitions == ["good", "well", "to be fond of"]

      # Same simplified form with a different pinyin stays a separate entry.
      hao4 = Repo.get_by!(DictionaryEntry, simplified: "好", pinyin: "hào")
      assert hao4.hsk_level == 3
      assert hao4.definitions == ["to like"]

      ai = Repo.get_by!(DictionaryEntry, simplified: "爱", pinyin: "ài")
      assert ai.traditional == "愛"
      assert ai.definitions == ["to love"]
      assert ai.frequency_rank == nil
    end

    test "is idempotent when run repeatedly", %{path: path} do
      first = HskImport.import_file!(path)
      second = HskImport.import_file!(path)

      assert first.unique_entries == second.unique_entries
      assert Repo.aggregate(DictionaryEntry, :count) == 3

      hao = Repo.get_by!(DictionaryEntry, simplified: "好", pinyin: "hǎo")
      assert hao.hsk_level == 1
      assert hao.frequency_rank == 5
      assert hao.definitions == ["good", "well", "to be fond of"]
    end

    test "reports missing entries during verification", %{path: path} do
      HskImport.import_file!(path, verify: false)
      {:ok, rows, _total, _dup, _extra} = HskImport.prepare(path)
      assert {:ok, 3} = HskImport.verify(rows)

      fake_row = %{simplified: "不存在", pinyin: "bù cún zài", hsk_level: 1}
      assert {:error, {:missing_entries, 1, _}} = HskImport.verify(rows ++ [fake_row])
    end

    test "rejects invalid records" do
      bad =
        write_fixture([
          %{"simplified" => "好", "pinyin" => "hǎo", "hsk_level" => 0, "definitions" => []}
        ])

      assert {:error, {:invalid_record, :hsk_level, _}} = HskImport.import_file(bad)
    end
  end

  describe "real dataset preparation" do
    test "merges the 11,092 source records into 11,008 unique entries deterministically" do
      assert {:ok, rows, total, dup_keys, extra_rows} =
               HskImport.prepare(HskImport.default_path())

      assert total == 11_092
      assert length(rows) == 11_008
      assert dup_keys == 82
      assert extra_rows == 84

      counts = HskImport.count_levels(rows)

      assert counts[1] + counts[2] + counts[3] + counts[4] + counts[5] + counts[6] + counts[7] +
               counts[8] + counts[9] == 11_008

      # 白 appears at HSK 1 and HSK 3; merged row keeps HSK 1.
      bai = Enum.find(rows, &(&1.simplified == "白" and &1.pinyin == "bái"))
      assert bai.hsk_level == 1
      assert is_list(bai.definitions) and bai.definitions != []
      assert is_integer(bai.frequency_rank)

      # Example record field mapping.
      ai = Enum.find(rows, &(&1.simplified == "爱" and &1.pinyin == "ài"))
      assert ai.hsk_level == 1
      assert ai.traditional == "愛"
      assert ai.pos == "V"
      assert ai.frequency_rank == 130
      assert "to love; to be fond of; to like" in ai.definitions
    end
  end
end
