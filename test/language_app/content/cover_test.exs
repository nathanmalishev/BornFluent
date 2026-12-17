defmodule LanguageApp.Content.CoverTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Cover

  test "generates deterministic well-formed SVG with escaped titles" do
    story = %{
      "title_zh" => "山 & 水 <故事>",
      "title_en" => "Mountains & Water <Story>",
      "hsk_level" => 3,
      "slug" => "hsk3-1"
    }

    svg = Cover.svg(story)

    assert String.starts_with?(svg, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
    assert svg =~ "<svg xmlns=\"http://www.w3.org/2000/svg\""
    assert String.ends_with?(svg, "</svg>")
    assert svg =~ "aria-label=\"山 &amp; 水 &lt;故事&gt; — HSK 3\""
    refute svg =~ ">HSK 3<"
    assert svg =~ "山 &amp; 水 &lt;故事&gt;"
    assert svg =~ "Mountains &amp; Water &lt;Story&gt;"

    # Deterministic for the same story metadata.
    assert Cover.svg(story) == svg

    # Different slug/story yields a different palette/variant.
    other = Map.put(story, "slug", "hsk3-2")
    refute Cover.svg(other) == svg
  end

  test "renders deterministic roaming cats standing on the ground" do
    story = %{
      "title_zh" => "小猫",
      "title_en" => "Little Cat",
      "hsk_level" => 1,
      "slug" => "hsk1-cat"
    }

    svg = Cover.svg(story)
    cats = Regex.scan(~r/<g transform="translate\((\d+) (\d+)\) scale\(/, svg)

    assert length(cats) in 1..4
    assert Cover.svg(story) == svg

    for [_, x, baseline_y] <- cats do
      assert String.to_integer(x) in 60..899
      assert String.to_integer(baseline_y) in 540..563
    end
  end

  test "wraps long Chinese titles onto two lines and truncates English titles" do
    story = %{
      "title_zh" => "这是一个非常非常长的中文故事标题",
      "title_en" => String.duplicate("A very long English title ", 4),
      "hsk_level" => 9,
      "slug" => "hsk9-long"
    }

    svg = Cover.svg(story)
    assert svg =~ "<tspan"
    assert svg =~ "…"
    refute svg =~ ">HSK 9<"
  end

  test "svg is well-formed XML (validated with Python stdlib parser)" do
    svg =
      Cover.svg(%{
        "title_zh" => "一天",
        "title_en" => "One Day",
        "hsk_level" => 1,
        "slug" => "hsk1-one-day"
      })

    tmp = Path.join(System.tmp_dir!(), "cover_test_#{System.unique_integer([:positive])}.svg")
    File.write!(tmp, svg)
    on_exit(fn -> File.rm(tmp) end)
    script = "import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1]); print('ok')"
    {output, status} = System.cmd("python3", ["-c", script, tmp], stderr_to_stdout: true)
    assert status == 0, "SVG is not well-formed XML: #{output}"
    assert String.trim(output) == "ok"
  end

  test "cover_key/2 builds the expected storage key" do
    assert Cover.cover_key("hsk1-1") == "seed/covers/hsk1-1.svg"
    assert Cover.cover_key("abc", "test-prefix") == "test-prefix/covers/abc.svg"
  end
end
