defmodule LanguageApp.Storage do
  @moduledoc """
  Object storage abstraction for story media (cover images, chapter/sentence
  audio) and user uploads.

  The adapter is selected with `config :language_app, LanguageApp.Storage,
  adapter: Module`. Development and test use `LanguageApp.Storage.Local`
  (files on disk under `priv/static/uploads`, served through short-lived
  HMAC-signed `/uploads/...?expires=...&signature=...` URLs). Production uses
  `LanguageApp.Storage.R2` (Cloudflare R2, private bucket, short-lived
  SigV4 presigned URLs).

  All keys are relative object keys such as `"covers/hsk1-hello.jpg"` or
  `"audio/story-12/chapter-1.mp3"`. Keys must not start with `/` or contain
  `..`, empty segments, backslashes, or control characters.

  ## API

    * `signed_get_url(key, opts \\\\ [])` - returns a URL a browser can GET
      (HMAC-signed local URL in dev/test; SigV4 presigned URL in production).
    * `signed_put_url(key, opts \\\\ [])` - returns a URL that accepts a PUT for
      direct uploads (signed local upload endpoint in dev/test; presigned PUT
      URL in production).
    * `put(key, binary, content_type \\\\ "application/octet-stream")` -
      server-side upload. Returns `{:ok, key}` or `{:error, reason}`.
    * `delete(key)` - deletes an object. Idempotent: deleting a missing object
      returns `:ok`.

  Common options:

    * `:expires_in` - minimum presigned URL lifetime in seconds (default 3600).
    * `:now` - `DateTime` used for signing (for deterministic tests).
    * `:content_type` - content type to sign into a presigned PUT URL (R2 and
      local adapter).
    * `:cache_window` - for GET URLs, quantizes the signing time / expiry to a
      bucket of this many seconds (default 86400, i.e. a UTC day) so repeated
      renders within the window return the same URL and browsers can cache the
      object. The URL stays valid for `window + :expires_in` seconds from the
      start of the window. Pass `0` to disable quantization.
  """

  @type key :: String.t()
  @type url :: String.t()

  @callback signed_get_url(key(), keyword()) :: url()
  @callback signed_put_url(key(), keyword()) :: url()
  @callback put(key(), binary(), String.t()) :: {:ok, key()} | {:error, term()}
  @callback delete(key()) :: :ok | {:error, term()}

  @doc "Returns the configured storage adapter module."
  @spec adapter() :: module()
  def adapter do
    :language_app
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:adapter, LanguageApp.Storage.Local)
  end

  @doc "Returns the raw configuration keyword list for `LanguageApp.Storage`."
  @spec config() :: keyword()
  def config do
    Application.get_env(:language_app, __MODULE__, [])
  end

  @doc """
  Returns a GET URL for an object key.

  See the module documentation for options. Raises `ArgumentError` for invalid
  keys and `RuntimeError` when production R2 configuration is missing.
  """
  @spec signed_get_url(key(), keyword()) :: url()
  def signed_get_url(key, opts \\ []) do
    key = validate_key!(key)
    adapter().signed_get_url(key, opts)
  end

  @doc """
  Optional object metadata lookup used by the public media HEAD route.

  Delegates to an adapter `head/2` when available (`LanguageApp.Storage.R2`
  implements it). Returns `{:ok, %{etag: ..., content_length: ...}}`,
  `:missing`, `{:error, reason}`, or `{:error, :unsupported}` when the adapter
  does not implement `head/2`.
  """
  @spec head(key(), keyword()) ::
          {:ok, %{etag: term(), content_length: term()}}
          | :missing
          | {:error, term()}
  def head(key, opts \\ []) do
    key = validate_key!(key)
    adapter = adapter()

    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :head, 2) do
      adapter.head(key, opts)
    else
      {:error, :unsupported}
    end
  end

  @doc """
  Returns a PUT URL for direct uploads to an object key.

  For R2, pass `content_type: "image/jpeg"` to sign the `content-type` header
  if the uploader will send it.
  """
  @spec signed_put_url(key(), keyword()) :: url()
  def signed_put_url(key, opts \\ []) do
    key = validate_key!(key)
    adapter().signed_put_url(key, opts)
  end

  @doc """
  Uploads `binary` to `key` from the server. Returns `{:ok, key}` or
  `{:error, reason}`.
  """
  @spec put(key(), binary(), String.t()) :: {:ok, key()} | {:error, term()}
  def put(key, binary, content_type \\ "application/octet-stream")
      when is_binary(binary) and is_binary(content_type) do
    key = validate_key!(key)
    adapter().put(key, binary, content_type)
  end

  @doc "Deletes the object at `key`. Idempotent (`:ok` when already absent)."
  @spec delete(key()) :: :ok | {:error, term()}
  def delete(key) do
    key = validate_key!(key)
    adapter().delete(key)
  end

  @doc """
  Returns whether an object exists in configured storage.

  Adapters may implement `exists?/2` (R2 verifies with a HEAD request). Adapters
  without that capability (local dev/test fixtures) are treated as available.
  """
  @spec exists?(key(), keyword()) :: boolean()
  def exists?(key, opts \\ []) do
    key = validate_key!(key)
    adapter = adapter()

    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :exists?, 2) do
      adapter.exists?(key, opts) == true
    else
      true
    end
  end

  @doc """
  Validates and normalizes an object key.

  Leading slashes are stripped; the key must be non-empty, at most 1024 bytes,
  and must not contain empty segments (`//`), `.` or `..` segments, backslashes,
  NUL bytes, or other control characters. Raises `ArgumentError` otherwise.
  """
  @spec validate_key!(term()) :: key()
  def validate_key!(key) when is_binary(key) do
    normalized = String.trim_leading(key, "/")

    cond do
      normalized == "" ->
        raise ArgumentError, "storage key must not be empty"

      byte_size(normalized) > 1024 ->
        raise ArgumentError, "storage key is too long (max 1024 bytes)"

      String.contains?(normalized, ["\\", <<0>>]) or
          String.match?(normalized, ~r/[\x00-\x1f\x7f]/) ->
        raise ArgumentError, "storage key contains invalid characters"

      normalized
      |> String.split("/")
      |> Enum.any?(&(&1 in ["", ".", ".."])) ->
        raise ArgumentError, "storage key contains an invalid path segment"

      true ->
        normalized
    end
  end

  def validate_key!(_) do
    raise ArgumentError, "storage key must be a string"
  end
end
