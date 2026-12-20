defmodule LanguageApp.StorageStub do
  @moduledoc false
  @behaviour LanguageApp.Storage

  @impl true
  def signed_get_url(key, _opts \\ []), do: "https://stub.test/#{key}"

  @impl true
  def signed_put_url(key, _opts \\ []), do: "https://stub.test/#{key}"

  @impl true
  def put(key, _binary, _content_type \\ "application/octet-stream"), do: {:ok, key}

  @impl true
  def delete(_key), do: :ok

  def exists?(key, _opts \\ []) do
    key not in Application.get_env(:language_app, :storage_stub_missing, [])
  end
end
