defmodule LanguageApp.Content.VerifierTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Verifier

  test "normalizes a passing verifier response with minor issues" do
    raw = %{
      "passed" => true,
      "score" => 92,
      "issues" => [
        %{
          "category" => "style",
          "severity" => "minor",
          "sentence" => "你好。",
          "description" => "Could be more natural."
        }
      ],
      "summary" => "Good story."
    }

    assert {:ok, normalized} = Verifier.normalize(raw)
    assert normalized.passed
    assert normalized.reported_passed
    assert normalized.score == 92
    assert normalized.summary == "Good story."
    assert normalized.blocking_issues == []

    assert [
             %{
               category: "style",
               severity: "minor",
               sentence: "你好。",
               description: "Could be more natural."
             }
           ] =
             normalized.issues

    assert Verifier.notes(normalized) =~ "AI verifier passed (score 92)"
    assert Verifier.notes(normalized) =~ "Good story."
  end

  test "fails when verifier reports failed, low score, or major/critical issues" do
    assert {:ok, %{passed: false}} =
             Verifier.normalize(%{
               "passed" => false,
               "score" => 95,
               "issues" => [],
               "summary" => "No."
             })

    assert {:ok, %{passed: false}} =
             Verifier.normalize(%{
               "passed" => true,
               "score" => 60,
               "issues" => [],
               "summary" => "Low."
             })

    raw = %{
      "passed" => true,
      "score" => 90,
      "issues" => [
        %{
          "category" => "grammar",
          "severity" => "major",
          "sentence" => "x",
          "description" => "Bad grammar."
        },
        %{
          "category" => "safety",
          "severity" => "critical",
          "sentence" => "",
          "description" => "Unsafe."
        }
      ],
      "summary" => "Contradictory pass flag."
    }

    assert {:ok, normalized} = Verifier.normalize(raw)
    refute normalized.passed
    assert normalized.reported_passed
    assert length(normalized.blocking_issues) == 2
    assert Verifier.notes(normalized) =~ "AI verifier failed"
    assert Verifier.notes(normalized) =~ "Bad grammar."
  end

  test "honours a custom verifier_min_score" do
    raw = %{"passed" => true, "score" => 65, "issues" => [], "summary" => "Ok."}
    assert {:ok, %{passed: false}} = Verifier.normalize(raw)
    assert {:ok, %{passed: true}} = Verifier.normalize(raw, verifier_min_score: 60)
  end

  test "rejects malformed verifier responses" do
    assert {:error, {:invalid_verifier_response, _}} =
             Verifier.normalize(%{"passed" => "yes", "score" => 90})

    assert {:error, {:invalid_verifier_response, _}} =
             Verifier.normalize(%{"passed" => true, "score" => 200})

    assert {:error, {:invalid_verifier_response, _}} =
             Verifier.normalize(%{"passed" => true, "score" => 90, "issues" => "nope"})

    assert {:error, {:invalid_verifier_response, _}} = Verifier.normalize(%{})
  end

  test "normalizes string issues and defaults unknown severities to major" do
    assert {:ok, %{passed: false, issues: [issue], blocking_issues: [_]}} =
             Verifier.normalize(%{
               "passed" => true,
               "score" => 85,
               "issues" => [%{"description" => "Something wrong", "severity" => "weird"}],
               "summary" => "Hmm."
             })

    assert issue.severity == "major"
    assert issue.category == "other"
  end

  test "to_map/1 returns a JSON-friendly map" do
    {:ok, normalized} =
      Verifier.normalize(%{"passed" => true, "score" => 88, "issues" => [], "summary" => "Ok."})

    map = Verifier.to_map(normalized)
    assert map["passed"] == true
    assert map["score"] == 88
    assert map["issues"] == []
  end

  test "soft_level ignores major level issues for custom stories" do
    raw = %{
      "passed" => false,
      "score" => 80,
      "issues" => [
        %{
          "category" => "level",
          "severity" => "major",
          "sentence" => "我们喝咖啡。",
          "description" => "咖啡 is above HSK 1."
        }
      ],
      "summary" => "Only level issue."
    }

    assert {:ok, %{passed: false, blocking_issues: [_]}} = Verifier.normalize(raw)

    assert {:ok, %{passed: true, blocking_issues: []}} =
             Verifier.normalize(raw, soft_level: true)

    # The soft-level override still respects a safety score floor.
    assert {:ok, %{passed: false}} =
             Verifier.normalize(Map.put(raw, "score", 10), soft_level: true)

    minor_level =
      update_in(raw, ["issues", Access.at(0)], fn issue ->
        Map.put(issue, "severity", "minor")
      end)

    assert {:ok, %{passed: true}} = Verifier.normalize(minor_level, soft_level: true)

    major_grammar =
      %{
        raw
        | "issues" => [
            %{
              "category" => "grammar",
              "severity" => "major",
              "sentence" => "我们喝咖啡。",
              "description" => "Bad grammar."
            }
            | raw["issues"]
          ]
      }

    assert {:ok, %{passed: false}} = Verifier.normalize(major_grammar, soft_level: true)
  end
end
