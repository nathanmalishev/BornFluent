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
end
