defmodule LanguageApp.Content.SeedAssetCacheBackfill do
  @moduledoc """
  Re-uploads packaged seed assets so existing object-storage objects receive
  current upload metadata (for example `cache-control`).

  `LanguageApp.Content.SeedAssets.sync!/1` skips objects whose ETag already
  matches the local file MD5, so objects uploaded before cache metadata was
  added (or with an older policy) never receive the header. This module
  rewrites every matching seed file (identical bytes) through the configured
  storage adapter, which stores the current `cache-control` metadata on the
  new upload. The local MD5 manifest stays valid, so boot-time sync keeps
  skipping these unchanged files.

  Options:

    * `:root` - seed asset root directory (default `SeedAssets.default_root/0`)
    * `:prefix` - only backfill keys starting with this prefix (e.g.
      `"seed/audio/words"`); default all seed assets
    * `:concurrency` - concurrent uploads (default 8)
    * `:dry_run` - when true, only counts matching entries (no uploads)
    * `:put_fun` - `fn key, binary, content_type -> {:ok, key} | :ok | {:error, reason} end`
      (default `&LanguageApp.Storage.put/3`; used by tests)
  """

  alias LanguageApp.Content.SeedAssets
  alias LanguageApp.Storage

  @default_concurrency 8

  @type summary :: %{
          total: non_neg_integer(),
          uploaded: non_neg_integer(),
          failed: [{String.t(), term()}]
        }

  @doc """
  Re-uploads matching seed assets and returns:

      %{total: n, uploaded: n, failed: [{key, reason}]}

  With `dry_run: true` nothing is uploaded and `uploaded` is `0`.
  """
  @spec run(keyword()) :: summary()
  def run(opts \\ []) do
    root = Keyword.get(opts, :root, SeedAssets.default_root())
    prefix = Keyword.get(opts, :prefix)
    concurrency = max(1, Keyword.get(opts, :concurrency, @default_concurrency))
    dry_run? = Keyword.get(opts, :dry_run, false)
    put_fun = Keyword.get(opts, :put_fun, &Storage.put/3)

    entries =
      root
      |> SeedAssets.files()
      |> Enum.filter(fn entry ->
        is_nil(prefix) or String.starts_with?(entry.key, prefix)
      end)

    total = length(entries)

    if dry_run? do
      %{total: total, uploaded: 0, failed: []}
    else
      outcomes =
        entries
        |> Task.async_stream(
          fn entry -> backfill_entry(entry, put_fun) end,
          max_concurrency: concurrency,
          timeout: :infinity,
          ordered: true
        )
        |> Enum.to_list()

      entries
      |> Enum.zip(outcomes)
      |> Enum.reduce(%{total: total, uploaded: 0, failed: []}, fn
        {_entry, {:ok, :uploaded}}, acc ->
          %{acc | uploaded: acc.uploaded + 1}

        {_entry, {:ok, {:failed, key, reason}}}, acc ->
          %{acc | failed: acc.failed ++ [{key, reason}]}

        {entry, {:exit, reason}}, acc ->
          %{acc | failed: acc.failed ++ [{entry.key, {:task_exit, reason}}]}
      end)
    end
  end

  defp backfill_entry(entry, put_fun) do
    case File.read(entry.path) do
      {:ok, binary} ->
        case put_entry(entry, binary, put_fun) do
          :uploaded -> :uploaded
          {:failed, key, reason} -> {:failed, key, reason}
        end

      {:error, reason} ->
        {:failed, entry.key, {:file_read_failed, reason}}
    end
  end

  defp put_entry(entry, binary, put_fun) do
    result =
      try do
        put_fun.(entry.key, binary, entry.content_type)
      rescue
        error -> {:error, {:put_exception, Exception.message(error)}}
      catch
        kind, reason -> {:error, {:put_exception, {kind, reason}}}
      end

    case result do
      {:ok, _key} -> :uploaded
      :ok -> :uploaded
      {:error, reason} -> {:failed, entry.key, reason}
      other -> {:failed, entry.key, {:invalid_put_response, other}}
    end
  end
end
