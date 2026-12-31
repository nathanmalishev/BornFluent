defmodule LanguageApp.Content.CoverageTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Coverage

  defp entries do
    [
      %{simplified: "在", pinyin: "zài", hsk_level: 1, frequency_rank: 5, definitions: ["at"]},
      %{
        simplified: "学校",
        pinyin: "xuéxiào",
        hsk_level: 1,
        frequency_rank: 430,
        definitions: ["school"]
      },
      %{
        simplified: "小",
        pinyin: "xiǎo",
        hsk_level: 1,
        frequency_rank: 100,
        definitions: ["small"]
      },
      %{
        simplified: "老师",
        pinyin: "lǎoshī",
        hsk_level: 2,
        frequency_rank: 20,
        definitions: ["teacher"]
      },
      %{
        simplified: "公园",
        pinyin: "gōngyuán",
        hsk_level: 2,
        frequency_rank: 50,
        definitions: ["park"]
      },
      %{
        simplified: "咖啡",
        pinyin: "kāfēi",
        hsk_level: 3,
        frequency_rank: 300,
        definitions: ["coffee"]
      },
      # Duplicate Simplified form across levels: lowest level/rank wins.
      %{simplified: "地", pinyin: "dì", hsk_level: 4, frequency_rank: 2, definitions: ["earth"]},
      %{simplified: "地", pinyin: "de", hsk_level: 1, frequency_rank: 9, definitions: ["particle"]}
    ]
  end

  defp story(level, words) do
    %{
      "hsk_level" => level,
      "chapters" => [
        %{
          "sentences" => [
            %{
              "tokens" =>
                Enum.map(words, fn word ->
                  %{"surface" => word, "dictionary_simplified" => word}
                end)
            }
          ]
        }
      ]
    }
  end

  test "analyze/3 reports anywhere and at-or-below-level coverage" do
    stories = [
      story(1, ["在", "学校", "老师"]),
      story(3, ["咖啡"])
    ]

    report = Coverage.analyze(stories, entries(), levels: [1, 2, 3])

    level1 = report.levels[1]
    assert level1.total == 4
    assert level1.stories == 1
    assert level1.covered == 2
    assert level1.missing == 2
    assert level1.covered_by_level == 2
    assert level1.missing_by_level == 2
    assert Enum.map(level1.missing_words, & &1.simplified) == ["地", "小"]

    # 老师 is used in an HSK 1 story, so it is covered both anywhere and
    # at-or-below HSK 2. 公园 is missing in both views.
    level2 = report.levels[2]
    assert level2.total == 2
    assert level2.covered == 1
    assert level2.missing == 1
    assert level2.covered_by_level == 1
    assert level2.missing_by_level == 1
    assert Enum.map(level2.missing_words, & &1.simplified) == ["公园"]

    level3 = report.levels[3]
    assert level3.total == 1
    assert level3.covered == 1
    assert level3.missing == 0

    assert report.stories == 2
    assert report.totals.total == 7
    assert report.totals.covered == 4
    assert report.totals.missing == 3
  end

  test "missing_words/4 distinguishes anywhere from by-level scope" do
    # 老师 (HSK 2) appears only in an HSK 4 story; 公园 never appears.
    stories = [story(4, ["老师"])]

    assert Enum.map(
             Coverage.missing_words(stories, 2, entries(), scope: :anywhere),
             & &1.simplified
           ) == ["公园"]

    assert Enum.map(
             Coverage.missing_words(stories, 2, entries(), scope: :by_level),
             & &1.simplified
           ) == ["老师", "公园"]
  end

  test "plan_batches/5 chunks missing words by frequency and fills from by-level gaps" do
    stories = [
      story(1, ["在"]),
      # 咖啡 (HSK 3) appears only in an HSK 5 story, so it is missing by level.
      story(5, ["咖啡"])
    ]

    batches = Coverage.plan_batches(stories, 1, entries(), 2, max_batches: 2)

    # Multi-character words are batched before single-character words; within
    # each group, lowest frequency rank first (地 rank 9, 小 rank 100).
    assert Enum.map(batches, fn batch -> Enum.map(batch, & &1.simplified) end) == [
             ["学校", "地"],
             ["小"]
           ]

    # Level 3: 咖啡 is used only in an HSK 5 story, so `anywhere` is empty but
    # `by_level` picks it up.
    assert [[%{simplified: "咖啡"}]] = Coverage.plan_batches(stories, 3, entries(), 5)
  end

  test "plan_batches/5 prefers content words over function words and skips sensitive words" do
    pos_entries = [
      %{
        simplified: "必须",
        pinyin: "bìxū",
        hsk_level: 2,
        frequency_rank: 1,
        pos: "Adv",
        definitions: ["must"]
      },
      %{
        simplified: "战争",
        pinyin: "zhànzhēng",
        hsk_level: 2,
        frequency_rank: 2,
        pos: "N",
        definitions: ["war"]
      },
      %{
        simplified: "机会",
        pinyin: "jīhuì",
        hsk_level: 2,
        frequency_rank: 100,
        pos: "N",
        definitions: ["chance"]
      }
    ]

    assert [[%{simplified: "机会"}, %{simplified: "必须"}]] =
             Coverage.plan_batches([], 2, pos_entries, 5)

    assert [[%{simplified: "机会"}]] =
             Coverage.plan_batches([], 2, pos_entries, 5, exclude_words: ["战争", "必须"])

    assert_raise ArgumentError, ~r/:max_batches/, fn ->
      Coverage.plan_batches([], 2, pos_entries, 5, max_batches: -1)
    end
  end

  test "normalize_entries/1 deduplicates by Simplified form deterministically" do
    normalized = Coverage.normalize_entries(entries())

    assert Enum.find(normalized, &(&1.simplified == "地")).hsk_level == 1
    assert Enum.find(normalized, &(&1.simplified == "地")).pinyin == "de"
  end
end
