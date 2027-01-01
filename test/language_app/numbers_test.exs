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

  describe "Spanish number support" do
    test "converts 0..99,999 to standard Spanish words" do
      cases = [
        {0, "cero"},
        {1, "uno"},
        {7, "siete"},
        {10, "diez"},
        {15, "quince"},
        {16, "dieciséis"},
        {21, "veintiuno"},
        {22, "veintidós"},
        {26, "veintiséis"},
        {29, "veintinueve"},
        {30, "treinta"},
        {31, "treinta y uno"},
        {99, "noventa y nueve"},
        {100, "cien"},
        {101, "ciento uno"},
        {110, "ciento diez"},
        {121, "ciento veintiuno"},
        {200, "doscientos"},
        {500, "quinientos"},
        {700, "setecientos"},
        {999, "novecientos noventa y nueve"},
        {1000, "mil"},
        {1001, "mil uno"},
        {1100, "mil cien"},
        {2000, "dos mil"},
        {21_000, "veintiún mil"},
        {31_000, "treinta y un mil"},
        {99_999, "noventa y nueve mil novecientos noventa y nueve"}
      ]

      for {number, words} <- cases do
        assert Numbers.to_spanish(number) == words
        assert Numbers.to_words(number, "es") == words
      end

      assert Numbers.variants(21, "es") == ["veintiuno"]
      assert Numbers.variants(21, "es") != Numbers.variants(21, "zh")
      assert Numbers.spoken_texts(105, "es") == ["ciento cinco"]
      assert Numbers.variants(105) == Numbers.variants(105, "zh")
    end

    test "parses digits and Spanish words and matches accent-insensitively" do
      assert Numbers.parse_answer("1,200", "es") == 1200
      assert Numbers.parse_answer("veintidós", "es") == 22
      assert Numbers.parse_answer("veintidos", "es") == 22
      assert Numbers.parse_answer("treinta y un mil", "es") == 31_000
      assert Numbers.parse_answer("veintiún mil", "es") == 21_000

      assert Numbers.parse_answer(
               "noventa y nueve mil novecientos noventa y nueve",
               "es"
             ) == 99_999

      assert Numbers.parse_answer("cero", "es") == 0
      assert Numbers.parse_answer("hola", "es") == nil
      assert Numbers.matches?(22, "veintidos", "es")
      assert Numbers.matches?(105, "¡Ciento cinco!", "es")
      assert Numbers.matches?(1200, "1200", "es")
      assert Numbers.matches?(31_000, "treinta y un mil", "es")
      assert Numbers.matches?(105, "一百零五", "es") == false
      assert Numbers.matches?(105, "ciento seis", "es") == false
      assert Numbers.matches?(105, nil, "es") == false
      assert Numbers.parse_answer("1,5", "es") == nil
      assert Numbers.parse_answer("1.5", "es") == nil
      assert Numbers.parse_answer("1.000", "es") == 1_000
      assert Numbers.parse_answer("34.445", "es") == 34_445

      sequence = Numbers.spot_round(:hard, 123, language: "es", total: 8)

      assert Enum.all?(sequence.items, fn item ->
               item.duration_ms < 6_000 and item.duration_ms >= 700
             end)
    end

    test "pregen texts use only the requested language" do
      es_texts = Numbers.pregen_texts("es")
      zh_texts = Numbers.pregen_texts()

      assert "veintiuno" in es_texts
      assert "ciento cinco" in es_texts
      assert Enum.all?(es_texts, &(Numbers.parse_answer(&1, "es") != nil))
      refute Enum.any?(es_texts, &Regex.match?(~r/\p{Han}/u, &1))
      assert "一百零五" in zh_texts
      refute "ciento cinco" in zh_texts
      assert zh_texts == Numbers.pregen_texts("zh")
    end

    test "builds deterministic Spanish listening rounds" do
      rounds = Numbers.list_rounds(:easy, 42, 10, "es")
      same = Numbers.list_rounds(:easy, 42, 10, "es")

      assert length(rounds) == 10
      assert Enum.map(rounds, & &1.value) == Enum.map(same, & &1.value)
      assert rounds |> Enum.map(& &1.value) |> Enum.uniq() |> length() == 10

      for round <- rounds do
        expected = Numbers.to_spanish(round.value)
        assert round.chinese == expected
        assert round.zh_text == expected
        assert round.pinyin == ""
        assert round.variants == [expected]
        assert round.pinyin_variants == []
      end

      built = Numbers.build_round(21, 42, 0, "es")
      assert built.zh_text == "veintiuno"
      assert built.variants == ["veintiuno"]
      assert built.pinyin_variants == []
      assert Numbers.build_round(21, 42, 0, "es") == built
    end

    test "builds deterministic Spanish Spot Your Number sequences" do
      sequence = Numbers.spot_round(:medium, 77, total: 8, target_count: 1, language: "es")
      same = Numbers.spot_round(:medium, 77, total: 8, target_count: 1, language: "es")

      assert sequence.items == same.items
      assert sequence.target_chinese == Numbers.to_spanish(sequence.target)
      assert sequence.target_pinyin == ""
      assert length(sequence.items) == 8
      assert Enum.count(sequence.items, & &1.target?) == 1

      for item <- sequence.items do
        expected = Numbers.to_spanish(item.number)
        assert item.zh_text == expected
        assert item.variants == [expected]
        assert item.pinyin == ""
      end

      target_item = Enum.find(sequence.items, & &1.target?)
      wrong_item = Enum.find(sequence.items, &(not &1.target?))

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => 100
             }) == :correct

      late_offset = max(target_item.duration_ms, 3_000) + 100

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => target_item.index,
               "offset_ms" => late_offset
             }) == :too_slow

      assert Numbers.judge_spot(sequence, %{
               "clip_index" => wrong_item.index,
               "offset_ms" => 100
             }) == :wrong_number
    end
  end
end
