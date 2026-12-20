defmodule Mix.Tasks.Assets.Digest do
  @shortdoc "Digests priv/static assets while excluding private uploads"
  @moduledoc """
  Digests and compresses the public static files under `priv/static`, excluding
  the private `priv/static/uploads` tree.

  `mix phx.digest` walks all of `priv/static`, which would create hashed copies
  and `.gz` files for every seed cover/audio clip under `priv/static/uploads/seed`.
  Those private objects are served from storage by their original keys, so
  digesting them bloats the release image and makes boot-time seed media sync
  process every file twice. This task runs `Phoenix.Digester` against a
  temporary copy that omits `uploads/`, writing the digest manifest and public
  assets back into `priv/static`.
  """

  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("compile")
    {:ok, _} = Application.ensure_all_started(:phoenix)

    static_path = Path.expand("priv/static")

    tmp_path =
      Path.join(
        System.tmp_dir!(),
        "language_app_static_#{System.unique_integer([:positive, :monotonic])}"
      )

    File.rm_rf!(tmp_path)
    File.mkdir_p!(tmp_path)

    try do
      copy_public_static!(static_path, tmp_path, ".")
      :ok = Phoenix.Digester.compile(tmp_path, static_path, true)
    after
      File.rm_rf!(tmp_path)
    end

    Mix.Project.build_structure()
    Mix.shell().info("Check your digested public files at #{inspect(static_path)}")
  end

  defp copy_public_static!(static_path, tmp_path, relative) do
    source = Path.join(static_path, relative)
    target = Path.join(tmp_path, relative)

    if File.dir?(source) do
      File.mkdir_p!(target)

      source
      |> File.ls!()
      |> Enum.reject(&(relative == "." and &1 == "uploads"))
      |> Enum.each(&copy_public_static!(static_path, tmp_path, Path.join(relative, &1)))
    else
      File.mkdir_p!(Path.dirname(target))
      File.cp!(source, target)
    end
  end
end
