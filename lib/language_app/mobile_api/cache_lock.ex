defmodule LanguageApp.MobileAPI.CacheLock do
  @moduledoc """
  Serializes heavy mobile cache builds across request processes.

  Cold cache builds decode comparatively large JSON datasets and serialize
  multi-megabyte payloads. Letting several requests build the same cache
  concurrently multiplies peak memory enough to OOM a 512 MB Machine, so all
  cache builders (ContentIds, CatalogCache, MediaManifest) go through this
  single-node lock. Calls are reentrant within the same process so a builder
  can safely call another cache module while holding the lock.
  """

  @process_key {__MODULE__, :depth}
  @resource {__MODULE__, :build}

  @doc "Runs `fun` while holding the global cache-build lock."
  @spec run((-> result)) :: result when result: var
  def run(fun) when is_function(fun, 0) do
    case Process.get(@process_key, 0) do
      depth when depth > 0 ->
        Process.put(@process_key, depth + 1)

        try do
          fun.()
        after
          Process.put(@process_key, depth)
        end

      _ ->
        :global.trans({@resource, self()}, fn ->
          Process.put(@process_key, 1)

          try do
            fun.()
          after
            Process.delete(@process_key)
          end
        end)
    end
  end
end
