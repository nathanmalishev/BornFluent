defmodule Mix.Tasks.VersionBumpTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Version.Bump

  defp temp_mix_file(version) do
    dir = Path.join(System.tmp_dir!(), "version_bump_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "mix.exs")

    File.write!(path, """
    defmodule Sample.MixProject do
      use Mix.Project

      def project do
        [
          app: :sample,
          version: "#{version}",
          elixir: "~> 1.17"
        ]
      end
    end
    """)

    path
  end

  test "bumps patch, minor, and major versions in mix.exs" do
    path = temp_mix_file("0.1.0")
    on_exit(fn -> File.rm_rf(Path.dirname(path)) end)

    assert Bump.bump_file(path, "patch") == {"0.1.0", "0.1.1"}
    assert File.read!(path) =~ ~s(version: "0.1.1")

    assert Bump.bump_file(path, "minor") == {"0.1.1", "0.2.0"}
    assert File.read!(path) =~ ~s(version: "0.2.0")

    assert Bump.bump_file(path, "major") == {"0.2.0", "1.0.0"}
    assert File.read!(path) =~ ~s(version: "1.0.0")
  end

  test "defaults to a patch bump" do
    path = temp_mix_file("2.3.9")
    on_exit(fn -> File.rm_rf(Path.dirname(path)) end)

    assert Bump.bump_file(path) == {"2.3.9", "2.3.10"}
  end

  test "raises when no semantic version is present" do
    dir =
      Path.join(System.tmp_dir!(), "version_bump_missing_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "mix.exs")
    File.write!(path, "defmodule Sample.MixProject do\nend\n")

    assert_raise Mix.Error, ~r/Could not find a semantic version/, fn ->
      Bump.bump_file(path)
    end
  end
end
