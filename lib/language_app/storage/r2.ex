defmodule LanguageApp.Storage.R2 do
  @moduledoc """
  Cloudflare R2 storage adapter (S3-compatible, private bucket).

  The bucket is private: URLs are never public. `signed_get_url/2` returns
  SigV4 presigned GET URLs whose signing timestamp is quantized to a cache
  window (default 24 hours) so repeated renders produce the same URL string
  and browsers can serve audio/covers from cache. `signed_put_url/2` returns
  short-lived single-use presigned PUT URLs (default TTL 1 hour). `put/3` and
  `delete/1` call the R2 S3 API directly with Req and SigV4-signed headers.

  Server-side uploads (`put/4`) store `cache-control: public, max-age=0,
  must-revalidate` metadata by default so replaceable keys are revalidated
  against their ETag instead of served stale. Override with the `:cache_control`
  option (for example `"public, max-age=31536000, immutable"` for
  content-versioned keys), or pass `cache_control: nil` to omit the header.

  Configuration (`config :language_app, LanguageApp.Storage, r2: [...]`):

    * `:account_id` - from `R2_ACCOUNT_ID`
    * `:bucket` - from `R2_BUCKET`
    * `:access_key_id` - from `R2_ACCESS_KEY_ID`
    * `:secret_access_key` - from `R2_SECRET_ACCESS_KEY`

  The endpoint is `https://<account_id>.r2.cloudflarestorage.com/<bucket>/<key>`
  and the signing region is `"auto"`. No public base URL is used.

  Tests should never hit the real R2 API; use the `:config` option on the
  adapter functions to supply fixed credentials and `:now` to fix the signing
  timestamp. All other functions raise a `RuntimeError` naming the missing env
  var when configuration is incomplete.
  """

  @behaviour LanguageApp.Storage

  alias LanguageApp.Storage
  alias LanguageApp.Storage.SigV4

  @region "auto"
  @service "s3"
  @default_expires_in 3600
  @default_cache_window 86_400
  @default_cache_control "public, max-age=0, must-revalidate"
  @max_presign_expires_in 604_800

  @impl true
  def signed_get_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    SigV4.presign_url("GET", url, sign_opts(cfg, stable_get_opts(opts), []))
  end

  @impl true
  def signed_put_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    validate_expires_in!(opts)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    headers =
      case Keyword.get(opts, :content_type) do
        nil -> []
        content_type when is_binary(content_type) -> [{"content-type", content_type}]
      end

    SigV4.presign_url("PUT", url, sign_opts(cfg, opts, headers))
  end

  @doc """
  Fetches object metadata with a SigV4-signed `HEAD` request without
  downloading the object body.

  Returns:

    * `{:ok, %{etag: String.t() | nil, content_length: integer() | nil}}`
    * `:missing` when R2 responds with HTTP 404
    * `{:error, reason}` for other HTTP or transport errors

  Accepts the same `:config` and `:now` options as the other R2 functions,
  plus `:req_options` (forwarded to `Req.head/2`, used by tests to inject a
  plug/test adapter). Never hits the network unless called without a test
  plug.
  """
  @spec head(String.t(), keyword()) ::
          {:ok, %{etag: String.t() | nil, content_length: integer() | nil}}
          | :missing
          | {:error, term()}
  def head(key, opts \\ []) when is_binary(key) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    headers = SigV4.sign_headers("HEAD", url, [], "", sign_opts(cfg, opts, []))

    req_options =
      Keyword.merge(
        [headers: headers, decode_body: false, retry: false],
        Keyword.get(opts, :req_options, [])
      )

    case Req.head(url, req_options) do
      {:ok, %Req.Response{status: 404}} ->
        :missing

      {:ok, %Req.Response{status: status} = response} when status in 200..299 ->
        etag = response |> Req.Response.get_header("etag") |> List.first()
        content_length = response |> Req.Response.get_header("content-length") |> List.first()

        {:ok,
         %{
           etag: normalize_header_value(etag),
           content_length: parse_content_length(content_length)
         }}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Returns true only when the object is present in R2 (HEAD succeeds).
  Missing objects or HEAD errors are treated as unavailable.
  """
  @spec exists?(String.t(), keyword()) :: boolean()
  def exists?(key, opts \\ []) when is_binary(key) do
    case head(key, opts) do
      {:ok, _meta} -> true
      _ -> false
    end
  end

  @impl true
  def put(key, binary, content_type \\ "application/octet-stream") do
    put(key, binary, content_type, [])
  end

  @doc """
  Fetches an object's body with a SigV4-signed `GET` request.

  Returns `{:ok, binary}`, `:missing` for HTTP 404, or `{:error, reason}` for
  other HTTP or transport errors. Accepts `:config`, `:now`, and `:req_options`
  (forwarded to `Req.get/2`).
  """
  @spec get(String.t(), keyword()) :: {:ok, binary()} | :missing | {:error, term()}
  def get(key, opts \\ []) when is_binary(key) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)
    headers = SigV4.sign_headers("GET", url, [], "", sign_opts(cfg, opts, []))

    req_options =
      Keyword.merge(
        [headers: headers, decode_body: false, retry: false],
        Keyword.get(opts, :req_options, [])
      )

    case Req.get(url, req_options) do
      {:ok, %Req.Response{status: 404}} ->
        :missing

      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Uploads `binary` to `key` with a SigV4-signed `PUT` request and the given
  `content-type` header.

  Options: `:config`, `:now`, and `:req_options` (forwarded to `Req.put/2`,
  used by tests to inject a plug/test adapter).
  """
  @spec put(String.t(), binary(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def put(key, binary, content_type, opts)
      when is_binary(binary) and is_binary(content_type) and is_list(opts) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    headers =
      [{"content-type", content_type} | cache_control_headers(opts)]
      |> then(&SigV4.sign_headers("PUT", url, &1, binary, sign_opts(cfg, opts, [])))

    req_options =
      Keyword.merge(
        [headers: headers, body: binary, decode_body: false, retry: false],
        Keyword.get(opts, :req_options, [])
      )

    case Req.put(url, req_options) do
      {:ok, %Req.Response{status: status}} when status in 200..299 ->
        {:ok, key}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def delete(key) do
    key = Storage.validate_key!(key)
    cfg = fetch_config([])
    url = object_url(cfg, key)

    headers =
      SigV4.sign_headers("DELETE", url, [], "", sign_opts(cfg, [], []))

    case Req.delete(url, headers: headers, decode_body: false, retry: false) do
      {:ok, %Req.Response{status: status}} when status in [200, 204, 404] ->
        :ok

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  def object_url(cfg, key) do
    "https://#{cfg.account_id}.r2.cloudflarestorage.com/#{cfg.bucket}/#{key}"
  end

  # Quantizes GET signing time to the start of a cache window (default: UTC
  # day) and extends the expiry to the end of that window plus the requested
  # TTL. Every `signed_get_url/2` call within the window returns the same URL
  # string, while the URL stays valid for at least `:expires_in` seconds after
  # it is issued. If the combined expiry would exceed R2's presigned-URL limit
  # (604800 seconds), it falls back to exact-time signing without shortening
  # the requested lifetime. Pass `cache_window: 0` to disable quantization.
  defp stable_get_opts(opts) do
    window = Keyword.get(opts, :cache_window, @default_cache_window)
    now = Keyword.get(opts, :now, DateTime.utc_now())
    expires_in = validate_expires_in!(opts)

    if is_integer(window) and window > 0 and window + expires_in <= @max_presign_expires_in do
      bucket_start =
        DateTime.from_unix!(Integer.floor_div(DateTime.to_unix(now), window) * window)

      opts
      |> Keyword.put(:now, bucket_start)
      |> Keyword.put(:expires_in, window + expires_in)
    else
      opts
      |> Keyword.put(:now, now)
      |> Keyword.put(:expires_in, expires_in)
    end
  end

  defp validate_expires_in!(opts) do
    expires_in = Keyword.get(opts, :expires_in, @default_expires_in)

    unless is_integer(expires_in) and expires_in > 0 and expires_in <= @max_presign_expires_in do
      raise ArgumentError,
            "expires_in must be an integer between 1 and #{@max_presign_expires_in}"
    end

    expires_in
  end

  defp cache_control_headers(opts) do
    case Keyword.get(opts, :cache_control, @default_cache_control) do
      value when is_binary(value) and value != "" -> [{"cache-control", value}]
      _other -> []
    end
  end

  defp sign_opts(cfg, opts, headers) do
    [
      access_key_id: cfg.access_key_id,
      secret_access_key: cfg.secret_access_key,
      region: @region,
      service: @service,
      now: Keyword.get(opts, :now, DateTime.utc_now()),
      expires_in: Keyword.get(opts, :expires_in, @default_expires_in),
      headers: headers
    ]
  end

  defp normalize_header_value(nil), do: nil

  defp normalize_header_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp parse_content_length(nil), do: nil

  defp parse_content_length(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {length, ""} when length >= 0 -> length
      _ -> nil
    end
  end

  defp fetch_config(opts) do
    raw = Keyword.get(opts, :config) || storage_config()[:r2] || []
    raw = Map.new(raw)

    %{
      account_id: fetch_required!(raw, :account_id, "R2_ACCOUNT_ID"),
      bucket: fetch_required!(raw, :bucket, "R2_BUCKET"),
      access_key_id: fetch_required!(raw, :access_key_id, "R2_ACCESS_KEY_ID"),
      secret_access_key: fetch_required!(raw, :secret_access_key, "R2_SECRET_ACCESS_KEY")
    }
  end

  defp storage_config do
    Application.get_env(:language_app, LanguageApp.Storage, [])
  end

  defp fetch_required!(map, key, env_name) do
    value = Map.get(map, key) || Map.get(map, Atom.to_string(key))

    if is_binary(value) and value != "" do
      value
    else
      raise "Cloudflare R2 storage is not configured: missing #{env_name}"
    end
  end
end
