defmodule LanguageApp.Content.HanziComponentsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.HanziComponents

  test "returns decomposition, radical, and etymology for common characters" do
    assert %{
             decomposition: "⿰女子",
             radical: "女",
             hint: hint,
             etymology_type: "ideographic"
           } = HanziComponents.get("好")

    assert hint =~ "woman"
    assert hint =~ "son"
  end

  test "returns pictophonetic components for 像" do
    assert %{
             decomposition: "⿰亻象",
             radical: "亻",
             hint: "person",
             etymology_type: "pictophonetic"
           } = HanziComponents.get("像")
  end

  test "extracts unique component characters from IDS decomposition strings" do
    assert HanziComponents.component_chars("⿰女子") == ["女", "子"]
    assert HanziComponents.component_chars("⿰亻象") == ["亻", "象"]
    assert HanziComponents.component_chars("⿰女女") == ["女"]
    assert HanziComponents.component_chars("？") == []
    assert HanziComponents.component_chars(nil) == []
  end

  test "trims surrounding whitespace before lookup" do
    assert HanziComponents.get(" 好 ") == HanziComponents.get("好")
  end

  test "returns nil for unknown or multi-character input" do
    assert HanziComponents.get("") == nil
    assert HanziComponents.get("你好") == nil
    assert HanziComponents.get("𠀀") == nil
    assert HanziComponents.get(nil) == nil
  end

  test "exposes a cached map of all characters" do
    all = HanziComponents.all()
    assert is_map(all)
    assert map_size(all) > 5_000
    assert all["好"].decomposition == "⿰女子"
  end
end
