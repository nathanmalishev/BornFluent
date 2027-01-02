defmodule LanguageAppWeb.Mobile.MediaController do
  @moduledoc """
  Public mobile media endpoint: `GET/HEAD /api/v1/media/*key`.

  Seed media (`seed/...`, `ru/seed/...`, `es/seed/...`, and `fr/seed/...`) is always public. Non-seed keys are public only when
  referenced by a **published** story's cover/chapter/sentence audio columns;
  draft/failed custom media stays private. Supports Range requests (`206`),
  `416` with `Content-Range`, `HEAD`, strict key validation (traversal, NUL,
  backslash, control chars, empty/`.`/`..` segments), immutable caching for
  seed keys, and absolute/relative raw storage keys.

  Local storage (`dev`/`test`) is served with `send_file/5` offset/length.
  Production R2: GET redirects to a short-lived SigV4 presigned GET URL (R2
  serves Range on the redirect target). HEAD does not follow the GET redirect
  because SigV4 presigning is method-specific; instead it returns metadata from
  the adapter `head/2` capability (`Content-Length`, `ETag`, content type,
  range/cache headers) with an empty body. Verify Range/HEAD behavior with
  native AVPlayer/ExoPlayer when switching production storage.
  """
  use LanguageAppWeb, :controller

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story}
  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.DictionaryEntry
  alias LanguageApp.Storage.Local
  alias LanguageAppWeb.MobileJSON

  @seed_cache_control "public, max-age=31536000, immutable"
  @custom_cache_control "public, max-age=300"

  def show(conn, %{"key" => segments}) when is_list(segments) do
    raw_key = raw_request_key(conn)

    with {:ok, key} <- validate_key(segments, raw_key),
         :ok <- ensure_public_key(key) do
      serve(conn, key)
    else
      {:error, :invalid_key} ->
        MobileJSON.error(conn, 400, "invalid_request", "Invalid media key.")

      {:error, :not_found} ->
        MobileJSON.error(conn, 404, "not_found", "Media not found.")
    end
  end

  def show(conn, _params) do
    MobileJSON.error(conn, 400, "invalid_request", "Invalid media key.")
  end

  ## Key validation / visibility

  defp raw_request_key(conn) do
    case String.split(conn.request_path, "/api/v1/media/", parts: 2) do
      [_prefix, key] -> key
      _ -> nil
    end
  end

  defp validate_key(segments, raw_key) do
    key = Enum.join(segments, "/")

    cond do
      is_nil(raw_key) or raw_key == "" ->
        {:error, :invalid_key}

      encoded_traversal?(raw_key) ->
        {:error, :invalid_key}

      String.starts_with?(raw_key, "/") or String.starts_with?(key, "/") ->
        {:error, :invalid_key}

      byte_size(key) > 1024 ->
        {:error, :invalid_key}

      String.contains?(key, ["\\", <<0>>]) or
          String.match?(key, ~r/[\x00-\x1f\x7f]/) ->
        {:error, :invalid_key}

      key
      |> String.split("/")
      |> Enum.any?(&(&1 in ["", ".", ".."])) ->
        {:error, :invalid_key}

      true ->
        try do
          {:ok, Storage.validate_key!(key)}
        rescue
          ArgumentError -> {:error, :invalid_key}
        end
    end
  end

  defp encoded_traversal?(raw_key) do
    Regex.match?(~r/%2e|%2f|%5c|%00/i, raw_key)
  end

  defp ensure_public_key("seed/" <> _key), do: :ok
  defp ensure_public_key("ru/seed/" <> _key), do: :ok
  defp ensure_public_key("es/seed/" <> _key), do: :ok
  defp ensure_public_key("fr/seed/" <> _key), do: :ok

  defp ensure_public_key(key) do
    if dictionary_audio_key?(key) or published_media_key?(key),
      do: :ok,
      else: {:error, :not_found}
  end

  defp dictionary_audio_key?(key) do
    Repo.exists?(from d in DictionaryEntry, where: d.audio_url == ^key)
  end

  defp published_media_key?(key) do
    Repo.exists?(
      from s in Story,
        where: s.status == "published" and s.cover_image_url == ^key
    ) ||
      Repo.exists?(
        from c in Chapter,
          join: s in Story,
          on: s.id == c.story_id,
          where: s.status == "published" and c.audio_url == ^key
      ) ||
      Repo.exists?(
        from sent in Sentence,
          join: c in Chapter,
          on: c.id == sent.chapter_id,
          join: s in Story,
          on: s.id == c.story_id,
          where:
            s.status == "published" and
              (sent.audio_url == ^key or sent.english_audio_url == ^key)
      )
  end

  ## Serving

  defp serve(conn, key) do
    if Storage.adapter() == Local do
      serve_local(conn, key)
    else
      serve_remote(conn, key)
    end
  end

  defp serve_local(conn, key) do
    root = Local.root()
    path = Local.path_for(key)

    with {:ok, real_path, size} <- resolve_regular_file(root, path) do
      content_type = content_type_for(real_path)

      conn =
        conn
        |> put_resp_header("accept-ranges", "bytes")
        |> put_resp_header("cache-control", cache_control(key))

      serve_file(conn, real_path, size, content_type)
    else
      :error -> MobileJSON.not_found(conn, "Media not found.")
    end
  end

  defp resolve_regular_file(root, path) do
    root_real = realpath(root)
    real_path = realpath(path)

    with true <- String.starts_with?(real_path, String.trim_trailing(root_real, "/") <> "/"),
         {:ok, %File.Stat{type: :regular, size: size}} <- File.stat(real_path) do
      {:ok, real_path, size}
    else
      _ -> :error
    end
  end

  # Resolves symlinks segment-by-segment (File.realpath/1 is unavailable in
  # the supported Elixir/OTP combination).
  defp realpath(path), do: resolve_path("/", Path.split(Path.expand(path)), 0)

  defp resolve_path(acc, [], _depth), do: acc

  defp resolve_path(_acc, _parts, depth) when depth > 40, do: "/"

  defp resolve_path(acc, [segment | rest], depth) do
    next = Path.join(acc, segment)

    case File.lstat(next) do
      {:ok, %File.Stat{type: :symlink}} ->
        case File.read_link(next) do
          {:ok, target} ->
            target_path = Path.expand(target, acc)
            resolved_target = resolve_path("/", Path.split(target_path), depth + 1)
            resolve_path(resolved_target, rest, depth + 1)

          _ ->
            resolve_path(next, rest, depth)
        end

      _ ->
        resolve_path(next, rest, depth)
    end
  end

  defp serve_file(conn, path, size, content_type) do
    case get_req_header(conn, "range") do
      [] ->
        conn
        |> put_resp_header("content-type", content_type)
        |> put_resp_header("content-length", Integer.to_string(size))
        |> send_file(200, path, 0, size)

      [range] ->
        case parse_range(range, size) do
          {:ok, first, last} ->
            length = last - first + 1

            conn
            |> put_resp_header("content-type", content_type)
            |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
            |> put_resp_header("content-length", Integer.to_string(length))
            |> send_file(206, path, first, length)

          :error ->
            conn
            |> put_resp_header("content-range", "bytes */#{size}")
            |> MobileJSON.error(416, "range_not_satisfiable", "Requested range not satisfiable.")
        end

      _multiple ->
        conn
        |> put_resp_header("content-range", "bytes */#{size}")
        |> MobileJSON.error(416, "range_not_satisfiable", "Requested range not satisfiable.")
    end
  end

  defp parse_range("bytes=" <> spec, size) when size > 0 do
    case String.split(String.trim(spec), "-", parts: 2) do
      ["", suffix] ->
        with {suffix_len, ""} <- Integer.parse(String.trim(suffix)),
             true <- suffix_len > 0 do
          {:ok, max(size - suffix_len, 0), size - 1}
        else
          _ -> :error
        end

      [start_str, end_str] ->
        with {first, ""} <- Integer.parse(String.trim(start_str)),
             true <- first >= 0 and first < size do
          case String.trim(end_str) do
            "" ->
              {:ok, first, size - 1}

            _ ->
              with {last, ""} <- Integer.parse(String.trim(end_str)),
                   true <- last >= first do
                {:ok, first, min(last, size - 1)}
              else
                _ -> :error
              end
          end
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp parse_range(_range, _size), do: :error

  defp serve_remote(conn, key) do
    if head_request?(conn) do
      serve_remote_head(conn, key)
    else
      url = Storage.signed_get_url(key, expires_in: 3600)

      conn
      |> put_resp_header("accept-ranges", "bytes")
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("location", url)
      |> send_resp(302, "")
    end
  end

  defp serve_remote_head(conn, key) do
    case Storage.head(key) do
      {:ok, meta} ->
        conn
        |> put_resp_header("content-type", content_type_for(key))
        |> put_resp_header("accept-ranges", "bytes")
        |> put_resp_header("cache-control", cache_control(key))
        |> maybe_put_content_length(meta)
        |> maybe_put_etag(meta)
        |> send_resp(200, "")

      :missing ->
        MobileJSON.not_found(conn, "Media not found.")

      {:error, _reason} ->
        MobileJSON.error(conn, 503, "media_unavailable", "Media is temporarily unavailable.")
    end
  end

  defp head_request?(conn) do
    conn.private[:original_request_method] == "HEAD" or conn.method == "HEAD"
  end

  defp maybe_put_content_length(conn, meta) do
    case Map.get(meta, :content_length) do
      length when is_integer(length) and length >= 0 ->
        put_resp_header(conn, "content-length", Integer.to_string(length))

      _ ->
        conn
    end
  end

  defp maybe_put_etag(conn, meta) do
    case Map.get(meta, :etag) do
      etag when is_binary(etag) and etag != "" ->
        put_resp_header(conn, "etag", etag)

      _ ->
        conn
    end
  end

  defp cache_control("seed/" <> _), do: @seed_cache_control
  defp cache_control("ru/seed/" <> _), do: @seed_cache_control
  defp cache_control("es/seed/" <> _), do: @seed_cache_control
  defp cache_control("fr/seed/" <> _), do: @seed_cache_control
  defp cache_control(_key), do: @custom_cache_control

  defp content_type_for(path) do
    case MIME.from_path(path) do
      type when is_binary(type) and type != "" -> type
      _ -> "application/octet-stream"
    end
  end
end
