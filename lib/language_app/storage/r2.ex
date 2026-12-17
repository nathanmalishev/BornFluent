defmodule LanguageApp.Storage.R2 do
  @moduledoc """
  Cloudflare R2 storage adapter (S3-compatible, private bucket).

  The bucket is private: URLs are never public. `signed_get_url/2` and
  `signed_put_url/2` return short-lived SigV4 presigned URLs (default TTL 1
  hour); `put/3` and `delete/1` call the R2 S3 API directly with Req and
  SigV4-signed headers.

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

  @impl true
  def signed_get_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    SigV4.presign_url("GET", url, sign_opts(cfg, opts, []))
  end

  @impl true
  def signed_put_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    cfg = fetch_config(opts)
    url = object_url(cfg, key)

    headers =
      case Keyword.get(opts, :content_type) do
        nil -> []
        content_type when is_binary(content_type) -> [{"content-type", content_type}]
      end

    SigV4.presign_url("PUT", url, sign_opts(cfg, opts, headers))
  end

  @impl true
  def put(key, binary, content_type \\ "application/octet-stream")
      when is_binary(binary) and is_binary(content_type) do
    key = Storage.validate_key!(key)
    cfg = fetch_config([])
    url = object_url(cfg, key)

    headers =
      SigV4.sign_headers(
        "PUT",
        url,
        [{"content-type", content_type}],
        binary,
        sign_opts(cfg, [], [])
      )

    case Req.put(url, headers: headers, body: binary, decode_body: false, retry: false) do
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
