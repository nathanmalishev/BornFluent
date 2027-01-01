defmodule LanguageApp.Content.SpanishImportTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureIO

  alias LanguageApp.Content.SpanishImport
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  defp write_fixture(records, filename \\ "words.json") do
    dir =
      Path.join(System.tmp_dir!(), "spanish_import_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    path = Path.join(dir, filename)
    File.write!(path, Jason.encode!(records))
    on_exit(fn -> File.rm_rf(dir) end)
    path
  end

  defp fixture_records do
    [
      %{
        "simplified" => "hablar",
        "traditional" => nil,
        "pinyin" => "hablar",
        "definitions" => ["to speak", "to talk"],
        "hsk_level" => 1,
        "pos" => "verb",
        "frequency_rank" => 1,
        "forms" => [
          "hablar",
          "hablo",
          "HABLAR",
          %{"surface" => "HABLÉ", "reading" => "hablé"}
        ]
      },
      %{
        "simplified" => "madre",
        "traditional" => nil,
        "pinyin" => "madre",
        "definitions" => ["mother"],
        "hsk_level" => 1,
        "pos" => "noun",
        "frequency_rank" => 2
      },
      %{
        "simplified" => "niño",
        "traditional" => nil,
        "pinyin" => "niño",
        "definitions" => ["child"],
        "hsk_level" => 2,
        "pos" => "noun",
        "frequency_rank" => 3,
        "forms" => ["niño", "niños", "NIÑO", "nino"]
      }
    ]
  end

  describe "default paths and attribution" do
    test "point at the Spanish dataset" do
      assert SpanishImport.default_path() == "priv/data/es/words.json"
      assert SpanishImport.attribution_path() == "priv/data/es/ATTRIBUTION.md"

      summary = SpanishImport.attribution_summary()
      assert summary =~ "Spanish"
      assert summary =~ "CC BY-SA"
      assert summary =~ "priv/data/es/ATTRIBUTION.md"
    end
  end

  describe "import_file/2 with a small fixture" do
    setup do
      %{path: write_fixture(fixture_records())}
    end

    test "imports entries and forms with language_code es", %{path: path} do
      report = SpanishImport.import_file!(path)

      assert report.source_records == 3
      assert report.unique_entries == 3
      assert report.count_by_level == %{1 => 2, 2 => 1}
      assert report.upserted == 3
      assert report.forms_upserted == 7
      assert report.db_matched == 3
      assert report.source_path == path
      assert report.attribution =~ "Spanish"

      entries = Repo.all(DictionaryEntry)
      assert length(entries) == 3
      assert Enum.all?(entries, &(&1.language_code == "es"))

      hablar =
        Repo.get_by!(DictionaryEntry,
          language_code: "es",
          simplified: "hablar",
          pinyin: "hablar"
        )

      assert hablar.definitions == ["to speak", "to talk"]
      assert hablar.hsk_level == 1
      assert hablar.pos == "verb"
      assert hablar.frequency_rank == 1
      assert hablar.traditional == nil

      forms = Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^hablar.id)

      assert Enum.sort(Enum.map(forms, & &1.normalized)) == ["hablar", "hablo", "hablé"]
      assert Enum.all?(forms, &(&1.language_code == "es"))

      # Duplicate normalized form "HABLAR"/"hablar" collapsed into one row.
      assert Enum.count(forms, &(&1.normalized == "hablar")) == 1

      # Bare string forms fall back to the surface as their reading.
      assert Enum.find(forms, &(&1.normalized == "hablar")).reading == "hablar"
      assert Enum.find(forms, &(&1.normalized == "hablo")).reading == "hablo"

      # Explicit %{surface, reading} objects keep the supplied reading.
      sable = Enum.find(forms, &(&1.normalized == "hablé"))
      assert sable.surface == "HABLÉ"
      assert sable.reading == "hablé"

      madre =
        Repo.get_by!(DictionaryEntry, language_code: "es", simplified: "madre", pinyin: "madre")

      assert [%{surface: "madre", normalized: "madre", reading: "madre"}] =
               Repo.all(from f in DictionaryForm, where: f.dictionary_entry_id == ^madre.id)

      nino =
        Repo.get_by!(DictionaryEntry, language_code: "es", simplified: "niño", pinyin: "niño")

      # Accents are preserved during normalization: "nino" stays distinct from "niño".
      assert MapSet.new(
               Repo.all(
                 from f in DictionaryForm,
                   where: f.dictionary_entry_id == ^nino.id,
                   select: f.normalized
               )
             ) == MapSet.new(["nino", "niño", "niños"])
    end

    test "is idempotent when run repeatedly", %{path: path} do
      first = SpanishImport.import_file!(path)
      second = SpanishImport.import_file!(path)

      assert first.unique_entries == second.unique_entries
      assert first.forms_upserted == second.forms_upserted
      assert Repo.aggregate(DictionaryEntry, :count) == 3
      assert Repo.aggregate(DictionaryForm, :count) == 7

      hablar =
        Repo.get_by!(DictionaryEntry,
          language_code: "es",
          simplified: "hablar",
          pinyin: "hablar"
        )

      assert hablar.definitions == ["to speak", "to talk"]
    end

    test "updates existing rows on a later import without duplicating", %{path: path} do
      SpanishImport.import_file!(path)

      updated =
        fixture_records()
        |> List.update_at(0, fn record ->
          record
          |> Map.put("definitions", ["to speak (updated)"])
          |> Map.put("hsk_level", 2)
        end)

      updated_path = write_fixture(updated, "words_updated.json")
      report = SpanishImport.import_file!(updated_path)

      assert report.unique_entries == 3
      assert Repo.aggregate(DictionaryEntry, :count) == 3

      hablar =
        Repo.get_by!(DictionaryEntry,
          language_code: "es",
          simplified: "hablar",
          pinyin: "hablar"
        )

      assert hablar.definitions == ["to speak (updated)"]
      assert hablar.hsk_level == 2
      assert Repo.aggregate(DictionaryForm, :count) == 7
    end

    test "verify/1 checks expected keys and reports missing entries", %{path: path} do
      SpanishImport.import_file!(path)
      {:ok, rows, _total, _dup_keys, _extra_rows} = SpanishImport.prepare(path)

      assert {:ok, 3} = SpanishImport.verify(rows)
      assert {:ok, 3} = SpanishImport.verify(path)

      fake_row = %{language_code: "es", simplified: "ausente", pinyin: "ausente", hsk_level: 1}
      assert {:error, {:missing_entries, 1, _}} = SpanishImport.verify(rows ++ [fake_row])
    end

    test "verify/1 reports level count mismatches", %{path: path} do
      SpanishImport.import_file!(path)

      Repo.update_all(
        from(d in DictionaryEntry, where: d.language_code == "es" and d.simplified == "madre"),
        set: [hsk_level: 2]
      )

      assert {:error,
              {:level_count_mismatch, expected: %{1 => 2, 2 => 1}, actual: %{1 => 1, 2 => 2}}} =
               SpanishImport.verify(path)
    end
  end

  describe "duplicate record merging" do
    test "merges duplicate (simplified, pinyin) records deterministically" do
      records = [
        %{
          "simplified" => "libro",
          "pinyin" => "libro",
          "definitions" => ["book"],
          "hsk_level" => 2,
          "pos" => "noun",
          "frequency_rank" => 10,
          "forms" => ["libro", "libros"]
        },
        %{
          "simplified" => "libro",
          "pinyin" => "libro",
          "definitions" => ["book", "volume"],
          "hsk_level" => 1,
          "pos" => "",
          "frequency_rank" => 5,
          "forms" => ["libro", %{"surface" => "LIBROS", "reading" => "libros"}]
        }
      ]

      path = write_fixture(records, "duplicate_words.json")

      assert {:ok, [row], 2, 1, 1} = SpanishImport.prepare(path)
      assert row.language_code == "es"
      assert row.simplified == "libro"
      assert row.pinyin == "libro"
      assert row.hsk_level == 1
      assert row.frequency_rank == 5
      assert row.pos == "noun"
      assert row.definitions == ["book", "volume"]
      assert Enum.map(row.forms, & &1.normalized) == ["libro", "libros"]

      report = SpanishImport.import_file!(path)
      assert report.source_records == 2
      assert report.unique_entries == 1
      assert report.upserted == 1
      assert report.forms_upserted == 2
      assert report.count_by_level == %{1 => 1}
      assert Repo.aggregate(DictionaryEntry, :count) == 1
      assert Repo.aggregate(DictionaryForm, :count) == 2
    end
  end

  describe "mix content.import_spanish" do
    test "imports a fixture file and prints a concise summary" do
      path = write_fixture(fixture_records())

      output =
        capture_io(fn ->
          Mix.Tasks.Content.ImportSpanish.run(["--file", path])
        end)

      assert output =~ "Spanish import complete"
      assert output =~ ~r/source records:\s+3/
      assert output =~ ~r/unique entries:\s+3/
      assert output =~ ~r/forms upserted:\s+7/
      assert output =~ ~r/database matched:\s+3/
      assert output =~ "A1: 2"
      assert output =~ "A2: 1"
      assert output =~ "CC BY-SA"
      assert output =~ "priv/data/es/ATTRIBUTION.md"
      assert Repo.aggregate(DictionaryEntry, :count) == 3
    end
  end

  describe "invalid input" do
    test "returns an error for a missing file" do
      missing =
        Path.join(
          System.tmp_dir!(),
          "missing_spanish_words_#{System.unique_integer([:positive])}.json"
        )

      assert {:error, {:file_read_failed, ^missing, :enoent}} = SpanishImport.import_file(missing)

      assert_raise RuntimeError, ~r/Spanish import failed/, fn ->
        SpanishImport.import_file!(missing)
      end
    end

    test "returns an error for invalid JSON" do
      dir =
        Path.join(System.tmp_dir!(), "spanish_import_bad_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      path = Path.join(dir, "words.json")
      File.write!(path, "not json")
      assert {:error, {:invalid_json, _}} = SpanishImport.import_file(path)

      File.write!(path, Jason.encode!(%{"words" => []}))
      assert {:error, :invalid_json_root} = SpanishImport.import_file(path)
    end

    test "returns an error for an invalid record or form" do
      path =
        write_fixture([
          %{
            "simplified" => "hablar",
            "pinyin" => "hablar",
            "definitions" => ["to speak"],
            "hsk_level" => 9,
            "pos" => "verb",
            "frequency_rank" => 1
          }
        ])

      assert {:error, {:invalid_record, :hsk_level, _}} = SpanishImport.import_file(path)

      bad_form_path =
        write_fixture(
          [
            %{
              "simplified" => "hablar",
              "pinyin" => "hablar",
              "definitions" => ["to speak"],
              "hsk_level" => 1,
              "pos" => "verb",
              "frequency_rank" => 1,
              "forms" => [%{"surface" => ""}]
            }
          ],
          "bad_form.json"
        )

      assert {:error, {:invalid_form, _}} = SpanishImport.import_file(bad_form_path)
    end
  end
end
