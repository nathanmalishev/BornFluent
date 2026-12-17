defmodule LanguageApp.Content.SeedAssets do
  @moduledoc """
  Discovers and synchronizes seeded story media (`priv/static/uploads/seed/**`)
  into object storage on production boot.

  Seed stories generated locally write their SVG covers and MP3 audio under
  `priv/static/uploads/seed/`. Those files are committed/packaged into the
  release image (see `.dockerignore`), and `LanguageApp.Release.setup/0` calls
  `sync!/1` before the app starts so production Cloudflare R2 always has the
  media for newly added stories without any manual upload step.

  In development/test the storage adapter is `LanguageApp.Storage.Local`, and
  the files already live at their final keys under `priv/static/uploads`, so
  `sync/1` is a no-op unless test hooks are injected. In production
  (`LanguageApp.Storage.R2`) each file's key/content type is compared to R2
  with a signed `HEAD`:

    * missing object -> upload;
    * ETag equal to the local file's MD5 (quotes and case normalized) -> skip;
    * changed MD5, multipart ETag (`<hex>-<part>`), missing/weak ETag, or
      non-MD5 ETag -> upload conservatively;
    * `HEAD` or `PUT` failure -> reported in `failed`; `sync!/1` logs and raises
      so a deploy never silently leaves media missing.

  Options:

    * `:root` - seed asset root directory (default `default_root/0`)
    * `:head_fun` - `fn key -> {:ok, %{etag: ..., content_length: ...}} | :missing | {:error, reason} end`
    * `:put_fun` - `fn key, binary, content_type -> {:ok, key} | {:error, reason} end`
    * `:concurrency` - concurrent file syncs (default 8)
  """

  require Logger

  alias LanguageApp.Storage
  alias LanguageApp.Storage.R2

  @default_key_prefix "seed"
  @default_concurrency 8

  @content_types %{
    ".svg" => "image/svg+xml",
    ".mp3" => "audio/mpeg",
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".gif" => "image/gif",
    ".wav" => "audio/wav",
    ".m4a" => "audio/mp4",
    ".json" => "application/json",
    ".txt" => "text/plain"
  }

  @type entry :: %{
          key: String.t(),
          path: String.t(),
          content_type: String.t(),
          size: non_neg_integer()
        }

  @type summary :: %{
          uploaded: non_neg_integer(),
          skipped: non_neg_integer(),
          failed: [{String.t(), term()}]
        }

  @doc """
  Returns the default seed asset root directory.

  Resolves `<:code.priv_dir(:language_app)>/static/uploads/seed`, falling back
  to `priv/static/uploads/seed` relative to the project/cwd when needed. This
  works both from a prod release (`/app/lib/language_app-<vsn>/priv/...`) and
  in local dev/test.
  """
  @spec default_root() :: String.t()
  def default_root do
    candidates = priv_candidates() |> Enum.map(&Path.join(&1, "static/uploads/seed"))

    Enum.find(candidates, &File.dir?/1) ||
      List.first(candidates) ||
      Path.expand("priv/static/uploads/seed")
  end

  @doc """
  Lists all regular files under `root` (default `default_root/0`).

  Storage keys are relative to `priv/static/uploads`, i.e. prefixed with
  `seed/` (`seed/covers/<slug>.svg`, `seed/audio/<slug>/chapter-<n>.mp3`).
  Results are sorted by key for deterministic sync behavior.
  """
  @spec files(String.t()) :: [entry()]
  def files(root \\ default_root()) when is_binary(root) do
    root = Path.expand(root)

    if File.dir?(root) do
      root
      |> regular_files()
      |> Enum.map(&entry_for(root, &1))
      |> Enum.sort_by(& &1.key)
    else
      raise ArgumentError, "seed asset directory not found: #{root}"
    end
  end

  @doc "Returns the content type for a seed asset path (or extension)."
  @spec content_type(String.t()) :: String.t()
  def content_type(path_or_extension) when is_binary(path_or_extension) do
    extension =
      if String.starts_with?(path_or_extension, ".") and
           not String.contains?(path_or_extension, "/") do
        String.downcase(path_or_extension)
      else
        path_or_extension |> Path.extname() |> String.downcase()
      end

    Map.get(@content_types, extension, "application/octet-stream")
  end

  @doc """
  Synchronizes seed assets to the configured storage backend and returns:

      %{uploaded: n, skipped: n, failed: [{key, reason}]}

  Does nothing (returns zero counts) when the storage adapter is not
  `LanguageApp.Storage.R2` and no `:head_fun`/`:put_fun` hooks are injected
  (dev/test local storage already has the files in place).
  """
  @spec sync(keyword()) :: summary()
  def sync(opts \\ []) do
    if sync_enabled?(opts) do
      do_sync(opts)
    else
      %{uploaded: 0, skipped: 0, failed: []}
    end
  end

  @doc """
  Same as `sync/1`, but raises a `RuntimeError` (and logs an error) if any file
  failed to sync. Intended for production boot so a deploy cannot silently ship
  with missing media.
  """
  @spec sync!(keyword()) :: summary()
  def sync!(opts \\ []) do
    summary = sync(opts)

    case summary.failed do
      [] ->
        summary

      failed ->
        details =
          failed
          |> Enum.take(10)
          |> Enum.map_join("; ", fn {key, reason} ->
            "#{key}: #{inspect(reason, limit: 10, printable_limit: 200)}"
          end)

        suffix = if length(failed) > 10, do: "; ...", else: ""
        message = "seed asset sync failed for #{length(failed)} file(s): #{details}#{suffix}"
        Logger.error(message)
        raise message
    end
  end

  ## Internal

  defp priv_candidates do
    code_priv =
      case :code.priv_dir(:language_app) do
        path when is_list(path) -> [List.to_string(path)]
        path when is_binary(path) -> [path]
        _ -> []
      end

    (code_priv ++ [Path.expand("priv")])
    |> Enum.uniq()
  end

  defp regular_files(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        Enum.flat_map(names, fn name ->
          path = Path.join(dir, name)

          cond do
            File.dir?(path) -> regular_files(path)
            File.regular?(path) -> [path]
            true -> []
          end
        end)

      {:error, reason} ->
        raise "could not read seed asset directory #{dir}: #{inspect(reason)}"
    end
  end

  defp entry_for(root, path) do
    relative = Path.relative_to(path, root)
    key = @default_key_prefix <> "/" <> relative
    stat = File.stat!(path)

    %{
      key: key,
      path: path,
      content_type: content_type(path),
      size: stat.size
    }
  end

  defp sync_enabled?(opts) do
    Keyword.has_key?(opts, :head_fun) or
      Keyword.has_key?(opts, :put_fun) or
      Storage.adapter() == R2
  end

  defp do_sync(opts) do
    root = Keyword.get(opts, :root, default_root())
    entries = files(root)
    concurrency = max(1, Keyword.get(opts, :concurrency, @default_concurrency))
    head_fun = Keyword.get(opts, :head_fun, &default_head/1)
    put_fun = Keyword.get(opts, :put_fun, &default_put/3)

    outcomes =
      entries
      |> Task.async_stream(
        fn entry -> sync_entry(entry, head_fun, put_fun) end,
        max_concurrency: concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    entries
    |> Enum.zip(outcomes)
    |> Enum.reduce(%{uploaded: 0, skipped: 0, failed: []}, fn {entry, outcome}, acc ->
      result =
        case outcome do
          {:ok, tagged} -> tagged
          {:exit, reason} -> {:failed, entry.key, {:task_exit, reason}}
        end

      case result do
        :uploaded -> %{acc | uploaded: acc.uploaded + 1}
        :skipped -> %{acc | skipped: acc.skipped + 1}
        {:failed, key, reason} -> %{acc | failed: acc.failed ++ [{key, reason}]}
      end
    end)
  end

  defp sync_entry(entry, head_fun, put_fun) do
    case safe_head(head_fun, entry.key) do
      {:ok, %{etag: etag}} ->
        case etag_md5(etag) do
          nil ->
            upload_entry(entry, put_fun)

          remote_md5 ->
            with {:ok, binary} <- read_entry(entry) do
              if md5_hex(binary) == remote_md5 do
                :skipped
              else
                put_entry(entry, binary, put_fun)
              end
            else
              {:error, reason} -> {:failed, entry.key, reason}
            end
        end

      :missing ->
        upload_entry(entry, put_fun)

      {:error, reason} ->
        {:failed, entry.key, reason}
    end
  end

  defp safe_head(head_fun, key) do
    head_fun.(key)
    |> normalize_head()
  rescue
    error -> {:error, {:head_exception, Exception.message(error)}}
  catch
    kind, reason -> {:error, {:head_exception, {kind, reason}}}
  end

  defp normalize_head({:ok, %{} = meta}) do
    {:ok, %{etag: Map.get(meta, :etag) || Map.get(meta, "etag")}}
  end

  defp normalize_head(:missing), do: :missing
  defp normalize_head({:error, reason}), do: {:error, reason}
  defp normalize_head(other), do: {:error, {:invalid_head_response, other}}

  defp upload_entry(entry, put_fun) do
    case read_entry(entry) do
      {:ok, binary} -> put_entry(entry, binary, put_fun)
      {:error, reason} -> {:failed, entry.key, reason}
    end
  end

  defp read_entry(entry) do
    case File.read(entry.path) do
      {:ok, binary} -> {:ok, binary}
      {:error, reason} -> {:error, {:file_read_failed, reason}}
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

  defp etag_md5(nil), do: nil

  defp etag_md5(etag) when is_binary(etag) do
    normalized =
      etag
      |> String.trim()
      |> String.trim_leading("W/")
      |> String.trim()
      |> String.trim("\"")
      |> String.downcase()

    if Regex.match?(~r/^[0-9a-f]{32}$/, normalized), do: normalized, else: nil
  end

  defp etag_md5(_), do: nil

  defp md5_hex(binary), do: :crypto.hash(:md5, binary) |> Base.encode16(case: :lower)

  defp default_head(key), do: R2.head(key)

  defp default_put(key, binary, content_type) do
    Storage.put(key, binary, content_type)
  end
end
