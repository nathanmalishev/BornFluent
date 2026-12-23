defmodule LanguageApp.Storage.Local do
  @moduledoc """
  Local-disk storage adapter for development and test.

  Files are written under `priv/static/uploads` (configurable via
  `config :language_app, LanguageApp.Storage, local: [root: ..., url_prefix:
  ...]`). Files are never served as unauthenticated static assets:
  `signed_get_url/2` and `signed_put_url/2` return short-lived, HMAC-signed
  local URLs that are verified by `LanguageAppWeb.UploadController` on every
  GET/PUT request. This mirrors the private-bucket presigned URL behavior of
  the production R2 adapter, including default one-hour expiry and Range
  support for audio playback.

  Signatures cover the HTTP method, object key, expiry timestamp, and (for
  PUT) an optional signed `content-type`. The signing secret defaults to the
  endpoint `secret_key_base` and can be overridden with
  `config :language_app, LanguageApp.Storage, local: [secret: ...]`.

  Local server-side `put/3` and `delete/1` operate directly on disk.
  """
  @behaviour LanguageApp.Storage

  alias LanguageApp.Storage
  alias LanguageApp.Storage.SigV4

  @default_url_prefix "/uploads"
  @default_expires_in 3600
  @default_cache_window 86_400

  @impl true
  def signed_get_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    signed_url("GET", key, opts)
  end

  @impl true
  def signed_put_url(key, opts \\ []) do
    key = Storage.validate_key!(key)
    signed_url("PUT", key, opts)
  end

  @impl true
  def put(key, binary, _content_type \\ "application/octet-stream") when is_binary(binary) do
    key = Storage.validate_key!(key)
    path = path_for(key)
    File.mkdir_p!(Path.dirname(path))

    tmp_path = path <> ".tmp-" <> Integer.to_string(System.unique_integer([:positive]))

    case File.write(tmp_path, binary) do
      :ok ->
        case File.rename(tmp_path, path) do
          :ok ->
            {:ok, key}

          {:error, reason} ->
            File.rm(tmp_path)
            {:error, reason}
        end

      {:error, reason} ->
        File.rm(tmp_path)
        {:error, reason}
    end
  end

  @impl true
  def delete(key) do
    key = Storage.validate_key!(key)

    case File.rm(path_for(key)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Returns whether the local object file exists on disk."
  @spec file_exists?(String.t()) :: boolean()
  def file_exists?(key) do
    key = Storage.validate_key!(key)
    File.exists?(path_for(key))
  end

  @doc """
  Verifies a signed local URL for `method` and `key`.

  Returns `{:ok, normalized_key}` when the signature is valid and has not
  expired, otherwise `{:error, reason}` where `reason` is one of
  `:invalid_signature`, `:expired`, or `:invalid_content_type`.

  Options:

    * `:now` - `DateTime` used for expiry checks (defaults to `DateTime.utc_now/0`).
    * `:content_type` - actual `content-type` header of a PUT request. When the
      signed URL includes `content_type`, the request must match it.
    * `:secret` - signing secret override (defaults to configured local secret
      or the endpoint `secret_key_base`).
  """
  @spec verify(String.t(), String.t(), map(), keyword()) ::
          {:ok, String.t()} | {:error, :invalid_signature | :expired | :invalid_content_type}
  def verify(method, key, params, opts \\ []) when is_binary(method) and is_map(params) do
    key = Storage.validate_key!(key)
    method = String.upcase(method)

    with expires_str when is_binary(expires_str) <- param(params, "expires"),
         {expires_at, ""} when expires_at > 0 <- Integer.parse(expires_str),
         signature when is_binary(signature) <- param(params, "signature") do
      now = Keyword.get(opts, :now, DateTime.utc_now())

      cond do
        DateTime.to_unix(now) > expires_at ->
          {:error, :expired}

        true ->
          signed_content_type = param(params, "content_type")

          expected =
            sign(method, key, expires_at, signed_content_type, signing_secret(opts))

          if secure_compare(expected, signature) do
            with :ok <- verify_content_type(signed_content_type, opts) do
              {:ok, key}
            end
          else
            {:error, :invalid_signature}
          end
      end
    else
      _ -> {:error, :invalid_signature}
    end
  end

  @doc "Returns the configured absolute storage root directory."
  @spec root() :: String.t()
  def root do
    local_config()
    |> Keyword.get_lazy(:root, fn -> Application.app_dir(:language_app, "priv/static/uploads") end)
  end

  @doc "Returns the URL prefix under which local files are served."
  @spec url_prefix() :: String.t()
  def url_prefix do
    local_config()
    |> Keyword.get(:url_prefix, @default_url_prefix)
    |> String.trim_trailing("/")
  end

  @doc "Returns the absolute filesystem path for an object key."
  @spec path_for(String.t()) :: String.t()
  def path_for(key) do
    Path.join(root(), Storage.validate_key!(key))
  end

  @doc "Ensures the local storage root directory exists."
  @spec ensure_root!() :: :ok
  def ensure_root! do
    File.mkdir_p!(root())
    :ok
  end

  defp signed_url(method, key, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    expires_in = Keyword.get(opts, :expires_in, @default_expires_in)

    unless is_integer(expires_in) and expires_in > 0 do
      raise ArgumentError, "expires_in must be a positive integer"
    end

    expires_at = expires_at(method, now, expires_in, opts)
    content_type = if method == "PUT", do: Keyword.get(opts, :content_type)

    signature =
      sign(method, key, expires_at, content_type, signing_secret(opts))

    query =
      [{"expires", Integer.to_string(expires_at)}, {"signature", signature}]
      |> maybe_put_content_type(content_type)

    local_url(key) <> "?" <> URI.encode_query(query)
  end

  # GET URLs quantize their expiry to the end of a cache window (default: UTC
  # day) so every render within the window produces the same URL string and
  # browsers can cache media; the expiry also includes `expires_in`
  # so the URL stays valid for that long after issuance. PUT URLs are always
  # short-lived from the exact issue time. Pass `cache_window: 0` to disable.
  defp expires_at("GET", %DateTime{} = now, expires_in, opts) do
    window = Keyword.get(opts, :cache_window, @default_cache_window)

    if is_integer(window) and window > 0 do
      bucket_end = (Integer.floor_div(DateTime.to_unix(now), window) + 1) * window
      bucket_end + expires_in
    else
      DateTime.to_unix(now) + expires_in
    end
  end

  defp expires_at(_method, %DateTime{} = now, expires_in, _opts) do
    DateTime.to_unix(now) + expires_in
  end

  defp maybe_put_content_type(query, content_type) when is_binary(content_type) do
    query ++ [{"content_type", content_type}]
  end

  defp maybe_put_content_type(query, _content_type), do: query

  defp param(params, "expires"), do: Map.get(params, "expires") || Map.get(params, :expires)

  defp param(params, "signature") do
    Map.get(params, "signature") || Map.get(params, :signature)
  end

  defp param(params, "content_type") do
    Map.get(params, "content_type") || Map.get(params, :content_type)
  end

  defp verify_content_type(nil, _opts), do: :ok

  defp verify_content_type(signed_content_type, opts) do
    actual = opts |> Keyword.get(:content_type) |> normalize_content_type()

    if actual == normalize_content_type(signed_content_type) do
      :ok
    else
      {:error, :invalid_content_type}
    end
  end

  defp normalize_content_type(nil), do: nil

  defp normalize_content_type(value) when is_binary(value),
    do: String.trim(value) |> String.downcase()

  defp sign(method, key, expires_at, content_type, secret) do
    payload =
      Enum.join(
        [
          "local-storage-v1",
          method,
          key,
          Integer.to_string(expires_at),
          content_type || ""
        ],
        "\n"
      )

    :crypto.mac(:hmac, :sha256, secret, payload)
    |> Base.encode16(case: :lower)
  end

  defp secure_compare(left, right) when is_binary(left) and is_binary(right) do
    byte_size(left) == byte_size(right) and Plug.Crypto.secure_compare(left, right)
  end

  defp secure_compare(_left, _right), do: false

  defp signing_secret(opts) do
    opts[:secret] || local_config()[:secret] || endpoint_secret!()
  end

  defp endpoint_secret! do
    case Application.get_env(:language_app, LanguageAppWeb.Endpoint, [])[:secret_key_base] do
      secret when is_binary(secret) and secret != "" -> secret
      _ -> raise "local storage signing secret is not configured"
    end
  end

  defp local_url(key) do
    encoded_key =
      key
      |> String.split("/")
      |> Enum.map_join("/", &SigV4.uri_encode/1)

    url_prefix() <> "/" <> encoded_key
  end

  defp local_config do
    Application.get_env(:language_app, LanguageApp.Storage, [])
    |> Keyword.get(:local, [])
  end
end
