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
  @languages ["zh", "ru", "es", "fr"]

  @doc "Clears the cached manifests and build counter (used by tests/restores)."
  def reset do
    Enum.each(@languages, fn language -> :persistent_term.erase({@cache_key, language}) end)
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
    fun = fn -> manifest("zh") end

    case Process.whereis(LanguageApp.TaskSupervisor) do
      pid when is_pid(pid) -> Task.Supervisor.start_child(pid, fun)
      nil -> Task.start(fun)
    end
  end

  @doc "Configured seed root (test override via app env, else committed seed dir)."
  def root(language \\ "zh")

  def root(language) when language in ["ru", :ru] do
    case Application.get_env(:language_app, :mobile_media_manifest_root_ru) do
      path when is_binary(path) and path != "" -> path
      _ -> SeedAssets.default_root("ru")
    end
  end

  def root(language) when language in ["es", :es] do
    case Application.get_env(:language_app, :mobile_media_manifest_root_es) do
      path when is_binary(path) and path != "" -> path
      _ -> SeedAssets.default_root("es")
    end
  end

  def root(language) when language in ["fr", :fr] do
    case Application.get_env(:language_app, :mobile_media_manifest_root_fr) do
      path when is_binary(path) and path != "" -> path
      _ -> SeedAssets.default_root("fr")
    end
  end

  def root(_language) do
    case Application.get_env(:language_app, :mobile_media_manifest_root) do
      path when is_binary(path) and path != "" -> path
      _ -> SeedAssets.default_root()
    end
  end

  @doc """
  Returns `%{version, keys, body}` for `GET /api/v1/media-manifest?language=`.
  Defaults to Chinese (`zh`); each language has its own cache and key prefix.
  """
  def manifest(language \\ "zh") do
    language = LanguageApp.Languages.code_or_default(language)
    root = root(language)
    key = {@cache_key, language}

    case :persistent_term.get(key, nil) do
      %{root: ^root} = cached ->
        cached

      _ ->
        CacheLock.run(fn ->
          fresh_root = root(language)

          case :persistent_term.get(key, nil) do
            %{root: ^fresh_root} = cached ->
              cached

            _ ->
              build(fresh_root, language)
          end
        end)
    end
  end

  defp build(root, language) do
    key_prefix = LanguageApp.Languages.data(language)[:storage_prefix] || "seed"
    keys = scan(root, key_prefix)
    version = version_for(keys)
    body = Jason.encode!(%{version: version, keys: keys})

    cached = %{root: root, language: language, version: version, keys: keys, body: body}
    :persistent_term.put({@cache_key, language}, cached)
    :persistent_term.put(@build_count_key, build_count() + 1)
    cached
  end

  defp scan(root, key_prefix) do
    if File.dir?(root) do
      root
      |> SeedAssets.files(key_prefix)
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
