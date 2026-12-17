defmodule LanguageApp.Storage.R2LiveTest do
  @moduledoc """
  Opt-in live integration test for the Cloudflare R2 adapter.

  Default `mix test` excludes this module (`@moduletag :live_r2`) so the suite
  never needs credentials or network access. To exercise a real private bucket:

      R2_LIVE_TEST=1 R2_ACCOUNT_ID=... R2_BUCKET=... \
        R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=... \
        mix test test/language_app/storage/r2_live_test.exs

  It verifies server-side put/delete, presigned GET, and presigned PUT against
  the live R2 S3 API.
  """
  use ExUnit.Case, async: false

  alias LanguageApp.Storage
  alias LanguageApp.Storage.R2

  @moduletag :live_r2
  @moduletag timeout: 120_000

  @required_env ~w(R2_ACCOUNT_ID R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY)

  setup do
    missing = Enum.filter(@required_env, &(System.get_env(&1) in [nil, ""]))

    if missing != [] do
      flunk("Live R2 test requires environment variables: #{Enum.join(missing, ", ")}")
    end

    config = %{
      account_id: System.fetch_env!("R2_ACCOUNT_ID"),
      bucket: System.fetch_env!("R2_BUCKET"),
      access_key_id: System.fetch_env!("R2_ACCESS_KEY_ID"),
      secret_access_key: System.fetch_env!("R2_SECRET_ACCESS_KEY")
    }

    old_config = Application.get_env(:language_app, Storage)

    Application.put_env(:language_app, Storage, adapter: R2, r2: config)

    prefix = "live-test/#{System.unique_integer([:positive, :monotonic])}"
    server_key = "#{prefix}/server-put.txt"
    presigned_key = "#{prefix}/presigned-put.txt"

    on_exit(fn ->
      try do
        _ = R2.delete(server_key)
        _ = R2.delete(presigned_key)
      after
        Application.put_env(:language_app, Storage, old_config)
      end
    end)

    %{config: config, server_key: server_key, presigned_key: presigned_key}
  end

  test "server put/delete and presigned GET/PUT work against a live R2 bucket", %{
    server_key: server_key,
    presigned_key: presigned_key
  } do
    server_body = "live r2 server put #{System.os_time(:millisecond)}"
    assert {:ok, ^server_key} = Storage.put(server_key, server_body, "text/plain")

    assert {:ok, %{etag: etag, content_length: content_length}} = R2.head(server_key)
    assert is_binary(etag)
    assert content_length == byte_size(server_body)

    get_url = Storage.signed_get_url(server_key, expires_in: 120)

    assert {:ok, %Req.Response{status: 200, body: ^server_body}} =
             Req.get(get_url, decode_body: false, retry: false)

    presigned_body = "live r2 presigned put #{System.os_time(:millisecond)}"

    put_url =
      Storage.signed_put_url(presigned_key,
        expires_in: 120,
        content_type: "text/plain"
      )

    assert {:ok, %Req.Response{status: put_status}} =
             Req.put(put_url,
               body: presigned_body,
               headers: [{"content-type", "text/plain"}],
               decode_body: false,
               retry: false
             )

    assert put_status in 200..299

    presigned_get_url = Storage.signed_get_url(presigned_key, expires_in: 120)

    assert {:ok, %Req.Response{status: 200, body: ^presigned_body}} =
             Req.get(presigned_get_url, decode_body: false, retry: false)

    assert Storage.delete(server_key) == :ok
    assert Storage.delete(presigned_key) == :ok
    assert R2.head(server_key) == :missing

    assert {:error, %Req.Response{status: 404}} =
             Req.get(get_url, decode_body: false, retry: false)
  end
end
