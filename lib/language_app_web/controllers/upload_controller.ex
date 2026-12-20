defmodule LanguageAppWeb.UploadController do
  @moduledoc """
  Signed local-storage endpoint used by `LanguageApp.Storage.Local`.

  Development and test use the same private-object model as production R2:

    * `GET /uploads/*path?...` serves a locally stored file only when the
      request carries a valid, unexpired signed GET URL. Range requests are
      supported for audio playback.
    * `PUT /uploads/*path?...` stores an uploaded body only when the request
      carries a valid, unexpired signed PUT URL. Optional signed
      `content-type` values must match the request header.

  When R2 (or any non-local adapter) is configured this endpoint returns 404;
  production traffic goes directly to R2 via presigned URLs.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  @max_bytes 25 * 1024 * 1024

  def show(conn, %{"path" => segments}) when is_list(segments) do
    if Storage.adapter() == Local do
      conn = fetch_query_params(conn)
      key = Enum.join(segments, "/")

      case Local.verify("GET", key, conn.query_params, content_type: content_type(conn)) do
        {:ok, key} -> serve_local(conn, key)
        {:error, _reason} -> forbidden(conn)
      end
    else
      send_resp(conn, :not_found, "")
    end
  rescue
    ArgumentError ->
      send_resp(conn, :bad_request, "")
  end

  def show(conn, _params), do: send_resp(conn, :bad_request, "")

  def put(conn, %{"path" => segments}) when is_list(segments) do
    if Storage.adapter() == Local do
      conn = fetch_query_params(conn)
      key = Storage.validate_key!(Enum.join(segments, "/"))
      content_type = content_type(conn)

      case Local.verify("PUT", key, conn.query_params, content_type: content_type) do
        {:ok, stored_key} ->
          store_upload(conn, stored_key, content_type)

        {:error, _reason} ->
          forbidden_json(conn)
      end
    else
      send_resp(conn, :not_found, "")
    end
  rescue
    ArgumentError ->
      conn
      |> put_status(:bad_request)
      |> json(%{error: "invalid key"})
  end

  def put(conn, _params), do: send_resp(conn, :bad_request, "")

  defp store_upload(conn, key, content_type) do
    case read_body(conn, length: @max_bytes) do
      {:ok, body, conn} ->
        case Storage.put(key, body, content_type) do
          {:ok, stored_key} ->
            conn
            |> put_status(:created)
            |> json(%{key: stored_key})

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{error: "upload failed", reason: inspect(reason)})
        end

      {:more, _partial, conn} ->
        conn
        |> put_status(:request_entity_too_large)
        |> json(%{error: "payload too large"})

      {:error, _reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "could not read body"})
    end
  end

  defp serve_local(conn, key) do
    path = Local.path_for(key)

    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} ->
        conn =
          conn
          |> put_resp_header("accept-ranges", "bytes")
          |> put_resp_header("content-type", MIME.from_path(path))
          |> put_resp_header("cache-control", "public, max-age=0, must-revalidate")

        serve_file(conn, path, size)

      _ ->
        send_resp(conn, :not_found, "")
    end
  end

  defp serve_file(conn, path, size) do
    case get_req_header(conn, "range") do
      [] ->
        send_file(conn, 200, path, 0, size)

      [range] ->
        case parse_range(range, size) do
          {:ok, first, last} ->
            length = last - first + 1

            conn
            |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
            |> send_file(206, path, first, length)

          :error ->
            conn
            |> put_resp_header("content-range", "bytes */#{size}")
            |> send_resp(416, "")
        end

      _ ->
        send_file(conn, 200, path, 0, size)
    end
  end

  defp parse_range("bytes=" <> spec, size) when size > 0 do
    case String.split(String.trim(spec), "-", parts: 2) do
      ["", suffix] ->
        with {suffix_len, ""} <- Integer.parse(suffix),
             true <- suffix_len > 0 do
          start = max(size - suffix_len, 0)
          {:ok, start, size - 1}
        else
          _ -> :error
        end

      [start_str, end_str] ->
        with {first, ""} <- Integer.parse(start_str),
             true <- first >= 0 and first < size do
          case end_str do
            "" ->
              {:ok, first, size - 1}

            _ ->
              with {last, ""} <- Integer.parse(end_str),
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

  defp forbidden(conn), do: send_resp(conn, :forbidden, "")

  defp forbidden_json(conn) do
    conn
    |> put_status(:forbidden)
    |> json(%{error: "invalid or expired signature"})
  end

  defp content_type(conn) do
    case get_req_header(conn, "content-type") do
      [content_type | _] when content_type != "" -> content_type
      _ -> "application/octet-stream"
    end
  end
end
