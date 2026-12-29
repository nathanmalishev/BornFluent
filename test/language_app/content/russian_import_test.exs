defmodule LanguageApp.Content.RussianImportTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.RussianImport
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  defp write_fixture(records, filename \\ "words.json") do
    dir =
      Path.join(System.tmp_dir!(), "russian_import_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    path = Path.join(dir, filename)
    File.write!(path, Jason.encode!(records))
    on_exit(fn -> File.rm_rf(dir) end)
    path
  end

  defp fixture_records do
    [
      %{
        "simplified" => "делать",
        "traditional" => nil,
        "pinyin" => "де́лать",
        "definitions" => ["to do", "to make"],
        "hsk_level" => 1,
        "pos" => "verb",
        "frequency_rank" => 1,
        "forms" => [
          "делать",
          "делаю",
          "ДЕЛАТЬ",
          %{"surface" => "СДЕЛАЛ", "reading" => "сде́лал"}
        ]
      },
      %{
        "simplified" => "мама",
        "traditional" => nil,
        "pinyin" => "ма́ма",
        "definitions" => ["mother", "mom"],
        "hsk_level" => 1,
        "pos" => "noun",
        "frequency_rank" => 2
      },
      %{
        "simplified" => "ребёнок",
        "traditional" => nil,
        "pinyin" => "ребёнок",
        "definitions" => ["child"],
        "hsk_level" => 2,
        "pos" => "noun",
        "frequency_rank" => 3,
        "forms" => ["ребёнок", "ребёнка"]
      }
    ]
  end

  describe "import_file/2 with a small fixture" do
    setup do
      %{path: write_fixture(fixture_records())}
    end

    test "imports entries and forms with language_code ru", %{path: path} do
      report = RussianImport.import_file!(path)

      assert report.source_records == 3
      assert report.unique_entries == 3
      assert report.count_by_level == %{1 => 2, 2 => 1}
      assert report.upserted == 3
      assert report.forms_upserted == 6
      assert report.db_matched == 3
      assert report.source_path == path
      assert report.attribution =~ "Russian"

      entries = Repo.all(DictionaryEntry)
      assert length(entries) == 3
      assert Enum.all?(entries, &(&1.language_code == "ru"))

      delat =
        Repo.get_by!(DictionaryEntry,
          language_code: "ru",
          simplified: "делать",
          pinyin: "де́лать"
        )

      assert delat.definitions == ["to do", "to make"]
      assert delat.hsk_level == 1
      assert delat.pos == "verb"
      assert delat.frequency_rank == 1
      assert delat.traditional == nil

      forms =
        Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^delat.id)

      assert Enum.sort(Enum.map(forms, & &1.normalized)) == ["делать", "делаю", "сделал"]
      assert Enum.all?(forms, &(&1.language_code == "ru"))

      # Duplicate normalized form "ДЕЛАТЬ"/"делать" collapsed into one row.
      assert Enum.count(forms, &(&1.normalized == "делать")) == 1

      sdel = Enum.find(forms, &(&1.normalized == "сделал"))
      assert sdel.surface == "СДЕЛАЛ"
      assert sdel.reading == "сде́лал"

      mama =
        Repo.get_by!(DictionaryEntry, language_code: "ru", simplified: "мама", pinyin: "ма́ма")

      assert [%{surface: "мама", normalized: "мама", reading: nil}] =
               Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^mama.id)

      rebenok =
        Repo.get_by!(DictionaryEntry,
          language_code: "ru",
          simplified: "ребёнок",
          pinyin: "ребёнок"
        )

      assert Enum.sort(
               Repo.all(
                 from f in DictionaryForm,
                   where: f.dictionary_entry_id == ^rebenok.id,
                   select: f.normalized
               )
             ) == ["ребенка", "ребенок"]
    end

    test "is idempotent when run repeatedly", %{path: path} do
      first = RussianImport.import_file!(path)
      second = RussianImport.import_file!(path)

      assert first.unique_entries == second.unique_entries
      assert first.forms_upserted == second.forms_upserted
      assert Repo.aggregate(DictionaryEntry, :count) == 3
      assert Repo.aggregate(DictionaryForm, :count) == 6

      delat =
        Repo.get_by!(DictionaryEntry,
          language_code: "ru",
          simplified: "делать",
          pinyin: "де́лать"
        )

      assert delat.definitions == ["to do", "to make"]
    end

    test "updates existing rows on a later import without duplicating", %{path: path} do
      RussianImport.import_file!(path)

      updated =
        fixture_records()
        |> List.update_at(0, fn record ->
          record
          |> Map.put("definitions", ["to do (updated)"])
          |> Map.put("hsk_level", 2)
        end)

      updated_path = write_fixture(updated, "words_updated.json")
      report = RussianImport.import_file!(updated_path)

      assert report.unique_entries == 3
      assert Repo.aggregate(DictionaryEntry, :count) == 3

      delat =
        Repo.get_by!(DictionaryEntry,
          language_code: "ru",
          simplified: "делать",
          pinyin: "де́лать"
        )

      assert delat.definitions == ["to do (updated)"]
      assert delat.hsk_level == 2
      assert Repo.aggregate(DictionaryForm, :count) == 6
    end

    test "verify/1 checks expected keys and reports missing entries", %{path: path} do
      RussianImport.import_file!(path)
      {:ok, rows, _total, _dup_keys, _extra_rows} = RussianImport.prepare(path)

      assert {:ok, 3} = RussianImport.verify(rows)
      assert {:ok, 3} = RussianImport.verify(path)

      fake_row = %{language_code: "ru", simplified: "нет", pinyin: "не́т", hsk_level: 1}
      assert {:error, {:missing_entries, 1, _}} = RussianImport.verify(rows ++ [fake_row])
    end
  end

  describe "mix content.import_russian" do
    test "imports a fixture file and prints a concise summary" do
      path = write_fixture(fixture_records())

      output =
        capture_io(fn ->
          Mix.Tasks.Content.ImportRussian.run(["--file", path])
        end)

      assert output =~ "Russian import complete"
      assert output =~ ~r/source records:\s+3/
      assert output =~ ~r/unique entries:\s+3/
      assert output =~ ~r/forms upserted:\s+6/
      assert output =~ ~r/database matched:\s+3/
      assert output =~ "A1: 2"
      assert output =~ "A2: 1"
      assert output =~ "CC BY-SA"
      assert output =~ "priv/data/ru/ATTRIBUTION.md"
      assert Repo.aggregate(DictionaryEntry, :count) == 3
    end
  end

  describe "invalid input" do
    test "returns an error for a missing file" do
      missing =
        Path.join(
          System.tmp_dir!(),
          "missing_russian_words_#{System.unique_integer([:positive])}.json"
        )

      assert {:error, {:file_read_failed, ^missing, :enoent}} = RussianImport.import_file(missing)

      assert_raise RuntimeError, ~r/Russian import failed/, fn ->
        RussianImport.import_file!(missing)
      end
    end

    test "returns an error for invalid JSON" do
      dir =
        Path.join(System.tmp_dir!(), "russian_import_bad_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      path = Path.join(dir, "words.json")
      File.write!(path, "not json")
      assert {:error, {:invalid_json, _}} = RussianImport.import_file(path)

      File.write!(path, Jason.encode!(%{"words" => []}))
      assert {:error, :invalid_json_root} = RussianImport.import_file(path)
    end

    test "returns an error for an invalid record" do
      path =
        write_fixture([
          %{
            "simplified" => "делать",
            "pinyin" => "де́лать",
            "definitions" => ["to do"],
            "hsk_level" => 9,
            "pos" => "verb",
            "frequency_rank" => 1
          }
        ])

      assert {:error, {:invalid_record, :hsk_level, _}} = RussianImport.import_file(path)
    end
  end

  describe "curated starter dataset" do
    test "prepares unique CEFR A1-B1 entries with Cyrillic readings and forms" do
      assert {:ok, rows, total, dup_keys, extra_rows} =
               RussianImport.prepare(RussianImport.default_path())

      assert total in 150..300
      assert length(rows) == total
      assert dup_keys == 0
      assert extra_rows == 0

      assert Enum.all?(rows, &(&1.hsk_level in 1..3))
      assert Map.keys(RussianImport.count_levels(rows)) |> Enum.sort() == [1, 2, 3]

      keys = Enum.map(rows, &{&1.simplified, &1.pinyin})
      assert length(Enum.uniq(keys)) == length(keys)

      for row <- rows do
        assert Regex.match?(~r/^[\p{Cyrillic}\s-]+$/u, row.simplified)
        assert Regex.match?(~r/^[\p{Cyrillic}\p{M}\s-]+$/u, row.pinyin)

        assert String.contains?(row.pinyin, "ё") or String.contains?(row.pinyin, "́") or
                 not Regex.match?(~r/[аеёиоуыэюя]/iu, row.pinyin)

        assert row.definitions != [] and length(row.definitions) <= 3
        assert row.pos != ""
        assert is_integer(row.frequency_rank) and row.frequency_rank >= 1
        assert row.forms != []

        for form <- row.forms do
          assert Regex.match?(~r/^[\p{Cyrillic}\s-]+$/u, form.surface)
          assert form.normalized != ""
        end

        normalized = Enum.map(row.forms, & &1.normalized)
        assert length(Enum.uniq(normalized)) == length(normalized)
        assert row.simplified in Enum.map(row.forms, & &1.surface)
      end

      ranks = Enum.map(rows, & &1.frequency_rank) |> Enum.sort()
      assert ranks == Enum.to_list(1..total)
    end

    test "imports the curated dataset and verify/0 matches every entry" do
      report = RussianImport.import_file!(RussianImport.default_path())

      assert report.unique_entries in 150..300
      assert report.db_matched == report.unique_entries
      assert {:ok, matched} = RussianImport.verify()
      assert matched == report.unique_entries
    end
  end
end
