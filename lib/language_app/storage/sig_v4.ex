defmodule LanguageApp.Storage.SigV4 do
  @moduledoc """
  Minimal AWS Signature Version 4 signer for Cloudflare R2 (S3-compatible API),
  implemented with `:crypto` and no external AWS dependency.

  Supports:

    * Query-string presigning (`presign_url/3`) for browser GET/PUT requests.
      The payload is signed as `UNSIGNED-PAYLOAD`.
    * Authorization-header signing (`sign_headers/5`) for server-side PUT/DELETE
      requests, including the SHA-256 payload hash.

  Both functions are pure and accept a `:now` DateTime and explicit credentials,
  so they can be tested deterministically without calling Cloudflare.

  ## AWS test vector

  The presigning implementation matches AWS's documented SigV4 query-parameter
  example (see `test/language_app/storage/sig_v4_test.exs`).
  """

  @algorithm "AWS4-HMAC-SHA256"
  @default_service "s3"

  @type opts :: [
          access_key_id: String.t(),
          secret_access_key: String.t(),
          region: String.t(),
          service: String.t(),
          now: DateTime.t(),
          expires_in: pos_integer(),
          headers: [{String.t(), String.t()}]
        ]

  @doc """
  Builds a presigned URL for `method` and `url`.

  `url` is an absolute URL. Required options: `:access_key_id`,
  `:secret_access_key`, `:region`, `:now` (a `DateTime`), and `:expires_in`
  (seconds). Optional:

    * `:service` - signing service name (default `"s3"`).
    * `:headers` - extra headers to sign, as `{name, value}` pairs. Only list
      headers the client will actually send (e.g. `content-type` for a PUT).
      `host` is always signed.

  Returns the URL with `X-Amz-Algorithm`, `X-Amz-Credential`, `X-Amz-Date`,
  `X-Amz-Expires`, `X-Amz-SignedHeaders`, and `X-Amz-Signature` query params.
  """
  @spec presign_url(String.t(), String.t(), opts()) :: String.t()
  def presign_url(method, url, opts) when is_binary(method) and is_binary(url) do
    method = String.upcase(method)
    uri = URI.parse(url)
    now = Keyword.fetch!(opts, :now)
    expires_in = Keyword.fetch!(opts, :expires_in)
    region = Keyword.fetch!(opts, :region)
    access_key_id = Keyword.fetch!(opts, :access_key_id)
    secret = Keyword.fetch!(opts, :secret_access_key)
    service = Keyword.get(opts, :service, @default_service)

    {amz_date, date} = timestamps(now)
    scope = credential_scope(date, region, service)
    host = host_header(uri)
    canonical_uri = canonical_uri(uri.path)

    headers =
      [{"host", host} | Keyword.get(opts, :headers, [])]
      |> normalize_headers()

    signed_headers = Enum.map_join(headers, ";", &elem(&1, 0))
    canonical_headers = encode_canonical_headers(headers)

    query_params = [
      {"X-Amz-Algorithm", @algorithm},
      {"X-Amz-Credential", "#{access_key_id}/#{scope}"},
      {"X-Amz-Date", amz_date},
      {"X-Amz-Expires", Integer.to_string(expires_in)},
      {"X-Amz-SignedHeaders", signed_headers}
    ]

    canonical_query = canonical_query(query_params)

    canonical_request =
      Enum.join(
        [
          method,
          canonical_uri,
          canonical_query,
          canonical_headers,
          signed_headers,
          "UNSIGNED-PAYLOAD"
        ],
        "\n"
      )

    string_to_sign = string_to_sign(amz_date, scope, canonical_request)
    signing_key = signing_key(secret, date, region, service)
    signature = hex_hmac(signing_key, string_to_sign)

    "#{scheme_and_host(uri)}#{canonical_uri}?#{canonical_query}&X-Amz-Signature=#{signature}"
  end

  @doc """
  Signs an HTTP request with an `Authorization: AWS4-HMAC-SHA256 ...` header.

  `headers` is a list of `{name, value}` headers the caller will send (for
  example `[{"content-type", "audio/mpeg"}]`). The returned list contains the
  caller's headers plus `authorization`, `x-amz-content-sha256`, and
  `x-amz-date`. `host` is signed but not included in the returned list because
  HTTP clients set it from the URL.

  Required options are the same as `presign_url/3` except `:expires_in` is
  ignored.
  """
  @spec sign_headers(String.t(), String.t(), [{String.t(), String.t()}], binary(), opts()) ::
          [{String.t(), String.t()}]
  def sign_headers(method, url, headers, payload, opts)
      when is_binary(method) and is_binary(url) and is_list(headers) and is_binary(payload) do
    method = String.upcase(method)
    uri = URI.parse(url)
    now = Keyword.fetch!(opts, :now)
    region = Keyword.fetch!(opts, :region)
    access_key_id = Keyword.fetch!(opts, :access_key_id)
    secret = Keyword.fetch!(opts, :secret_access_key)
    service = Keyword.get(opts, :service, @default_service)

    {amz_date, date} = timestamps(now)
    scope = credential_scope(date, region, service)
    host = host_header(uri)
    payload_hash = sha256_hex(payload)

    all_headers =
      [{"host", host}, {"x-amz-date", amz_date}, {"x-amz-content-sha256", payload_hash} | headers]
      |> normalize_headers()

    signed_headers = Enum.map_join(all_headers, ";", &elem(&1, 0))
    canonical_headers = encode_canonical_headers(all_headers)

    canonical_request =
      Enum.join(
        [
          method,
          canonical_uri(uri.path),
          canonical_query_from_uri(uri.query),
          canonical_headers,
          signed_headers,
          payload_hash
        ],
        "\n"
      )

    string_to_sign = string_to_sign(amz_date, scope, canonical_request)
    signing_key = signing_key(secret, date, region, service)
    signature = hex_hmac(signing_key, string_to_sign)

    authorization =
      "#{@algorithm} Credential=#{access_key_id}/#{scope}, " <>
        "SignedHeaders=#{signed_headers}, Signature=#{signature}"

    [
      {"authorization", authorization},
      {"x-amz-content-sha256", payload_hash},
      {"x-amz-date", amz_date}
      | headers
    ]
  end

  @doc "Returns `{amz_date, date}` strings (e.g. `{\"20130524T000000Z\", \"20130524\"}`)."
  @spec timestamps(DateTime.t()) :: {String.t(), String.t()}
  def timestamps(%DateTime{} = now) do
    utc = now |> DateTime.to_unix(:second) |> DateTime.from_unix!(:second)
    date = "#{utc.year}#{pad(utc.month)}#{pad(utc.day)}"
    {date <> "T#{pad(utc.hour)}#{pad(utc.minute)}#{pad(utc.second)}Z", date}
  end

  @doc "Percent-encodes a value using the SigV4 unreserved character set."
  @spec uri_encode(String.t()) :: String.t()
  def uri_encode(value) when is_binary(value) do
    URI.encode(value, &uri_encode_char?/1)
  end

  @doc "Returns the canonical URI for a raw (unencoded) path."
  @spec canonical_uri(String.t() | nil) :: String.t()
  def canonical_uri(nil), do: "/"

  def canonical_uri(path) when is_binary(path) do
    path = if String.starts_with?(path, "/"), do: path, else: "/" <> path

    path
    |> String.split("/")
    |> Enum.map_join("/", &uri_encode/1)
  end

  @doc "Builds a canonical (sorted, encoded) query string from `{key, value}` pairs."
  @spec canonical_query(Enumerable.t()) :: String.t()
  def canonical_query(params) do
    params
    |> Enum.map(fn {key, value} -> {uri_encode(to_string(key)), uri_encode(to_string(value))} end)
    |> Enum.sort()
    |> Enum.map_join("&", fn {key, value} -> "#{key}=#{value}" end)
  end

  defp canonical_query_from_uri(nil), do: ""
  defp canonical_query_from_uri(""), do: ""

  defp canonical_query_from_uri(query) do
    query
    |> URI.query_decoder()
    |> canonical_query()
  end

  defp credential_scope(date, region, service), do: "#{date}/#{region}/#{service}/aws4_request"

  defp string_to_sign(amz_date, scope, canonical_request) do
    Enum.join(
      [@algorithm, amz_date, scope, sha256_hex(canonical_request)],
      "\n"
    )
  end

  defp signing_key(secret, date, region, service) do
    ("AWS4" <> secret)
    |> hmac(date)
    |> hmac(region)
    |> hmac(service)
    |> hmac("aws4_request")
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp hex_hmac(key, data), do: key |> hmac(data) |> Base.encode16(case: :lower)
  defp sha256_hex(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp normalize_headers(headers) do
    headers
    |> Enum.map(fn {name, value} ->
      {name |> to_string() |> String.downcase() |> String.trim(),
       value |> to_string() |> String.trim() |> String.replace(~r/\s+/, " ")}
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp encode_canonical_headers(headers) do
    Enum.map_join(headers, "", fn {name, value} -> "#{name}:#{value}\n" end)
  end

  defp host_header(%URI{host: host, port: port, scheme: scheme}) do
    host = host || ""

    cond do
      is_nil(port) -> host
      scheme == "https" and port == 443 -> host
      scheme == "http" and port == 80 -> host
      true -> "#{host}:#{port}"
    end
  end

  defp scheme_and_host(%URI{scheme: scheme, host: host} = uri) do
    scheme = scheme || "https"
    "#{scheme}://#{host_header(uri) || host}"
  end

  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")

  defp uri_encode_char?(char) do
    char in ?A..?Z or char in ?a..?z or char in ?0..?9 or char in [?-, ?_, ?., ?~]
  end
end
