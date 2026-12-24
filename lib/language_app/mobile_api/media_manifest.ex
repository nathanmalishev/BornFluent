defmodule LanguageApp.MobileAPI.MediaManifest do
  @moduledoc """
  Lazy, cached manifest of committed seed media (`seed/**`).

  Scanning and hashing ~15k files (~226 MB) is expensive, so the result is
  computed once and cached in `:persistent_term` (optionally warmed in the
  background via `LanguageApp.TaskSupervisor` on boot). Each key entry is
  `%{"key" => key, "bytes" => size, "sha256" => hex}` sorted by key; `version`
  is the first 16 hex chars of SHA-256 over `key:bytes:sha256` lines.
  """

  alias LanguageApp.Content.SeedAssets
  alias LanguageApp.MobileAPI.CacheLock

  @cache_key {__MODULE__, :cache}
  @build_count_key {__MODULE__, :builds}

  @doc "Clears the cached manifest and build counter (used by tests/restores)."
  def reset do
    :persistent_term.erase(@cache_key)
    :persistent_term.erase(@build_count_key)
    :ok
  end

  @doc "Number of manifest builds since the last reset."
  def build_count, do: :persistent_term.get(@build_count_key, 0)

  @doc """
  Warms the manifest cache in a background task.

  Returns `{:ok, pid}` for the background task when the application task
  supervisor is running, otherwise falls back to `Task.start/1`.
  """
  def warm do
    fun = fn -> manifest() end

    case Process.whereis(LanguageApp.TaskSupervisor) do
      pid when is_pid(pid) -> Task.Supervisor.start_child(pid, fun)
      nil -> Task.start(fun)
    end
  end

  @doc "Configured seed root (test override via app env, else committed seed dir)."
  def root do
    case Application.get_env(:language_app, :mobile_media_manifest_root) do
      path when is_binary(path) and path != "" -> path
      _ -> SeedAssets.default_root()
    end
  end

  @doc """
  Returns `%{version, keys, body}` for `GET /api/v1/media-manifest`.

  The first call scans/hashes the seed files; subsequent calls return the
  cached body until `reset/0` or the root changes.
  """
  def manifest do
    root = root()

    case :persistent_term.get(@cache_key, nil) do
      %{root: ^root} = cached ->
        cached

      _ ->
        CacheLock.run(fn ->
          fresh_root = root()

          case :persistent_term.get(@cache_key, nil) do
            %{root: ^fresh_root} = cached ->
              cached

            _ ->
              build(fresh_root)
          end
        end)
    end
  end

  defp build(root) do
    keys = scan(root)
    version = version_for(keys)
    body = Jason.encode!(%{version: version, keys: keys})

    cached = %{root: root, version: version, keys: keys, body: body}
    :persistent_term.put(@cache_key, cached)
    :persistent_term.put(@build_count_key, build_count() + 1)
    cached
  end

  defp scan(root) do
    if File.dir?(root) do
      root
      |> SeedAssets.files()
      |> Enum.with_index()
      |> Enum.map(fn {entry, index} ->
        if rem(index, 100) == 0, do: :erlang.garbage_collect()

        %{"key" => entry.key, "bytes" => entry.size, "sha256" => sha256_file!(entry.path)}
      end)
      |> Enum.sort_by(& &1["key"])
    else
      []
    end
  end

  defp sha256_file!(path) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          hash_loop(io, :crypto.hash_init(:sha256), path)
        after
          :file.close(io)
        end

      {:error, reason} ->
        raise "could not read seed media file #{path}: #{inspect(reason)}"
    end
  end

  defp hash_loop(io, context, path) do
    case :file.read(io, 32_768) do
      {:ok, chunk} ->
        hash_loop(io, :crypto.hash_update(context, chunk), path)

      :eof ->
        context
        |> :crypto.hash_final()
        |> Base.encode16(case: :lower)

      {:error, reason} ->
        raise "could not read seed media file #{path}: #{inspect(reason)}"
    end
  end

  defp version_for(keys) do
    lines =
      keys
      |> Enum.map_join("\n", fn key ->
        "#{key["key"]}:#{key["bytes"]}:#{key["sha256"]}"
      end)

    :crypto.hash(:sha256, lines)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end
end
