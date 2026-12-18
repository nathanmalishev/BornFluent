defmodule LanguageApp.Turnstile do
  @moduledoc """
  Cloudflare Turnstile configuration and server-side verification.

  The registration form renders a Turnstile widget using `site_key/0`. On
  submit, `verify/2` validates the `cf-turnstile-response` token against
  Cloudflare's `siteverify` endpoint using `Req`.

  Configuration lives under `config :language_app, :turnstile`:

    * `:site_key` - public Turnstile site key rendered on the form
    * `:secret_key` - private Turnstile secret key used for verification
    * `:verify` - set to `false` to bypass verification (test only)
    * `:verify_url` - optional override of the Cloudflare verification URL
    * `:http_client` - optional 2-arity function used for verification requests
      (mainly for tests)

  Production requires `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY` (see
  `config/runtime.exs`). Development defaults to Cloudflare's always-pass test
  keys.
  """

  require Logger

  @default_verify_url "https://challenges.cloudflare.com/turnstile/v0/siteverify"
  @timeout_ms 5_000

  @doc "Returns the configured public Turnstile site key (or an empty string)."
  @spec site_key() :: String.t()
  def site_key do
    config() |> Keyword.get(:site_key) |> normalize_string()
  end

  @doc "Returns true when both the site key and secret key are configured."
  @spec enabled?() :: boolean()
  def enabled?, do: site_key() != "" and secret_key() != ""

  @doc """
  Verifies a Turnstile response token for the given client IP.

  Returns `:ok` on success, or `{:error, reason}` where `reason` is one of
  `:missing_token`, `:not_configured`, `:verification_failed`,
  `:unexpected_response`, or `:request_failed`.
  """
  @spec verify(String.t() | nil, String.t() | nil) :: :ok | {:error, atom()}
  def verify(token, remote_ip \\ nil) do
    cond do
      not verify?() ->
        :ok

      not valid_token?(token) ->
        {:error, :missing_token}

      not enabled?() ->
        {:error, :not_configured}

      true ->
        verify_with_cloudflare(token, remote_ip)
    end
  end

  defp verify_with_cloudflare(token, remote_ip) do
    url = Keyword.get(config(), :verify_url) || @default_verify_url
    http_client = Keyword.get(config(), :http_client) || (&Req.post/2)

    form =
      [secret: secret_key(), response: token]
      |> maybe_put_remote_ip(remote_ip)

    case http_client.(url, form: form, receive_timeout: @timeout_ms) do
      {:ok, %{status: 200, body: %{"success" => true}}} ->
        :ok

      {:ok, %{status: 200, body: %{"success" => false} = body}} ->
        Logger.warning(
          "Turnstile verification failed: #{inspect(Map.get(body, "error-codes", []))}"
        )

        {:error, :verification_failed}

      {:ok, %{status: status}} ->
        Logger.warning("Turnstile verification returned HTTP #{inspect(status)}")
        {:error, :unexpected_response}

      {:error, reason} ->
        Logger.warning("Turnstile verification request failed: #{inspect(reason)}")
        {:error, :request_failed}
    end
  end

  defp config do
    Application.get_env(:language_app, :turnstile, [])
  end

  defp verify?, do: Keyword.get(config(), :verify, true)

  defp secret_key do
    config() |> Keyword.get(:secret_key) |> normalize_string()
  end

  defp valid_token?(token) when is_binary(token), do: String.trim(token) != ""
  defp valid_token?(_token), do: false

  defp maybe_put_remote_ip(form, remote_ip) when is_binary(remote_ip) do
    trimmed = String.trim(remote_ip)

    if trimmed == "" or trimmed == "unknown" do
      form
    else
      Keyword.put(form, :remoteip, trimmed)
    end
  end

  defp maybe_put_remote_ip(form, _remote_ip), do: form

  defp normalize_string(value) when is_binary(value), do: String.trim(value)
  defp normalize_string(_value), do: ""
end
