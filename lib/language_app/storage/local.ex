defmodule LanguageApp.Storage.Local do
  @moduledoc """
  Local-disk storage adapter for development and test.

  Files are written under `priv/static/uploads` (configurable via
  `config :language_app, LanguageApp.Storage, local: [root: ..., url_prefix:
  ...]`). The endpoint serves files at `/uploads/*path` using `Plug.Static`
  (which supports HTTP Range requests for audio). Local PUT uploads are accepted
  by `LanguageAppWeb.UploadController` at `PUT /uploads/*path` when this adapter
  is active.

  Paths returned by `signed_get_url/2` and `signed_put_url/2` are plain local
  URLs (`/uploads/<key>`); they are not authenticated and are only intended for
  local development/test.
  """
  @behaviour LanguageApp.Storage

  alias LanguageApp.Storage
  alias LanguageApp.Storage.SigV4

  @default_url_prefix "/uploads"

  @impl true
  def signed_get_url(key, _opts \\ []) do
    local_url(Storage.validate_key!(key))
  end

  @impl true
  def signed_put_url(key, _opts \\ []) do
    local_url(Storage.validate_key!(key))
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
