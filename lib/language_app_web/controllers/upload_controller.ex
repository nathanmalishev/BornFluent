defmodule LanguageAppWeb.UploadController do
  @moduledoc """
  Local-development upload endpoint used by `LanguageApp.Storage.Local`'s
  `signed_put_url/2`.

  `PUT /uploads/*path` writes the request body to local storage when the local
  adapter is active. When R2 (or any non-local adapter) is configured this
  endpoint returns 404; production uploads go directly to R2 via presigned PUT
  URLs.

  This endpoint is intentionally unauthenticated for local development only;
  it is not enabled for production deployments because production uses the R2
  adapter.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Storage

  @max_bytes 25 * 1024 * 1024

  def put(conn, %{"path" => segments}) when is_list(segments) do
    if Storage.adapter() == LanguageApp.Storage.Local do
      key = Enum.join(segments, "/")
      content_type = content_type(conn)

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

  defp content_type(conn) do
    case get_req_header(conn, "content-type") do
      [content_type | _] when content_type != "" -> content_type
      _ -> "application/octet-stream"
    end
  end
end
