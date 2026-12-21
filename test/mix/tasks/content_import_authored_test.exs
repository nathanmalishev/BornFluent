defmodule Mix.Tasks.Content.ImportAuthoredTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.Content.ImportAuthored

  describe "parse_args/1" do
    test "parses defaults and options" do
      config = ImportAuthored.parse_args(["--file", "/tmp/stories.md"])

      assert config.file == "/tmp/stories.md"
      assert config.levels == [1, 2, 3]
      assert config.limit == nil
      assert config.concurrency == 4
      assert config.story_concurrency == 2
      assert config.max_attempts == 3
      assert config.skip_deploy == false

      config =
        ImportAuthored.parse_args([
          "--file",
          "/tmp/stories.md",
          "--levels",
          "1",
          "--limit",
          "2",
          "--no-deploy"
        ])

      assert config.levels == [1]
      assert config.limit == 2
      assert config.skip_deploy == true
    end

    test "rejects missing file and invalid options" do
      assert_raise Mix.Error, ~r/--file is required/, fn ->
        ImportAuthored.parse_args([])
      end

      assert_raise Mix.Error, ~r/invalid options/, fn ->
        ImportAuthored.parse_args(["--file", "/tmp/stories.md", "--bogus"])
      end

      assert_raise Mix.Error, ~r/--limit must be >= 0/, fn ->
        ImportAuthored.parse_args(["--file", "/tmp/stories.md", "--limit", "-1"])
      end
    end
  end

  describe "run/2" do
    test "runs the importer, saves locally with --no-deploy, and reports the summary" do
      parent = self()

      importer = fn opts ->
        send(parent, {:importer_opts, opts})

        %{
          manifest: %{"stories" => [%{"hsk_level" => 1}]},
          manifest_path: opts[:manifest_path],
          generated: 1,
          skipped: 0,
          failed: 0
        }
      end

      deployer = fn -> send(parent, :deployed) end

      output =
        capture_io(fn ->
          assert :ok =
                   ImportAuthored.run(
                     [
                       "--file",
                       "/tmp/stories.md",
                       "--levels",
                       "1",
                       "--manifest",
                       "/tmp/manifest.json",
                       "--no-deploy"
                     ],
                     importer: importer,
                     deployer: deployer,
                     progress: fn _ -> :ok end
                   )
        end)

      assert_received {:importer_opts, opts}
      assert opts[:file] == "/tmp/stories.md"
      assert opts[:levels] == [1]
      assert opts[:manifest_path] == "/tmp/manifest.json"
      refute_received :deployed
      assert output =~ "generated: 1"
      assert output =~ "deploy:    skipped (--no-deploy)"
    end

    test "calls the deployer when stories were generated" do
      parent = self()

      importer = fn opts ->
        %{
          manifest: %{},
          manifest_path: opts[:manifest_path],
          generated: 1,
          skipped: 0,
          failed: 0
        }
      end

      deployer = fn -> send(parent, :deployed) end

      capture_io(fn ->
        assert :ok =
                 ImportAuthored.run(
                   ["--file", "/tmp/stories.md", "--manifest", "/tmp/manifest.json"],
                   importer: importer,
                   deployer: deployer,
                   progress: fn _ -> :ok end
                 )
      end)

      assert_received :deployed
    end

    test "raises on failures and does not deploy" do
      parent = self()

      importer = fn opts ->
        %{
          manifest: %{},
          manifest_path: opts[:manifest_path],
          generated: 0,
          skipped: 0,
          failed: 1
        }
      end

      deployer = fn -> send(parent, :deployed) end

      capture_io(fn ->
        assert_raise Mix.Error, ~r/1 authored story import\(s\) failed/, fn ->
          ImportAuthored.run(
            ["--file", "/tmp/stories.md", "--manifest", "/tmp/manifest.json"],
            importer: importer,
            deployer: deployer,
            progress: fn _ -> :ok end
          )
        end
      end)

      refute_received :deployed
    end
  end
end
