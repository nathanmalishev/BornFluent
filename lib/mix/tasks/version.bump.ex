defmodule Mix.Tasks.Version.Bump do
  use Mix.Task

  @shortdoc "Bumps the application version in mix.exs"
  @moduledoc """
  Bumps the application version in `mix.exs`.

      mix version.bump
      mix version.bump --part minor
      mix version.bump --part major

  Defaults to a patch bump (`0.1.0` -> `0.1.1`). Use `--file` to bump a
  different mix file, mainly for tests.
  """

  @version_regex ~r/(^[ \t]*version:[ \t]*")(\d+)\.(\d+)\.(\d+)(")/m

  @impl true
  def run(args) do
    {opts, _argv, invalid} =
      OptionParser.parse(args, switches: [file: :string, part: :string])

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    file = Keyword.get(opts, :file, "mix.exs")
    part = Keyword.get(opts, :part, "patch")

    {old_version, new_version} = bump_file(file, part)
    Mix.shell().info("Bumped version #{old_version} -> #{new_version} in #{file}")
  end

  @doc """
  Bumps the version in `file` (`"patch"`, `"minor"`, or `"major"`) and returns
  `{old_version, new_version}`.
  """
  @spec bump_file(String.t(), String.t()) :: {String.t(), String.t()}
  def bump_file(file, part \\ "patch")

  def bump_file(file, part) when part in ["major", "minor", "patch"] do
    source = File.read!(file)

    case Regex.run(@version_regex, source) do
      [full, prefix, major, minor, patch, suffix] ->
        old_version = "#{major}.#{minor}.#{patch}"

        new_version =
          next_version(
            String.to_integer(major),
            String.to_integer(minor),
            String.to_integer(patch),
            part
          )

        updated = String.replace(source, full, "#{prefix}#{new_version}#{suffix}", global: false)
        File.write!(file, updated)
        {old_version, new_version}

      _ ->
        Mix.raise("Could not find a semantic version in #{file}")
    end
  end

  def bump_file(_file, part) do
    Mix.raise("Invalid version part #{inspect(part)}; expected patch, minor, or major")
  end

  defp next_version(major, minor, patch, "patch"), do: "#{major}.#{minor}.#{patch + 1}"
  defp next_version(major, minor, _patch, "minor"), do: "#{major}.#{minor + 1}.0"
  defp next_version(major, _minor, _patch, "major"), do: "#{major + 1}.0.0"
end
