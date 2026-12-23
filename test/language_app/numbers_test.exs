defmodule LanguageApp.NumbersTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Numbers

  describe "to_chinese/1 and variants/1" do
    test "converts common numbers" do
      assert Numbers.to_chinese(0) == "零"
      assert Numbers.to_chinese(7) == "七"
      assert Numbers.to_chinese(10) == "十"
      assert Numbers.to_chinese(15) == "十五"
      assert Numbers.to_chinese(22) == "二十二"
      assert Numbers.to_chinese(105) == "一百零五"
      assert Numbers.to_chinese(200) == "二百"
      assert Numbers.to_chinese(999) == "九百九十九"
      assert Numbers.to_chinese(1001) == "一千零一"
      assert Numbers.to_chinese(1100) == "一千一百"
      assert Numbers.to_chinese(1200) == "一千二百"
      assert Numbers.to_chinese(10_000) == "一万"
      assert Numbers.to_chinese(12_050) == "一万二千零五十"
    end

    test "produces colloquial and digit-by-digit variants" do
      assert "两百" in Numbers.variants(200)
      assert "两千" in Numbers.variants(2000)
      assert "一千二" in Numbers.variants(1200)
      assert "一万二" in Numbers.variants(12_000)
      assert "一千一" in Numbers.variants(1100)
      assert "一千一百" in Numbers.variants(1100)
      assert "一万一" in Numbers.variants(11_000)
      assert "一零五" in Numbers.variants(105)
      assert "一二零五零" in Numbers.variants(12_050)
    end
  end

  describe "parse_answer/1 and matches?/2" do
    test "parses digits and Chinese numerals" do
      assert Numbers.parse_answer("105") == 105
      assert Numbers.parse_answer(" 1,200 ") == 1200
      assert Numbers.parse_answer("一百零五") == 105
      assert Numbers.parse_answer("一千二") == 1200
      assert Numbers.parse_answer("一千零二") == 1002
      assert Numbers.parse_answer("十猫") == nil
      assert Numbers.parse_answer("二百") == 200
      assert Numbers.parse_answer("一零五") == 105
      assert Numbers.parse_answer("zero") == nil
    end

    test "matches accepted variants and tone-less pinyin" do
      assert Numbers.matches?(105, "105")
      assert Numbers.matches?(105, "一百零五")
      assert Numbers.matches?(105, "一零五")
      assert Numbers.matches?(105, "yi bai ling wu")
      assert Numbers.matches?(1200, "一千二")
      assert Numbers.matches?(1100, "一千一")
      assert Numbers.matches?(1100, "yi qian yi")
      assert Numbers.matches?(1002, "一千二") == false
      assert Numbers.matches?(10, "十猫") == false
      assert Numbers.matches?(200, "两百")
      assert Numbers.matches?(105, "一百零六") == false
      assert Numbers.matches?(105, nil) == false
    end
  end

  describe "list_rounds/3" do
    test "is deterministic by seed, unique, and level-scoped" do
      rounds = Numbers.list_rounds(:easy, 42, 10)
      same = Numbers.list_rounds(:easy, 42, 10)

      assert length(rounds) == 10
      assert Enum.map(rounds, & &1.value) == Enum.map(same, & &1.value)
      assert rounds |> Enum.map(& &1.value) |> Enum.uniq() |> length() == 10
      assert Enum.all?(rounds, &(&1.value in 1..99))
      assert Enum.all?(rounds, &(&1.zh_text in &1.variants))

      medium = Numbers.list_rounds(:medium, 42, 10)
      assert Enum.all?(medium, &(&1.value in 100..999))

      hard = Numbers.list_rounds(:hard, 42, 10)
      assert Enum.all?(hard, &(&1.value in 1000..99_999))
    end
  end

  describe "spot_round/3 and judge_spot/2" do
    test "builds a deterministic sequence with the target present" do
      sequence = Numbers.spot_round(:medium, 77, total: 8, target_count: 1)
      same = Numbers.spot_round(:medium, 77, total: 8, target_count: 1)

      assert sequence.items == same.items
      assert length(sequence.items) == 8
      assert Enum.count(sequence.items, & &1.target?) == 1
      assert Enum.any?(sequence.items, &(&1.number == sequence.target))
      assert Enum.all?(sequence.items, &(&1.zh_text in &1.variants))
      assert Enum.all?(sequence.items, &(&1.duration_ms > 0))
    end

    test "judges target taps within the window and rejects wrong or late taps" do
      sequence = Numbers.spot_round(:easy, 5, total: 4, target_count: 1)
      target_item = Enum.find(sequence.items, & &1.target?)
      wrong_item = Enum.find(sequence.items, &(not &1.target?))

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => 100
             }) == :correct

      # The tap window is 3 seconds from the clip start.
      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => 2_900
             }) == :correct

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => 3_100
             }) == :too_slow

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => target_item.duration_ms + 5000
             }) == :too_slow

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => wrong_item.index,
               "offset_ms" => 100
             }) == :wrong_number

      assert Numbers.judge_spot(sequence, %{"clip_index" => 99}) == :invalid_tap
    end
  end
end
