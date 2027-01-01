defmodule Mix.Tasks.ContentPublishTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.{DeepSeek, Speech}
  alias Mix.Tasks.Content.Publish
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.SeedManifest
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library.Story
  alias LanguageApp.Storage

  @verification_pass %{
    "passed" => true,
    "score" => 94,
    "issues" => [],
    "summary" => "Publishable."
  }

  describe "parse_args/1" do
    test "applies defaults" do
      assert Publish.parse_args([]) == %{
               levels: Enum.to_list(1..9),
               add: 1,
               concurrency: 4,
               story_concurrency: 2,
               max_attempts: 4,
               manifest_path: SeedManifest.default_path(),
               skip_deploy: false,
               coverage: false,
               words_per_story: 20
             }
    end

    test "parses all options including --no-deploy and --skip-deploy" do
      assert %{
               levels: [1, 2, 3],
               add: 2,
               concurrency: 5,
               story_concurrency: 3,
               max_attempts: 2,
               manifest_path: "/tmp/stories.json",
               skip_deploy: true
             } =
               Publish.parse_args([
                 "--levels",
                 "1-3",
                 "--add",
                 "2",
                 "--concurrency",
                 "5",
                 "--story-concurrency",
                 "3",
                 "--max-attempts",
                 "2",
                 "--manifest",
                 "/tmp/stories.json",
                 "--no-deploy"
               ])

      assert %{skip_deploy: true} = Publish.parse_args(["--skip-deploy"])
      assert %{skip_deploy: false} = Publish.parse_args(["--deploy"])

      assert %{coverage: true, words_per_story: 12} =
               Publish.parse_args(["--coverage", "--words-per-story", "12"])
    end

    test "parses Spanish CEFR levels and defaults" do
      config = Publish.parse_args(["--language", "es"])
      assert config.levels == [1, 2, 3, 4, 5, 6]
      assert config.manifest_path == SeedManifest.default_path("es")

      config = Publish.parse_args(["--language", "es", "--levels", "A1,B2"])
      assert config.levels == [1, 4]
    end

    test "parses French CEFR levels and defaults" do
      config = Publish.parse_args(["--language", "fr"])
      assert config.levels == [1, 2, 3, 4, 5, 6]
      assert config.manifest_path == SeedManifest.default_path("fr")

      config = Publish.parse_args(["--language", "fr", "--levels", "A1,B2"])
      assert config.levels == [1, 4]

      config = Publish.parse_args(["--language", "fr", "--levels", "C1"])
      assert config.levels == [5]
    end

    test "rejects coverage options without --coverage and for ru/es/fr" do
      assert_raise Mix.Error, ~r/--words-per-story requires --coverage/, fn ->
        Publish.parse_args(["--words-per-story", "12"])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Publish.parse_args(["--language", "ru", "--coverage"])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Publish.parse_args(["--language", "es", "--coverage"])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Publish.parse_args(["--language", "fr", "--coverage"])
      end

      assert_raise Mix.Error, ~r/--words-per-story must be >= 1/, fn ->
        Publish.parse_args(["--coverage", "--words-per-story", "0"])
      end

      assert_raise Mix.Error, ~r/coverage batch of 500 words needs at least 2000 tokens/, fn ->
        Publish.parse_args(["--coverage", "--words-per-story", "500"])
      end
    end

    test "rejects invalid options" do
      assert_raise Mix.Error, ~r/invalid options/, fn ->
        Publish.parse_args(["--bogus"])
      end

      assert_raise Mix.Error, ~r/unexpected arguments/, fn ->
        Publish.parse_args(["extra"])
      end

      assert_raise Mix.Error, ~r/HSK levels/, fn ->
        Publish.parse_args(["--levels", "0-2"])
      end

      assert_raise Mix.Error, ~r/--add must be >= 1/, fn ->
        Publish.parse_args(["--add", "0"])
      end

      assert_raise Mix.Error, ~r/--concurrency must be >= 1/, fn ->
        Publish.parse_args(["--concurrency", "0"])
      end

      assert_raise Mix.Error, ~r/--story-concurrency must be >= 1/, fn ->
        Publish.parse_args(["--story-concurrency", "0"])
      end

      assert_raise Mix.Error, ~r/--max-attempts must be >= 1/, fn ->
        Publish.parse_args(["--max-attempts", "0"])
      end
    end
  end

  describe "deploy_args/0 and deploy!/1" do
    test "builds the expected fly deploy command" do
      assert Publish.deploy_args() == [
               "deploy",
               "--app",
               "bornfluent",
               "--config",
               "fly.toml",
               "--ha=false",
               "--yes"
             ]
    end

    test "runs the injected exec function and handles missing/failing Fly CLI" do
      parent = self()

      output =
        capture_io(fn ->
          assert Publish.deploy!(
                   executable: "/opt/homebrew/bin/fly",
                   exec: fn executable, args ->
                     send(parent, {:exec, executable, args})
                     0
                   end
                 ) == :ok
        end)

      assert_receive {:exec, "/opt/homebrew/bin/fly",
                      [
                        "deploy",
                        "--app",
                        "bornfluent",
                        "--config",
                        "fly.toml",
                        "--ha=false",
                        "--yes"
                      ]}

      assert output =~ "Running: fly deploy --app bornfluent --config fly.toml --ha=false --yes"

      capture_io(fn ->
        assert_raise Mix.Error, ~r/exit status 7/, fn ->
          Publish.deploy!(executable: "fly", exec: fn _executable, _args -> 7 end)
        end

        assert_raise Mix.Error, ~r/fly CLI not found/, fn ->
          Publish.deploy!(executable: nil)
        end
      end)
    end
  end

  describe "run/2 orchestration" do
    test "calls the deployer when stories were generated and deploy is enabled" do
      parent = self()
      result = sample_result(generated: 2)

      output =
        capture_io(fn ->
          assert :ok =
                   Publish.run(
                     ["--manifest", "tmp.json", "--levels", "1-2", "--add", "1"],
                     generator: fn opts ->
                       assert opts[:levels] == [1, 2]
                       assert opts[:add] == 1
                       assert opts[:manifest_path] == "tmp.json"
                       assert opts[:story_concurrency] == 2
                       assert opts[:coverage] == false
                       assert opts[:coverage_batch_size] == 20
                       assert opts[:pipeline_opts] == [tts_concurrency: 4, max_attempts: 4]
                       result
                     end,
                     deployer: fn -> send(parent, :deployed) end,
                     progress: fn _message -> :ok end
                   )
        end)

      assert_receive :deployed
      assert output =~ "Deploying to Fly"
      assert output =~ "generated: 2"
      assert output =~ "deploy:    fly deploy succeeded"
    end

    test "skips deploy when --no-deploy is passed" do
      parent = self()
      result = sample_result(generated: 1)

      output =
        capture_io(fn ->
          assert :ok =
                   Publish.run(
                     ["--no-deploy", "--manifest", "tmp.json"],
                     generator: fn _opts -> result end,
                     deployer: fn -> send(parent, :deployed) end,
                     progress: fn _message -> :ok end
                   )
        end)

      refute_received :deployed
      assert output =~ "Deploy skipped"
      assert output =~ "deploy:    skipped (--no-deploy)"
    end

    test "skips deploy when nothing new was generated" do
      parent = self()

      output =
        capture_io(fn ->
          assert :ok =
                   Publish.run(
                     ["--manifest", "tmp.json"],
                     generator: fn _opts -> sample_result(generated: 0) end,
                     deployer: fn -> send(parent, :deployed) end,
                     progress: fn _message -> :ok end
                   )
        end)

      refute_received :deployed
      assert output =~ "No new stories were generated; skipping deploy."
      assert output =~ "deploy:    skipped (no new stories)"
    end

    test "raises and does not deploy when generation has failures" do
      parent = self()

      output =
        capture_io(fn ->
          error =
            assert_raise Mix.Error, ~r/1 story generation\(s\) failed; skipping deploy/, fn ->
              Publish.run(
                ["--manifest", "tmp.json"],
                generator: fn _opts -> sample_result(generated: 0, failed: 1) end,
                deployer: fn -> send(parent, :deployed) end,
                progress: fn _message -> :ok end
              )
            end

          assert error.message =~ "leaving production unchanged"
        end)

      refute_received :deployed
      assert output =~ "deploy:    skipped (generation failed)"
    end
  end

  describe "mix content.publish --no-deploy end-to-end with fake providers" do
    setup do
      start_supervised!(DeepSeekFake)
      start_supervised!(SpeechFake)
      DeepSeekFake.reset()
      SpeechFake.reset()

      old_deepseek = Application.get_env(:language_app, DeepSeek)
      old_speech = Application.get_env(:language_app, Speech)
      old_storage = Application.get_env(:language_app, Storage)

      Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)
      Application.put_env(:language_app, Speech, adapter: SpeechFake)

      tmp =
        Path.join(
          System.tmp_dir!(),
          "publish_task_#{System.unique_integer([:positive, :monotonic])}"
        )

      File.mkdir_p!(tmp)

      Application.put_env(:language_app, Storage,
        adapter: LanguageApp.Storage.Local,
        local: [root: Path.join(tmp, "uploads"), url_prefix: "/uploads"]
      )

      on_exit(fn ->
        restore_env(DeepSeek, old_deepseek)
        restore_env(Speech, old_speech)
        restore_env(Storage, old_storage)
        File.rm_rf(tmp)
      end)

      ContentFixtures.insert_test_dictionary!()
      %{manifest_path: Path.join(tmp, "stories.json"), tmp: tmp}
    end

    test "generates locally, saves manifest/assets, and skips Fly", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      output =
        capture_io(fn ->
          Mix.Tasks.Content.Publish.run([
            "--levels",
            "1",
            "--add",
            "1",
            "--manifest",
            context.manifest_path,
            "--no-deploy"
          ])
        end)

      assert output =~ "generating hsk1-1"
      assert output =~ "generated: 1"
      assert output =~ "Deploy skipped"
      assert output =~ "deploy:    skipped (--no-deploy)"
      refute output =~ "Running: fly"

      manifest = SeedManifest.load!(context.manifest_path)
      assert [story] = manifest["stories"]
      assert story["slug"] == "hsk1-1"
      assert story["status"] == "published"

      assert Repo.get_by!(Story, title_zh: "在学校的一天", source: "seed").status == "published"

      uploads = Path.join(context.tmp, "uploads")
      assert File.exists?(Path.join(uploads, "seed/covers/hsk1-1.svg"))
      assert File.exists?(Path.join(uploads, "seed/audio/hsk1-1/chapter-1.mp3"))
    end
  end

  defp sample_result(attrs) do
    generated = Keyword.get(attrs, :generated, 0)
    failed = Keyword.get(attrs, :failed, 0)
    skipped = Keyword.get(attrs, :skipped, 0)

    %{
      generated: generated,
      skipped: skipped,
      failed: failed,
      manifest: %{"stories" => [%{"hsk_level" => 1}]},
      manifest_path: "tmp.json"
    }
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)
end
