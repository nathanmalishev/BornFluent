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

  test "CarAudio resumes englishAudio only when it owns the active English clip" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "englishClipOwnsPlayback(sentenceId) {"
    assert script =~ ~s|this.englishPlaybackType === "clip"|
    assert script =~ "this.englishPlaybackSentenceId === sentenceId"
    assert script =~ "this.englishClipOwnsPlayback(this.shadowStageSentenceId)"
    assert script =~ ~s|this.englishPlaybackType = "clip";|
    assert script =~ ~s|this.englishPlaybackType = "speech";|
  end

  test "CarAudio keeps the media session playing during the repeat stage" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert [_full, playback_block] =
             Regex.run(~r/mediaShouldBePlaying\(\) \{(.*?)mediaShouldBePlaying\(\)/s, script)

    assert playback_block =~ ~s|this.shadowStage === "repeat"|
  end

  test "CarAudio recovers rejected playback during replay and repeat stages" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "isRecoverablePlaybackStage() {"
    assert script =~ ~s|this.shadowStage === "replay"|
    assert script =~ ~s|this.shadowStage === "repeat"|

    assert [_full, rejected_block] =
             Regex.run(~r/handlePlayRejected\(\) \{(.*?)const attempt/s, script)

    assert rejected_block =~ "!this.isRecoverablePlaybackStage()"
    assert script =~ "if (this.shadowPaused || !this.isRecoverablePlaybackStage()) return;"
  end

  test "CarAudio preloads upcoming audio and recovers from flaky connections" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "updatePreloads()"
    assert script =~ "data-car-preload-audio-url"
    assert script =~ "dataset.carPreloadAudioUrl"
    assert script =~ "this.sentences[currentIndex + offset]"
    assert script =~ "scheduleAudioReload"
    assert script =~ "reloadAudioSource()"
    assert script =~ "scheduleStallRecovery()"
    assert script =~ "handleAudioError()"
    assert script =~ "this.audio.error"
    assert script =~ "reconnected()"
    assert script =~ "this.clearPreloads();"
  end

  test "CarAudio starts the extra repeat replay when Shadow mode is turned off mid-pause" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "const resumeRepeatReplay ="
    assert script =~ ~s|reason === "repeat_replay" &&|
    assert script =~ "if (resumeRepeatReplay && boundary) this.startRepeatReplay(boundary);"
  end

  test "CarAudio applies the repeat pause when an active repeat replay reaches ended early" do
    content = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.CarAudio">(.*?)<\/script>/s,
               content
             )

    assert [_full, pending_block] =
             Regex.run(~r/pendingTerminalBoundary\(\) \{(.*?)endChapter\(\)/s, script)

    assert pending_block =~ ~s|if (this.shadowStage === "repeat") {|
    assert pending_block =~ "activeRepeat"
    assert pending_block =~ "this.shadowStageSentenceId"
  end

  test "ListeningSentenceAudio autoplays, replays, honors clip offsets, falls back to speech, and cleans up" do
    content = File.read!("lib/language_app_web/live/listening_game_live.ex")

    assert [_full, script] =
             Regex.run(
               ~r/<script :type=\{Phoenix\.LiveView\.ColocatedHook\} name="\.ListeningSentenceAudio">(.*?)<\/script>/s,
               content
             )

    assert script =~ "this.el.dataset.audioUrl"
    assert script =~ "this.el.dataset.audioText"
    assert script =~ "this.el.dataset.audioStartMs"
    assert script =~ "this.el.dataset.audioEndMs"
    assert script =~ "this.el.dataset.audioLang"
    refute script =~ ~s(utterance.lang = "zh-CN")
    assert content =~ ~s|data-audio-lang={@language.locale()}|
    assert script =~ ~s|this.el.querySelector("#listen-audio")|
    assert script =~ ~s|target.closest("#listen-replay")|
    assert script =~ "if (questionId && !answered) this.playAudio();"
    assert script =~ "if (this.lastAnswered === true && !answered) {"
    assert script =~ "this.audio.currentTime = startMs / 1000;"
    assert script =~ "this.audio.currentTime * 1000 >= endMs"
    assert script =~ "this.speak(text);"
    assert script =~ "destroyed() {"
    assert script =~ "this.stopAudio();"
    assert script =~ "this.stopSpeech();"
  end
end
