defmodule LanguageApp.Content.FrenchImportTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureIO

  alias LanguageApp.Content.FrenchImport
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  defp write_fixture(records, filename \\ "words.json") do
    dir =
      Path.join(System.tmp_dir!(), "french_import_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    path = Path.join(dir, filename)
    File.write!(path, Jason.encode!(records))
    on_exit(fn -> File.rm_rf(dir) end)
    path
  end

  defp fixture_records do
    [
      %{
        "simplified" => "parler",
        "traditional" => nil,
        "pinyin" => "parler",
        "definitions" => ["to speak", "to talk"],
        "hsk_level" => 1,
        "pos" => "verb",
        "frequency_rank" => 1,
        "forms" => [
          "parler",
          "parle",
          "PARLER",
          %{"surface" => "PARLÉ", "reading" => "parlé"}
        ]
      },
      %{
        "simplified" => "mère",
        "traditional" => nil,
        "pinyin" => "mère",
        "definitions" => ["mother"],
        "hsk_level" => 1,
        "pos" => "noun",
        "frequency_rank" => 2
      },
      %{
        "simplified" => "école",
        "traditional" => nil,
        "pinyin" => "école",
        "definitions" => ["school"],
        "hsk_level" => 2,
        "pos" => "noun",
        "frequency_rank" => 3,
        "forms" => ["école", "écoles", "ÉCOLE", "ecole"]
      }
    ]
  end

  describe "default paths and attribution" do
    test "point at the French dataset" do
      assert FrenchImport.default_path() == "priv/data/fr/words.json"
      assert FrenchImport.attribution_path() == "priv/data/fr/ATTRIBUTION.md"

      summary = FrenchImport.attribution_summary()
      assert summary =~ "French"
      assert summary =~ "CC BY-SA"
      assert summary =~ "French Wiktionary"
      assert summary =~ "Leipzig"
      assert summary =~ "fr frequency lists"
      assert summary =~ "priv/data/fr/ATTRIBUTION.md"
    end
  end

  describe "import_file/2 with a small fixture" do
    setup do
      %{path: write_fixture(fixture_records())}
    end

    test "imports entries and forms with language_code fr", %{path: path} do
      report = FrenchImport.import_file!(path)

      assert report.source_records == 3
      assert report.unique_entries == 3
      assert report.count_by_level == %{1 => 2, 2 => 1}
      assert report.upserted == 3
      assert report.forms_upserted == 7
      assert report.db_matched == 3
      assert report.source_path == path
      assert report.attribution =~ "French"

      entries = Repo.all(DictionaryEntry)
      assert length(entries) == 3
      assert Enum.all?(entries, &(&1.language_code == "fr"))

      parler =
        Repo.get_by!(DictionaryEntry,
          language_code: "fr",
          simplified: "parler",
          pinyin: "parler"
        )

      assert parler.definitions == ["to speak", "to talk"]
      assert parler.hsk_level == 1
      assert parler.pos == "verb"
      assert parler.frequency_rank == 1
      assert parler.traditional == nil

      forms = Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^parler.id)

      assert Enum.sort(Enum.map(forms, & &1.normalized)) == ["parle", "parler", "parlé"]
      assert Enum.all?(forms, &(&1.language_code == "fr"))

      # Duplicate normalized form "PARLER"/"parler" collapsed into one row.
      assert Enum.count(forms, &(&1.normalized == "parler")) == 1

      # Bare string forms fall back to the surface as their reading.
      assert Enum.find(forms, &(&1.normalized == "parler")).reading == "parler"
      assert Enum.find(forms, &(&1.normalized == "parle")).reading == "parle"

      # Explicit %{surface, reading} objects keep the supplied reading.
      parle = Enum.find(forms, &(&1.normalized == "parlé"))
      assert parle.surface == "PARLÉ"
      assert parle.reading == "parlé"

      mere =
        Repo.get_by!(DictionaryEntry, language_code: "fr", simplified: "mère", pinyin: "mère")

      assert [%{surface: "mère", normalized: "mère", reading: "mère"}] =
               Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^mere.id)

      ecole =
        Repo.get_by!(DictionaryEntry, language_code: "fr", simplified: "école", pinyin: "école")

      # Accents are preserved during normalization: "ecole" stays distinct from "école".
      assert MapSet.new(
               Repo.all(
                 from f in DictionaryForm,
                   where: f.dictionary_entry_id == ^ecole.id,
                   select: f.normalized
               )
             ) == MapSet.new(["ecole", "école", "écoles"])
    end

    test "is idempotent when run repeatedly", %{path: path} do
      first = FrenchImport.import_file!(path)
      second = FrenchImport.import_file!(path)

      assert first.unique_entries == second.unique_entries
      assert first.forms_upserted == second.forms_upserted
      assert Repo.aggregate(DictionaryEntry, :count) == 3
      assert Repo.aggregate(DictionaryForm, :count) == 7

      parler =
        Repo.get_by!(DictionaryEntry,
          language_code: "fr",
          simplified: "parler",
          pinyin: "parler"
        )

      assert parler.definitions == ["to speak", "to talk"]
    end

    test "updates existing rows on a later import without duplicating", %{path: path} do
      FrenchImport.import_file!(path)

      updated =
        fixture_records()
        |> List.update_at(0, fn record ->
          record
          |> Map.put("definitions", ["to speak (updated)"])
          |> Map.put("hsk_level", 2)
        end)

      updated_path = write_fixture(updated, "words_updated.json")
      report = FrenchImport.import_file!(updated_path)

      assert report.unique_entries == 3
      assert Repo.aggregate(DictionaryEntry, :count) == 3

      parler =
        Repo.get_by!(DictionaryEntry,
          language_code: "fr",
          simplified: "parler",
          pinyin: "parler"
        )

      assert parler.definitions == ["to speak (updated)"]
      assert parler.hsk_level == 2
      assert Repo.aggregate(DictionaryForm, :count) == 7
    end

    test "verify/1 checks expected keys and reports missing entries", %{path: path} do
      FrenchImport.import_file!(path)
      {:ok, rows, _total, _dup_keys, _extra_rows} = FrenchImport.prepare(path)

      assert {:ok, 3} = FrenchImport.verify(rows)
      assert {:ok, 3} = FrenchImport.verify(path)

      fake_row = %{language_code: "fr", simplified: "absent", pinyin: "absent", hsk_level: 1}
      assert {:error, {:missing_entries, 1, _}} = FrenchImport.verify(rows ++ [fake_row])
    end

    test "verify/1 reports level count mismatches", %{path: path} do
      FrenchImport.import_file!(path)

      Repo.update_all(
        from(d in DictionaryEntry, where: d.language_code == "fr" and d.simplified == "mère"),
        set: [hsk_level: 2]
      )

      assert {:error,
              {:level_count_mismatch, expected: %{1 => 2, 2 => 1}, actual: %{1 => 1, 2 => 2}}} =
               FrenchImport.verify(path)
    end
  end

  describe "duplicate record merging" do
    test "merges duplicate (simplified, pinyin) records deterministically" do
      records = [
        %{
          "simplified" => "livre",
          "pinyin" => "livre",
          "definitions" => ["book"],
          "hsk_level" => 2,
          "pos" => "noun",
          "frequency_rank" => 10,
          "forms" => ["livre", "livres"]
        },
        %{
          "simplified" => "livre",
          "pinyin" => "livre",
          "definitions" => ["book", "volume"],
          "hsk_level" => 1,
          "pos" => "",
          "frequency_rank" => 5,
          "forms" => ["livre", %{"surface" => "LIVRES", "reading" => "livres"}]
        }
      ]

      path = write_fixture(records, "duplicate_words.json")

      assert {:ok, [row], 2, 1, 1} = FrenchImport.prepare(path)
      assert row.language_code == "fr"
      assert row.simplified == "livre"
      assert row.pinyin == "livre"
      assert row.hsk_level == 1
      assert row.frequency_rank == 5
      assert row.pos == "noun"
      assert row.definitions == ["book", "volume"]
      assert Enum.map(row.forms, & &1.normalized) == ["livre", "livres"]

      report = FrenchImport.import_file!(path)
      assert report.source_records == 2
      assert report.unique_entries == 1
      assert report.upserted == 1
      assert report.forms_upserted == 2
      assert report.count_by_level == %{1 => 1}
      assert Repo.aggregate(DictionaryEntry, :count) == 1
      assert Repo.aggregate(DictionaryForm, :count) == 2
    end
  end

  describe "mix content.import_french" do
    test "imports a fixture file and prints a concise summary" do
      path = write_fixture(fixture_records())

      output =
        capture_io(fn ->
          Mix.Tasks.Content.ImportFrench.run(["--file", path])
        end)

      assert output =~ "French import complete"
      assert output =~ ~r/source records:\s+3/
      assert output =~ ~r/unique entries:\s+3/
      assert output =~ ~r/forms upserted:\s+7/
      assert output =~ ~r/database matched:\s+3/
      assert output =~ "A1: 2"
      assert output =~ "A2: 1"
      assert output =~ "CC BY-SA"
      assert output =~ "priv/data/fr/ATTRIBUTION.md"
      assert Repo.aggregate(DictionaryEntry, :count) == 3
    end
  end

  describe "invalid input" do
    test "returns an error for a missing file" do
      missing =
        Path.join(
          System.tmp_dir!(),
          "missing_french_words_#{System.unique_integer([:positive])}.json"
        )

      assert {:error, {:file_read_failed, ^missing, :enoent}} = FrenchImport.import_file(missing)

      assert_raise RuntimeError, ~r/French import failed/, fn ->
        FrenchImport.import_file!(missing)
      end
    end

    test "returns an error for invalid JSON" do
      dir =
        Path.join(System.tmp_dir!(), "french_import_bad_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      path = Path.join(dir, "words.json")
      File.write!(path, "not json")
      assert {:error, {:invalid_json, _}} = FrenchImport.import_file(path)

      File.write!(path, Jason.encode!(%{"words" => []}))
      assert {:error, :invalid_json_root} = FrenchImport.import_file(path)
    end

    test "returns an error for an invalid record or form" do
      path =
        write_fixture([
          %{
            "simplified" => "parler",
            "pinyin" => "parler",
            "definitions" => ["to speak"],
            "hsk_level" => 9,
            "pos" => "verb",
            "frequency_rank" => 1
          }
        ])

      assert {:error, {:invalid_record, :hsk_level, _}} = FrenchImport.import_file(path)

      bad_form_path =
        write_fixture(
          [
            %{
              "simplified" => "parler",
              "pinyin" => "parler",
              "definitions" => ["to speak"],
              "hsk_level" => 1,
              "pos" => "verb",
              "frequency_rank" => 1,
              "forms" => [%{"surface" => ""}]
            }
          ],
          "bad_form.json"
        )

      assert {:error, {:invalid_form, _}} = FrenchImport.import_file(bad_form_path)
    end
  end
end
