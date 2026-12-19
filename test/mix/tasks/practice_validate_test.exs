defmodule Mix.Tasks.PracticeValidateTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Practice.Assessment.Fake

  test "runs manifest entries through normalization/policy and writes JSON + markdown report" do
    tmp =
      Path.join(System.tmp_dir!(), "practice-validate-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    audio = Path.join(tmp, "sentence.mp3")
    File.write!(audio, "fake-mp3-bytes")

    error_audio = Path.join(tmp, "error.wav")
    File.write!(error_audio, "RIFFfake")

    manifest_path = Path.join(tmp, "manifest.json")
    markdown_path = Path.join(tmp, "report.md")
    json_path = Path.join(tmp, "results.json")

    manifest = %{
      "entries" => [
        %{
          "id" => "sentence_nihao",
          "kind" => "sentence",
          "text" => "你好，世界！",
          "pinyin" => "nǐ hǎo, shì jiè!",
          "task" => "connected_speech",
          "audio_path" => audio,
          "tags" => ["correct_audio", "sandhi"],
          "tokens" => [
            %{"surface" => "你好", "pinyin" => "nǐ hǎo", "char_start" => 0, "char_end" => 2},
            %{"surface" => "世界", "pinyin" => "shì jiè", "char_start" => 3, "char_end" => 5}
          ]
        },
        %{
          "id" => "provider_402",
          "kind" => "word",
          "text" => "你好",
          "task" => "isolated_word",
          "audio_path" => error_audio,
          "tags" => ["expected_error"]
        }
      ]
    }

    File.write!(manifest_path, Jason.encode!(manifest))

    assess_fun = fn _audio, text, _opts ->
      if text == "你好，世界！" do
        {:ok, Fake.fixture(:sentence_nihao)}
      else
        {:error,
         {:toneperfect, :insufficient_credits,
          %{status: 402, code: "insufficient_credits", message: "Insufficient credits"}}}
      end
    end

    output =
      capture_io(fn ->
        Mix.Tasks.Practice.Validate.run(
          [
            "--manifest",
            manifest_path,
            "--out",
            markdown_path,
            "--json-out",
            json_path
          ],
          assess_fun: assess_fun,
          adapter_opts: [api_key: "tp_test_unit_key", base_url: "https://api.toneperfect.test"]
        )
      end)

    assert output =~ "validating 1/2"
    assert output =~ "validating 2/2"

    assert File.exists?(markdown_path)
    markdown = File.read!(markdown_path)
    assert markdown =~ "# Pitch Trainer — Live TonePerfect Validation Report"
    assert markdown =~ "Key type: **test**"
    assert markdown =~ "### sentence_nihao"
    assert markdown =~ "### provider_402"
    assert markdown =~ "accepted_variant"
    assert markdown =~ "Third-tone sandhi"
    refute markdown =~ "tp_test_unit_key"

    assert File.exists?(json_path)
    json = File.read!(json_path) |> Jason.decode!()

    summary = json["summary"]
    assert summary["entries"] == 2
    assert summary["ok"] == 1
    assert summary["errors"] == 1
    assert summary["credits"] == 1
    assert summary["correct_audio"]["count"] == 1
    assert summary["correct_audio"]["false_alarms"] == 0
    assert summary["model_versions"] == ["fake-2026-01"]

    [ok_entry, error_entry] = json["entries"]
    assert ok_entry["id"] == "sentence_nihao"
    assert ok_entry["ok"] == true
    assert ok_entry["result"]["assessable?"] == true
    assert ok_entry["flags"]["correct_audio_false_alarm?"] == false
    assert ok_entry["alignment"]["count_aligned?"] == true
    assert ok_entry["alignment"]["token_alignment"]["ok?"] == true
    assert ok_entry["alignment"]["token_alignment"]["mapped_characters"] == 4
    assert ok_entry["polarity"] == nil
    assert Enum.any?(ok_entry["policy"]["outcomes"], &(&1 == "accepted_variant"))

    assert error_entry["id"] == "provider_402"
    assert error_entry["ok"] == false
    assert error_entry["error"]["reason"] == ":insufficient_credits"
    assert error_entry["error"]["status"] == 402
    assert error_entry["error"]["code"] == "insufficient_credits"
    refute inspect(error_entry) =~ "tp_test_unit_key"
    refute inspect(error_entry) =~ "Insufficient credits"
  end

  test "flags correct-audio false alarm and wrong-tone control detection with tag/limit filters" do
    tmp =
      Path.join(System.tmp_dir!(), "practice-validate-tags-#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    audio = Path.join(tmp, "clip.webm")
    File.write!(audio, "webm-bytes")
    manifest_path = Path.join(tmp, "manifest.json")
    out_path = Path.join(tmp, "report.md")
    json_path = Path.join(tmp, "results.json")

    manifest = %{
      "entries" => [
        %{
          "id" => "correct_but_reviewed",
          "kind" => "word",
          "text" => "你好",
          "audio_path" => audio,
          "tags" => ["correct_audio"]
        },
        %{
          "id" => "wrong_tone_clip",
          "kind" => "word",
          "text" => "你好",
          "audio_path" => audio,
          "tags" => ["wrong_tone_control"]
        },
        %{
          "id" => "tagged_out",
          "kind" => "word",
          "text" => "不是",
          "audio_path" => audio,
          "tags" => ["other"]
        }
      ]
    }

    File.write!(manifest_path, Jason.encode!(manifest))

    assess_fun = fn _audio, _text, _opts ->
      base = Fake.fixture(:nihao)

      reviewed =
        base
        |> put_in([:syllables, Access.at(0), :tone, :heard], 1)
        |> put_in([:syllables, Access.at(0), :tone, :decision], "review")
        |> put_in([:syllables, Access.at(0), :tone, :score], 45)
        |> put_in([:syllables, Access.at(0), :decision], "review")

      {:ok, reviewed}
    end

    capture_io(fn ->
      Mix.Tasks.Practice.Validate.run(
        [
          "--manifest",
          manifest_path,
          "--tag",
          "correct_audio",
          "--out",
          out_path,
          "--json-out",
          json_path
        ],
        assess_fun: assess_fun,
        adapter_opts: [api_key: "tp_test_unit_key"]
      )
    end)

    json = File.read!(json_path) |> Jason.decode!()
    assert length(json["entries"]) == 1
    assert hd(json["entries"])["id"] == "correct_but_reviewed"
    assert json["summary"]["correct_audio"]["false_alarms"] == 1
    assert json["summary"]["entries"] == 1

    # Now run wrong_tone_control tag to check wrong-tone control flag.
    capture_io(fn ->
      Mix.Tasks.Practice.Validate.run(
        [
          "--manifest",
          manifest_path,
          "--tag",
          "wrong_tone_control",
          "--limit",
          "1",
          "--out",
          out_path,
          "--json-out",
          json_path
        ],
        assess_fun: assess_fun,
        adapter_opts: [api_key: "tp_test_unit_key"]
      )
    end)

    json = File.read!(json_path) |> Jason.decode!()
    assert [entry] = json["entries"]
    assert entry["id"] == "wrong_tone_clip"
    assert entry["flags"]["wrong_tone_control_flagged?"] == true
    assert entry["flags"]["wrong_tone_control_marked_wrong?"] == true
    assert json["summary"]["wrong_tone_controls"]["flagged_wrong_or_unclear"] == 1
  end
end
