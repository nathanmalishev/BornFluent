defmodule LanguageApp.DevSeedTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureIO

  alias LanguageApp.{Accounts, CustomStories, DevSeed, Library, Settings, Terms, Vocabulary}
  alias LanguageApp.Library.{Story, UserStoryProgress}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Storage.Local

  @words [
    {"谢谢", "xièxie"},
    {"我们", "wǒmen"},
    {"今天", "jīntiān"},
    {"学校", "xuéxiào"},
    {"朋友", "péngyou"},
    {"老师", "lǎoshī"},
    {"你", "nǐ"},
    {"好", "hǎo"}
  ]

  setup do
    entries =
      Map.new(@words, fn {simplified, pinyin} ->
        entry =
          dictionary_entry_fixture(%{
            simplified: simplified,
            pinyin: pinyin,
            definitions: ["definition of #{simplified}"],
            hsk_level: 1
          })

        {simplified, entry}
      end)

    story1 =
      story_with_content_fixture(%{
        title_zh: "Dev Seed One",
        hsk_level: 1,
        cover_image_url: "seed/covers/authored-hsk1-01.svg"
      })

    story2 =
      story_with_content_fixture(%{
        title_zh: "Dev Seed Two",
        hsk_level: 2,
        cover_image_url: "seed/covers/authored-hsk1-02.svg"
      })

    %{entries: entries, story1: story1, story2: story2}
  end

  describe "seed!/1" do
    test "creates a fresh account and a populated active account", %{entries: entries} do
      report = DevSeed.seed!(ensure_content: false)

      assert Enum.map(report.accounts, & &1.username) ==
               ["learner", "learner_active", "demo", "demo_writer"]

      assert DevSeed.usernames() == ["learner", "learner_active", "demo", "demo_writer"]
      assert Enum.all?(report.accounts, &(&1.status == :created))
      assert Enum.all?(report.accounts, &(&1.password == DevSeed.default_password()))

      assert {:ok, fresh} = Accounts.authenticate_user("learner", DevSeed.default_password())
      assert :error = Accounts.authenticate_user("learner", "wrong-password")
      assert Vocabulary.list_saved_words(fresh.id) == []
      assert Library.list_user_story_progress(fresh.id) == []
      refute Terms.user_accepted?(fresh)

      assert {:ok, active} =
               Accounts.authenticate_user("learner_active", DevSeed.default_password())

      assert Terms.user_accepted?(active)

      settings = Settings.get_user_settings(active.id)
      assert settings.theme == "warm"
      assert settings.pinyin_mode == "full"
      assert settings.show_english == true
      assert settings.flashcard_mode == "both"

      saved = Vocabulary.list_saved_words(active.id, status: :all)
      assert length(saved) == 6

      statuses = Map.new(saved, &{&1.dictionary_entry.simplified, &1.status})

      assert statuses == %{
               "谢谢" => "known",
               "我们" => "learning",
               "今天" => "needs_practice",
               "学校" => "known",
               "朋友" => "learning",
               "老师" => "saved"
             }

      # Due words are immediately reviewable; the reviewed word is scheduled.
      assert Vocabulary.count_due_words(active.id) >= 2
      reviewed = Vocabulary.get_user_progress(active.id, entries["朋友"].id)
      assert reviewed.reps == 1
      assert DateTime.compare(reviewed.due_at, DateTime.utc_now()) == :gt

      progress = Library.list_user_story_progress(active.id)
      assert length(progress) == 2
      assert Enum.any?(progress, &(&1.completed_at != nil and &1.percent_complete == 100.0))
      assert Enum.any?(progress, &(&1.completed_at == nil and &1.percent_complete == 35.0))
    end

    test "seeds the mobile demo account state with default settings and manifest story progress",
         %{
           entries: entries,
           story1: story1,
           story2: story2
         } do
      report = DevSeed.seed!(ensure_content: false)
      demo_account = Enum.find(report.accounts, &(&1.username == "demo"))
      assert demo_account.words_seeded == 6
      assert demo_account.stories_scheduled == 2
      assert demo_account.settings_seeded == false

      assert {:ok, demo} = Accounts.authenticate_user("demo", DevSeed.default_password())
      assert Terms.user_accepted?(demo)
      assert demo.credits == 150

      # Default settings without writing a settings row.
      settings = Settings.get_user_settings(demo.id)
      assert settings.theme == "light"
      assert settings.pinyin_mode == "smart"
      assert settings.show_english == false

      assert Repo.aggregate(from(s in UserSettings, where: s.user_id == ^demo.id), :count, :id) ==
               0

      saved = Vocabulary.list_saved_words(demo.id, status: :all)
      assert length(saved) == 6
      by_word = Map.new(saved, &{&1.dictionary_entry.simplified, &1})

      assert by_word["谢谢"].status == "known" and by_word["谢谢"].due_at == nil
      assert by_word["学校"].status == "known" and by_word["学校"].due_at == nil
      assert by_word["老师"].status == "saved" and by_word["老师"].due_at == nil

      now = DateTime.utc_now()

      assert by_word["我们"].status == "learning"
      assert DateTime.compare(by_word["我们"].due_at, now) == :lt

      assert by_word["今天"].status == "needs_practice"
      assert DateTime.compare(by_word["今天"].due_at, now) == :lt

      reviewed = by_word["朋友"]
      assert reviewed.status == "learning"
      assert reviewed.reps == 1
      assert reviewed.ease_factor == 2.5
      assert reviewed.interval_days == 1.0
      assert DateTime.compare(reviewed.due_at, now) == :gt
      assert reviewed.last_reviewed_at != nil

      progress = Library.list_user_story_progress(demo.id)
      assert length(progress) == 2

      row1 = Enum.find(progress, &(&1.story_id == story1.id))
      row2 = Enum.find(progress, &(&1.story_id == story2.id))
      assert row1 != nil and row2 != nil

      assert row1.percent_complete == 35.0
      assert row1.completed_at == nil
      assert row1.chapter_id == story1.chapters |> hd() |> Map.fetch!(:id)

      assert row1.sentence_id ==
               story1.chapters |> hd() |> Map.fetch!(:sentences) |> hd() |> Map.fetch!(:id)

      assert DateTime.diff(now, row1.last_read_at) in 7_000..7_400

      assert row2.percent_complete == 100.0
      assert row2.completed_at != nil
      assert DateTime.diff(now, row2.completed_at) in 86_000..86_800
      assert row2.last_read_at != nil
      assert row2.chapter_id == story2.chapters |> List.last() |> Map.fetch!(:id)

      _ = entries
    end

    test "seeds a published community story owned by demo_writer with a complete tree and linked request" do
      report = DevSeed.seed!(ensure_content: false)
      assert report.community_story_seeded == :created

      assert {:ok, writer} =
               Accounts.authenticate_user("demo_writer", DevSeed.default_password())

      assert Terms.user_accepted?(writer)
      assert writer.credits == 60

      entries = CustomStories.list_community_stories()
      assert [entry] = Enum.filter(entries, &(&1.author_username == "demo_writer"))

      story = entry.story
      assert story.source == "custom"
      assert story.status == "published"
      assert story.author_id == writer.id
      assert story.title_zh == "你好！"
      assert story.title_en == "Hello!"
      assert entry.word_list == ["你", "好"]
      assert entry.upvotes_count == 0

      full = Library.get_story_with_content(story.id)
      assert [chapter] = full.chapters
      assert chapter.audio_url == "seed/audio/authored-hsk1-01/chapter-1.mp3"
      assert [sentence] = chapter.sentences
      assert sentence.zh_text == "你好！"
      assert sentence.pinyin == "Nǐ hǎo!"
      assert sentence.en_text == "Hello!"
      assert sentence.speaker == "思齐"
      assert sentence.audio_url == "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"

      assert sentence.english_audio_url ==
               "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3"

      assert [token1, token2] = sentence.tokens
      assert token1.surface == "你" and token1.dictionary_entry_id != nil
      assert token2.surface == "好" and token2.dictionary_entry_id != nil
      assert token1.char_start == 0 and token1.char_end == 1
      assert token2.char_start == 1 and token2.char_end == 2
      assert token1.start_ms == 50 and token1.end_ms == 450
      assert token2.start_ms == 450 and token2.end_ms == 850
      assert ContentIds.db_entry_to_mobile_dict_id(token1.dictionary_entry_id) == 271
      assert ContentIds.db_entry_to_mobile_dict_id(token2.dictionary_entry_id) == 138

      manifest = LanguageApp.Content.SeedManifest.load!(ContentIds.manifest_path())
      manifest_story = hd(manifest["stories"])
      manifest_chapter = hd(manifest_story["chapters"])
      manifest_sentence = hd(manifest_chapter["sentences"])

      assert story.title_zh == manifest_story["title_zh"]
      assert story.cover_image_url == manifest_story["cover_image_url"]
      assert chapter.audio_url == manifest_chapter["audio_url"]
      assert sentence.zh_text == manifest_sentence["zh_text"]
      assert sentence.en_text == manifest_sentence["en_text"]
      assert sentence.audio_url == manifest_sentence["audio_url"]
      assert sentence.english_audio_url == manifest_sentence["english_audio_url"]

      assert Enum.map(sentence.tokens, fn token ->
               {
                 token.position,
                 token.surface,
                 token.pinyin,
                 token.char_start,
                 token.char_end,
                 token.start_ms,
                 token.end_ms
               }
             end) ==
               Enum.map(manifest_sentence["tokens"], fn token ->
                 {
                   token["position"],
                   token["surface"],
                   token["pinyin"],
                   token["char_start"],
                   token["char_end"],
                   token["start_ms"],
                   token["end_ms"]
                 }
               end)

      # All media keys point at committed seed files.
      for key <- [
            story.cover_image_url,
            chapter.audio_url,
            sentence.audio_url,
            sentence.english_audio_url
          ] do
        assert File.regular?(Local.path_for(key)), "expected media file for #{key}"
      end

      request = CustomStories.get_request_by_story_id(story.id)
      assert request != nil
      assert request.status == "published"
      assert request.story_id == story.id
      assert request.user_id == writer.id
      assert request.word_list == ["你", "好"]

      # Seeding does not touch demo credits.
      demo = Accounts.get_user_by_username("demo")
      assert demo.credits == 150
    end

    test "preserves an existing account's password and reports it as unchanged" do
      {:ok, existing} =
        Accounts.register_user(%{username: "learner", password: "my-own-password"})

      report = DevSeed.seed!(ensure_content: false)
      learner = Enum.find(report.accounts, &(&1.username == "learner"))
      active = Enum.find(report.accounts, &(&1.username == "learner_active"))
      demo = Enum.find(report.accounts, &(&1.username == "demo"))
      writer = Enum.find(report.accounts, &(&1.username == "demo_writer"))

      assert learner.status == :existing
      assert learner.password == :unchanged
      assert active.status == :created
      assert active.password == DevSeed.default_password()
      assert demo.status == :created
      assert demo.password == DevSeed.default_password()
      assert writer.status == :created
      assert writer.password == DevSeed.default_password()

      assert {:ok, authenticated} = Accounts.authenticate_user("learner", "my-own-password")
      assert authenticated.id == existing.id
      assert :error = Accounts.authenticate_user("learner", DevSeed.default_password())
    end

    test "is idempotent and preserves existing accounts, settings, and progress", %{
      entries: entries,
      story1: story1,
      story2: story2
    } do
      first = DevSeed.seed!(ensure_content: false)
      assert Enum.all?(first.accounts, &(&1.status == :created))
      assert first.community_story_seeded == :created

      {:ok, fresh} = Accounts.authenticate_user("learner", DevSeed.default_password())
      {:ok, active} = Accounts.authenticate_user("learner_active", DevSeed.default_password())
      {:ok, demo} = Accounts.authenticate_user("demo", DevSeed.default_password())

      {:ok, _} = Settings.update_user_settings(fresh.id, %{theme: "light"})
      {:ok, _} = Vocabulary.mark_word(fresh.id, entries["谢谢"].id, "known")

      second = DevSeed.seed!(ensure_content: false)
      assert Enum.all?(second.accounts, &(&1.status == :existing))
      assert Enum.all?(second.accounts, &(&1.password == :unchanged))
      assert second.community_story_seeded == :present

      assert Settings.get_user_settings(fresh.id).theme == "light"
      assert length(Vocabulary.list_saved_words(fresh.id)) == 1
      assert length(Vocabulary.list_saved_words(active.id, status: :all)) == 6
      assert length(Library.list_user_story_progress(active.id)) == 2

      assert length(Vocabulary.list_saved_words(demo.id, status: :all)) == 6
      assert length(Library.list_user_story_progress(demo.id)) == 2

      assert Repo.aggregate(from(s in UserSettings, where: s.user_id == ^demo.id), :count, :id) ==
               0

      assert Accounts.get_user(demo.id).credits == 150

      writer = Accounts.get_user_by_username("demo_writer")
      assert writer.credits == 60

      assert Repo.aggregate(
               from(s in Story, where: s.source == "custom" and s.title_zh == "你好！"),
               :count,
               :id
             ) == 1

      assert Repo.aggregate(
               from(r in LanguageApp.CustomStories.Request, where: r.user_id == ^writer.id),
               :count,
               :id
             ) == 1

      assert Repo.aggregate(
               from(p in UserStoryProgress,
                 where: p.user_id == ^demo.id and p.story_id in [^story1.id, ^story2.id]
               ),
               :count,
               :id
             ) == 2

      assert {:ok, _} = Accounts.authenticate_user("learner", DevSeed.default_password())
    end

    test "rolls back the community request, story, and credit debit on injected failure so retry succeeds" do
      assert_raise RuntimeError, ~r/boom/, fn ->
        DevSeed.seed!(
          ensure_content: false,
          community_hook: fn
            :before_publish -> raise "boom"
            _step -> :ok
          end
        )
      end

      writer = Accounts.get_user_by_username("demo_writer")
      assert writer.credits == 150

      assert Repo.aggregate(
               from(r in LanguageApp.CustomStories.Request, where: r.user_id == ^writer.id),
               :count,
               :id
             ) == 0

      refute Repo.get_by(Story, source: "custom", author_id: writer.id)

      retry = DevSeed.seed!(ensure_content: false)
      assert retry.community_story_seeded == :created

      writer = Accounts.get_user_by_username("demo_writer")
      assert writer.credits == 60

      assert Repo.aggregate(
               from(r in LanguageApp.CustomStories.Request, where: r.user_id == ^writer.id),
               :count,
               :id
             ) == 1

      assert Repo.get_by(Story, source: "custom", author_id: writer.id)
    end

    test "recognizes the legacy 谢谢老师 community seed on rerun without charging again" do
      first = DevSeed.seed!(ensure_content: false)
      assert first.community_story_seeded == :created

      writer = Accounts.get_user_by_username("demo_writer")

      Repo.update_all(
        from(s in Story, where: s.source == "custom" and s.author_id == ^writer.id),
        set: [title_zh: "谢谢老师"]
      )

      rerun = DevSeed.seed!(ensure_content: false)
      assert rerun.community_story_seeded == :present

      assert Accounts.get_user(writer.id).credits == 60

      assert Repo.aggregate(
               from(r in LanguageApp.CustomStories.Request, where: r.user_id == ^writer.id),
               :count,
               :id
             ) == 1

      assert Repo.aggregate(
               from(s in Story, where: s.source == "custom" and s.author_id == ^writer.id),
               :count,
               :id
             ) == 1
    end

    test "reports skipped_missing_content when the community story words are missing" do
      Repo.delete_all(
        from d in LanguageApp.Vocabulary.DictionaryEntry,
          where: d.simplified in ["你", "好"]
      )

      report = DevSeed.seed!(ensure_content: false)
      assert report.community_story_seeded == :skipped_missing_content

      writer = Accounts.get_user_by_username("demo_writer")
      refute Repo.get_by(Story, source: "custom", author_id: writer.id)
      assert writer.credits == 150

      output =
        capture_io(fn ->
          Mix.Tasks.Dev.Seed.run(["--no-content"])
        end)

      assert output =~ "community story skipped (missing content)"
    end

    test "refuses to seed in production" do
      original = Mix.env()
      on_exit(fn -> Mix.env(original) end)
      Mix.env(:prod)

      assert_raise RuntimeError, ~r/refuses to run in production/, fn ->
        DevSeed.seed!(ensure_content: false)
      end
    end
  end

  describe "mix dev.seed" do
    test "prints the seeded accounts and supports --no-content" do
      output =
        capture_io(fn ->
          Mix.Tasks.Dev.Seed.run(["--no-content"])
        end)

      assert output =~ "learner / password1234 [created]"
      assert output =~ "learner_active / password1234 [created]"
      assert output =~ "demo / password1234 [created]"
      assert output =~ "demo_writer / password1234 [created]"
      assert output =~ "words seeded: 6"
      assert output =~ "stories scheduled: 2"
      assert output =~ "community story seeded"
    end

    test "prints password unchanged for existing accounts" do
      DevSeed.seed!(ensure_content: false)

      output =
        capture_io(fn ->
          Mix.Tasks.Dev.Seed.run(["--no-content"])
        end)

      assert output =~ "learner (password unchanged) [existing]"
      assert output =~ "learner_active (password unchanged) [existing]"
      assert output =~ "demo (password unchanged) [existing]"
      assert output =~ "demo_writer (password unchanged) [existing]"
      assert output =~ "community story present"
      refute output =~ "password1234"
    end
  end
end
