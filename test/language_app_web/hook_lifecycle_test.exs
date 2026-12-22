defmodule LanguageAppWeb.HookLifecycleTest do
  use ExUnit.Case, async: true

  @lifecycle ~w(mounted updated beforeUpdate destroyed disconnected reconnected)

  test "JS hooks do not overwrite LiveView lifecycle methods with instance flags" do
    pattern = ~r/this\.(#{Enum.join(@lifecycle, "|")})\s*=/

    files =
      Path.wildcard("assets/js/**/*.js") ++
        Path.wildcard("lib/**/*.ex") ++
        Path.wildcard("lib/**/*.heex")

    offenders =
      for path <- files,
          content = File.read!(path),
          Regex.scan(pattern, content, return: :index) != [] do
        path
      end

    assert offenders == [],
           "Hook instance flags must not use LiveView lifecycle method names " <>
             "(use e.g. this.isDestroyed instead): #{Enum.join(offenders, ", ")}"
  end

  test "CarAudio stays in its own playback session and does not seek Chinese audio during English" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "this.lastWrittenCheckpointSavedAt = checkpoint.saved_at;"
    assert script =~ "if (savedAt === this.lastWrittenCheckpointSavedAt) return;"
    assert script =~ "if (this.audio && !this.audio.paused) return;"
    assert script =~ "if (this.shadowPaused || this.shadowStage !== null) return;"
    assert script =~ "if (this.audio.paused) this.tryPlay();"

    english_block =
      case Regex.run(
             ~r/startEnglishTranslation\(sentence\) \{(.*?)const done = \(ok\) => \{/s,
             script
           ) do
        [_, block] -> block
        _ -> flunk("expected CarAudio startEnglishTranslation block")
      end

    refute english_block =~ "currentTime"
  end

  test "CarAudio keeps the media session playing through pauses and recovers external pauses" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "mediaShouldBePlaying()"
    assert script =~ "if (this.shadowPaused) return true;"
    assert script =~ "this.mediaSession.playbackState = this.mediaShouldBePlaying()"
    assert script =~ "handleUnexpectedPause()"
    assert script =~ "scheduleResumeAttempt(300)"
    assert script =~ "ignorePauseUntil"
    assert script =~ "this.shadowStage === null && this.audio && this.audio.paused"
  end

  test "CarAudio wires Shadow mode and repeat pause timers" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "repeatPauseSeconds()"
    assert script =~ ~s|startShadowPause(sentence, pausePoint, "shadow_next")|
    assert script =~ "repeat_next"
    assert script =~ "this.shadowPauseReason = reason;"
  end

  test "ReaderAudio pauses for the configured repeat delay before replaying" do
    content = File.read!("lib/language_app_web/components/reader_components.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.ReaderAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "repeatPauseSeconds()"
    assert script =~ ~s|startShadowPause(point, "repeat")|
    assert script =~ ~s|shadowPausedAction === "repeat"|
  end

  test "CarAudio applies the Shadow mode pause after the Chinese replay in English mode" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    replay_block =
      case Regex.run(
             ~r/if \(stage === "replay"\) \{(.*?)if \(this\.handledPointIds\.has/s,
             script
           ) do
        [_, block] -> block
        _ -> flunk("expected CarAudio replay completion block")
      end

    assert replay_block =~ "shadowMode"
    assert replay_block =~ ~s|startShadowPause(sentence, pausePoint, "shadow_next")|
  end

  test "CarAudio Repeat sentence adds an extra Chinese replay in English mode" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    replay_block =
      case Regex.run(
             ~r/if \(stage === "replay"\) \{(.*?)if \(this\.handledPointIds\.has/s,
             script
           ) do
        [_, block] -> block
        _ -> flunk("expected CarAudio replay completion block")
      end

    assert replay_block =~ "repeatSentence && !this.repeatedIds.has(sentence.id)"
    assert replay_block =~ "this.startRepeatReplay(sentence)"
    assert replay_block =~ ~s|startShadowPause(sentence, pausePoint, "repeat_replay")|

    assert script =~ "startRepeatReplay(sentence) {"
    assert script =~ ~s|this.shadowStage = "repeat";|
    assert script =~ ~s|if (stage === "repeat") {|
    assert script =~ ~s|if (reason === "repeat_replay") {|
  end

  test "CarAudio English mode does not repeat the English clip when repeat sentence is enabled" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    refute script =~ "this.startEnglishTranslation(sentence, true)"

    english_done =
      case Regex.run(
             ~r/const done = \(ok\) => \{(.*?)this\.startChineseReplay\(sentence\);/s,
             script
           ) do
        [_, block] -> block
        _ -> flunk("expected CarAudio English completion handler")
      end

    refute english_done =~ "repeatSentence"
    refute english_done =~ "startEnglishTranslation"
  end
end
