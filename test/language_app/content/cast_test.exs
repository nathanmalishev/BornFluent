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

    test "main_voice assigns the narrator and gender-aware distinct character voices" do
      cast = %{"characters" => ["妈妈", "爸爸", "老师"], "voices" => %{}}

      assigned = Cast.assign_voices(cast, main_voice: "zh-CN-XiaoxiaoNeural")
      voices = assigned["voices"]

      assert voices["narrator"] == "zh-CN-XiaoxiaoNeural"
      assert voices["妈妈"] != voices["narrator"]
      assert Speech.voice_gender(voices["妈妈"]) == :female
      assert Speech.voice_gender(voices["爸爸"]) == :male
      assert voices["爸爸"] != voices["narrator"]
      assert voices["老师"] in Speech.voices()
      assert voices["老师"] not in [voices["narrator"], voices["妈妈"], voices["爸爸"]]
      assert length(Enum.uniq(Map.values(voices))) == 4
      assert Enum.all?(Map.values(voices), &(&1 in Speech.voices()))
    end

    test "main_voice mode preserves existing character voices and overrides narrator" do
      cast = %{
        "characters" => ["妈妈", "老师"],
        "voices" => %{
          "narrator" => "zh-CN-YunjianNeural",
          "妈妈" => "zh-CN-XiaoyiNeural"
        }
      }

      assigned = Cast.assign_voices(cast, main_voice: "zh-CN-YunxiNeural")
      voices = assigned["voices"]

      assert voices["narrator"] == "zh-CN-YunxiNeural"
      assert voices["妈妈"] == "zh-CN-XiaoyiNeural"
      assert voices["老师"] in Speech.voices()
      assert voices["老师"] not in ["zh-CN-YunxiNeural", "zh-CN-XiaoyiNeural"]
    end

    test "role_gender/1 classifies common role nouns and voice genders" do
      assert Cast.role_gender("妈妈") == :female
      assert Cast.role_gender("姐姐") == :female
      assert Cast.role_gender("爸爸") == :male
      assert Cast.role_gender("哥哥") == :male
      assert Cast.role_gender("老师") == :neutral
      assert Cast.role_gender(nil) == :neutral

      assert Speech.voice_gender("zh-CN-XiaochenNeural") == :female
      assert Speech.voice_gender("zh-CN-YunxiNeural") == :male
      assert Speech.voice_gender("unknown") == nil
    end
  end

  describe "gender-aware cast" do
    test "normalizes character objects, narrator_gender and explicit genders" do
      cast =
        Cast.normalize(%{
          "characters" => [
            %{"name" => "爸爸", "gender" => "male"},
            %{"name" => "老师", "gender" => "female"}
          ],
          "narrator_gender" => "male"
        })

      assert cast["characters"] == ["爸爸", "老师"]
      assert cast["genders"] == %{"爸爸" => "male", "老师" => "female", "narrator" => "male"}
      assert Cast.gender(cast, "爸爸") == "male"
      assert Cast.gender(cast, "老师") == "female"
      assert Cast.gender(cast, "narrator") == "male"

      assert Cast.character_entries(cast) == [
               %{"name" => "爸爸", "gender" => "male"},
               %{"name" => "老师", "gender" => "female"}
             ]
    end

    test "infers fixed-gender roles for legacy casts and reports neutral roles as unknown" do
      cast = %{"characters" => ["妈妈", "爸爸", "老师"], "voices" => %{}}

      assert Cast.gender(cast, "妈妈") == "female"
      assert Cast.gender(cast, "爸爸") == "male"
      assert Cast.gender(cast, "老师") == nil
      assert Cast.gender_for_role("爷爷") == "male"
      assert Cast.gender_for_role("奶奶") == "female"
      assert Cast.gender_for_role("医生") == nil
    end

    test "assigns matching-gender voices to gendered characters and narrator" do
      cast = %{
        "characters" => [
          %{"name" => "爸爸", "gender" => "male"},
          %{"name" => "妈妈", "gender" => "female"},
          %{"name" => "老师", "gender" => "male"}
        ],
        "narrator_gender" => "female",
        "voices" => %{}
      }

      assigned = Cast.assign_voices(cast)
      voices = assigned["voices"]

      assert Speech.voice_gender(voices["爸爸"]) == :male
      assert Speech.voice_gender(voices["老师"]) == :male
      assert Speech.voice_gender(voices["妈妈"]) == :female
      assert Speech.voice_gender(voices["narrator"]) == :female
      assert length(Enum.uniq(Map.values(voices))) == 4
    end

    test "replaces a legacy wrong-gender voice with a matching-gender voice" do
      cast = %{
        "characters" => ["妈妈", "爸爸"],
        "voices" => %{
          "narrator" => "zh-CN-XiaoxiaoNeural",
          "妈妈" => "zh-CN-YunjianNeural",
          "爸爸" => "zh-CN-YunxiNeural"
        }
      }

      assigned = Cast.assign_voices(cast)
      voices = assigned["voices"]

      assert voices["narrator"] == "zh-CN-XiaoxiaoNeural"
      assert voices["爸爸"] == "zh-CN-YunxiNeural"
      assert Speech.voice_gender(voices["妈妈"]) == :female
      refute voices["妈妈"] == "zh-CN-YunjianNeural"
    end
  end
end
