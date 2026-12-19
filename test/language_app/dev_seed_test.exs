defmodule LanguageApp.DevSeedTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.{Accounts, DevSeed, Library, Settings, Terms, Vocabulary}

  @words [
    {"谢谢", "xièxie"},
    {"我们", "wǒmen"},
    {"今天", "jīntiān"},
    {"学校", "xuéxiào"},
    {"朋友", "péngyou"},
    {"老师", "lǎoshī"}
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

    story_with_content_fixture(%{title_zh: "Dev Seed One", hsk_level: 1})
    story_with_content_fixture(%{title_zh: "Dev Seed Two", hsk_level: 2})

    %{entries: entries}
  end

  describe "seed!/1" do
    test "creates a fresh account and a populated active account", %{entries: entries} do
      report = DevSeed.seed!(ensure_content: false)

      assert Enum.map(report.accounts, & &1.username) == ["learner", "learner_active"]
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

    test "preserves an existing account's password and reports it as unchanged" do
      {:ok, existing} =
        Accounts.register_user(%{username: "learner", password: "my-own-password"})

      report = DevSeed.seed!(ensure_content: false)
      learner = Enum.find(report.accounts, &(&1.username == "learner"))
      active = Enum.find(report.accounts, &(&1.username == "learner_active"))

      assert learner.status == :existing
      assert learner.password == :unchanged
      assert active.status == :created
      assert active.password == DevSeed.default_password()

      assert {:ok, authenticated} = Accounts.authenticate_user("learner", "my-own-password")
      assert authenticated.id == existing.id
      assert :error = Accounts.authenticate_user("learner", DevSeed.default_password())
    end

    test "is idempotent and preserves existing accounts, settings, and progress", %{
      entries: entries
    } do
      first = DevSeed.seed!(ensure_content: false)
      assert Enum.all?(first.accounts, &(&1.status == :created))

      {:ok, fresh} = Accounts.authenticate_user("learner", DevSeed.default_password())
      {:ok, active} = Accounts.authenticate_user("learner_active", DevSeed.default_password())

      {:ok, _} = Settings.update_user_settings(fresh.id, %{theme: "light"})
      {:ok, _} = Vocabulary.mark_word(fresh.id, entries["谢谢"].id, "known")

      second = DevSeed.seed!(ensure_content: false)
      assert Enum.all?(second.accounts, &(&1.status == :existing))
      assert Enum.all?(second.accounts, &(&1.password == :unchanged))

      assert Settings.get_user_settings(fresh.id).theme == "light"
      assert length(Vocabulary.list_saved_words(fresh.id)) == 1
      assert length(Vocabulary.list_saved_words(active.id, status: :all)) == 6
      assert length(Library.list_user_story_progress(active.id)) == 2

      assert {:ok, _} = Accounts.authenticate_user("learner", DevSeed.default_password())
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
      assert output =~ "words seeded: 6"
    end

    test "prints password unchanged for existing accounts" do
      DevSeed.seed!(ensure_content: false)

      output =
        capture_io(fn ->
          Mix.Tasks.Dev.Seed.run(["--no-content"])
        end)

      assert output =~ "learner (password unchanged) [existing]"
      assert output =~ "learner_active (password unchanged) [existing]"
      refute output =~ "password1234"
    end
  end
end
