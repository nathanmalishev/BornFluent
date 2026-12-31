defmodule Mix.Tasks.ContentCoverageTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.SeedManifest

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "content_coverage_task_#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    manifest = %{
      "schema_version" => 1,
      "stories" => [
        %{
          "hsk_level" => 1,
          "slug" => "hsk1-1",
          "chapters" => [
            %{
              "sentences" => [
                %{
                  "tokens" => [
                    %{"surface" => "在", "dictionary_simplified" => "在"},
                    %{"surface" => "学校", "dictionary_simplified" => "学校"}
                  ]
                }
              ]
            }
          ]
        }
      ]
    }

    manifest_path = Path.join(tmp, "stories.json")
    File.write!(manifest_path, Jason.encode!(manifest))

    %{manifest_path: manifest_path, tmp: tmp}
  end

  test "prints a text coverage report with missing words", context do
    output =
      capture_io(fn ->
        Mix.Tasks.Content.Coverage.run([
          "--levels",
          "1",
          "--missing",
          "2",
          "--manifest",
          context.manifest_path
        ])
      end)

    assert output =~ "HSK vocabulary coverage"
    assert output =~ "1 seed stories"
    assert output =~ "HSK 1"
    assert output =~ "497"
    assert output =~ "2/497 (0.4%)"
    assert output =~ "Missing HSK 1 words (showing 2 of 495, most frequent first)"
  end

  test "writes JSON and Markdown reports", context do
    json_path = Path.join(context.tmp, "coverage.json")

    output =
      capture_io(fn ->
        Mix.Tasks.Content.Coverage.run([
          "--levels",
          "1-2",
          "--format",
          "json",
          "--output",
          json_path,
          "--manifest",
          context.manifest_path
        ])
      end)

    assert output =~ "Wrote HSK coverage report"

    report = json_path |> File.read!() |> Jason.decode!()
    assert report["stories"] == 1
    assert report["levels"]["1"]["total"] == 497
    assert report["levels"]["1"]["covered"] == 2
    assert report["levels"]["1"]["missing"] == 495
    assert length(report["levels"]["1"]["missing_words"]) == 495
    assert report["levels"]["2"]["total"] == 747
    assert report["levels"]["2"]["covered"] == 0

    markdown_output =
      capture_io(fn ->
        Mix.Tasks.Content.Coverage.run([
          "--levels",
          "1",
          "--missing",
          "1",
          "--format",
          "markdown",
          "--manifest",
          context.manifest_path
        ])
      end)

    assert markdown_output =~ "| Level | Stories | Words | Covered | Missing | Coverage |"
    assert markdown_output =~ "## HSK 1 missing words (495, most frequent first)"
  end

  test "raises for invalid options" do
    assert_raise Mix.Error, ~r/--format must be one of/, fn ->
      Mix.Tasks.Content.Coverage.run(["--format", "csv"])
    end

    assert_raise Mix.Error, ~r/HSK levels must be integers/, fn ->
      Mix.Tasks.Content.Coverage.run(["--levels", "0"])
    end
  end

  test "report on the real seed manifest includes current story counts", _context do
    manifest = SeedManifest.load!()

    assert manifest["stories"] != []

    output =
      capture_io(fn ->
        Mix.Tasks.Content.Coverage.run(["--levels", "1", "--missing", "0"])
      end)

    assert output =~ "seed stories"
    assert output =~ "HSK 1"
  end
end
