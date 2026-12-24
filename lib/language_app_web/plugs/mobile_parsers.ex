defmodule LanguageAppWeb.Plugs.MobileParsers do
  @moduledoc """
  Wraps `Plug.Parsers` so `/api/v1` requests get mobile JSON error envelopes for
  parser failures and API-specific body limits (JSON/urlencoded ~1 MB,
  multipart 16 MB).

  Non-API requests keep the endpoint's existing parser behavior/limits.
  """
  import Plug.Conn

  alias LanguageAppWeb.Plugs.MobileCORS

  @api_json_limit 1_048_576
  @api_multipart_limit 16 * 1024 * 1024
  @api_urlencoded_limit 1_048_576

  def init(opts), do: opts

  def call(conn, opts) do
    if String.starts_with?(conn.request_path, "/api/v1") do
      parsed_opts = Plug.Parsers.init(mobile_opts(opts))

      try do
        Plug.Parsers.call(conn, parsed_opts)
      rescue
        e in Plug.Conn.InvalidQueryError ->
          status = invalid_query_status(e)

          code = if status == 414, do: "payload_too_large", else: "invalid_request"

          message =
            if status == 414, do: "Query string is too large.", else: "Invalid query string."

          parser_error(conn, status, code, message)

        _e in Plug.Parsers.RequestTooLargeError ->
          parser_error(conn, 413, "payload_too_large", "Request body is too large.")

        _e in Plug.Parsers.ParseError ->
          {code, message} = parse_error_details(conn)
          parser_error(conn, 400, code, message)

        _e in Plug.Parsers.BadEncodingError ->
          parser_error(conn, 400, "invalid_request", "Invalid request encoding.")

        e in Plug.Parsers.UnsupportedMediaTypeError ->
          parser_error(conn, 415, "invalid_request", Exception.message(e))
      end
    else
      Plug.Parsers.call(conn, Plug.Parsers.init(opts))
    end
  end

  defp mobile_opts(opts) do
    Keyword.put(opts, :parsers, [
      {:urlencoded, length: @api_urlencoded_limit},
      {:multipart, length: @api_multipart_limit},
      {:json, length: @api_json_limit}
    ])
  end

  defp invalid_query_status(%{plug_status: status}) when status in [400, 414], do: status
  defp invalid_query_status(_exception), do: 400

  defp parse_error_details(conn) do
    content_type =
      case get_req_header(conn, "content-type") do
        [value | _] -> String.downcase(value)
        _ -> ""
      end

    if String.starts_with?(content_type, "application/json") or
         String.ends_with?(
           String.split(content_type, ";", parts: 2) |> hd() |> String.trim(),
           "+json"
         ) do
      {"invalid_json", "Malformed JSON request body."}
    else
      {"invalid_request", "Malformed request body."}
    end
  end

  defp parser_error(conn, status, code, message) do
    body = Jason.encode!(%{error: %{code: code, message: message}})

    conn
    |> MobileCORS.put_cors_headers()
    |> put_resp_header("content-type", "application/json; charset=utf-8")
    |> send_resp(status, body)
    |> halt()
  end
end
