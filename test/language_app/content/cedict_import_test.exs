defmodule LanguageApp.Content.CedictImportTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.CedictImport
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.CedictEntry

  defp write_fixture(content, ext) do
    dir = Path.join(System.tmp_dir!(), "cedict_import_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "cedict.#{ext}")

    body = if ext == "gz", do: :zlib.gzip(content), else: content
    File.write!(path, body)
    on_exit(fn -> File.rm_rf(dir) end)
    path
  end

  describe "parse_line/1" do
    test "parses a standard CC-CEDICT line with tone-marked pinyin" do
      assert {:ok, row} =
               CedictImport.parse_line("同學 同学 [tong2 xue2] /classmate/fellow student/CL:位[wei4]/")

      assert row.traditional == "同學"
      assert row.simplified == "同学"
      assert row.pinyin == "tóng xué"
      assert row.pinyin_numbered == "tong2 xue2"
      assert row.definitions == ["classmate", "fellow student", "CL:位[wei4]"]
    end

    test "skips comments, blank lines, and malformed lines" do
      assert :skip = CedictImport.parse_line("# CC-CEDICT")
      assert :skip = CedictImport.parse_line("")
      assert :skip = CedictImport.parse_line("not a cedict line")
    end
  end

  describe "import_file/2 with a small fixture" do
    test "imports plain-text CC-CEDICT rows and is idempotent" do
      content = """
      # CC-CEDICT
      同學 同学 [tong2 xue2] /classmate/
      錢 钱 [qian2] /coin/money/
      """

      path = write_fixture(content, "u8")

      first = CedictImport.import_file!(path)
      assert first.source_entries == 2
      assert first.skipped_lines == 1
      assert first.upserted == 2
      assert first.db_count == 2
      assert first.attribution =~ "CC-CEDICT"

      assert Repo.get_by!(CedictEntry, simplified: "同学").pinyin == "tóng xué"

      updated = """
      同學 同学 [tong2 xue2] /classmate/schoolmate/
      錢 钱 [qian2] /coin/money/
      """

      path2 = write_fixture(updated, "u8")
      second = CedictImport.import_file!(path2)

      assert second.upserted == 2
      assert Repo.aggregate(CedictEntry, :count) == 2

      assert Repo.get_by!(CedictEntry, simplified: "同学").definitions == [
               "classmate",
               "schoolmate"
             ]
    end

    test "reads gzipped CC-CEDICT files" do
      path = write_fixture("亻 亻 [ren2] /\"person\" radical/\n", "gz")

      report = CedictImport.import_file!(path)

      assert report.source_entries == 1
      assert report.upserted == 1

      row = Repo.get_by!(CedictEntry, simplified: "亻")
      assert row.pinyin == "rén"
      assert row.definitions == ["\"person\" radical"]
    end
  end

  test "packaged full CC-CEDICT dataset exists" do
    assert File.exists?(CedictImport.default_path())
    assert File.exists?(CedictImport.attribution_path())
  end
end
