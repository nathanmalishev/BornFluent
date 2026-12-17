defmodule LanguageApp.Content.CastTest do
  use ExUnit.Case, async: false

  alias LanguageApp.Content.{Cast, Speech}

  describe "normalize/1 and characters/1" do
    test "normalizes maps with string or atom keys and tolerates invalid values" do
      assert Cast.normalize(%{
               "characters" => ["妈妈", 123],
               "voices" => %{"narrator" => "zh-CN-XiaoxiaoNeural"}
             }) == %{
               "characters" => ["妈妈"],
               "voices" => %{"narrator" => "zh-CN-XiaoxiaoNeural"}
             }

      assert Cast.normalize(%{characters: ["老师"], voices: %{narrator: "v"}}) == %{
               "characters" => ["老师"],
               "voices" => %{"narrator" => "v"}
             }

      assert Cast.normalize(nil) == %{"characters" => [], "voices" => %{}}
      assert Cast.characters(nil) == []
      assert Cast.characters(%{"cast" => %{"characters" => ["妈妈"]}}) == ["妈妈"]
      assert Cast.speakers(%{"characters" => ["妈妈", "老师"]}) == ["narrator", "妈妈", "老师"]
    end

    test "member?/2 recognizes narrator and listed characters only" do
      cast = %{"characters" => ["妈妈"], "voices" => %{}}

      assert Cast.member?(cast, "narrator")
      assert Cast.member?(cast, "妈妈")
      refute Cast.member?(cast, "老师")
      refute Cast.member?(cast, nil)
    end
  end

  describe "assign_voices/2" do
    test "assigns distinct voices from the pool to narrator and every character" do
      cast = %{"characters" => ["妈妈", "老师"], "voices" => %{}}
      assigned = Cast.assign_voices(cast)

      assert assigned["characters"] == ["妈妈", "老师"]
      voices = assigned["voices"]
      assert Map.keys(voices) |> Enum.sort() == ["narrator", "妈妈", "老师"]
      values = Map.values(voices)
      assert Enum.all?(values, &(&1 in Speech.voices()))
      assert length(Enum.uniq(values)) == 3
      assert Cast.voice_for(assigned, "妈妈") == voices["妈妈"]
      assert Cast.voice_for(assigned, "unknown") == voices["narrator"]
    end

    test "preserves existing voice assignments for the same speakers" do
      cast = %{
        "characters" => ["妈妈", "老师"],
        "voices" => %{
          "narrator" => "zh-CN-XiaoxiaoNeural",
          "妈妈" => "zh-CN-XiaoyiNeural"
        }
      }

      assigned = Cast.assign_voices(cast)
      voices = assigned["voices"]

      assert voices["narrator"] == "zh-CN-XiaoxiaoNeural"
      assert voices["妈妈"] == "zh-CN-XiaoyiNeural"
      assert voices["老师"] in Speech.voices()
      assert voices["老师"] not in ["zh-CN-XiaoxiaoNeural", "zh-CN-XiaoyiNeural"]
    end

    test "a pinned voice is used for every speaker" do
      cast = %{"characters" => ["妈妈", "老师"], "voices" => %{}}

      assigned = Cast.assign_voices(cast, voice: "zh-CN-YunxiNeural")

      assert assigned["voices"] == %{
               "narrator" => "zh-CN-YunxiNeural",
               "妈妈" => "zh-CN-YunxiNeural",
               "老师" => "zh-CN-YunxiNeural"
             }
    end
  end
end
