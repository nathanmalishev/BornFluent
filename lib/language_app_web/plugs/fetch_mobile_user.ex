defmodule LanguageAppWeb.Plugs.FetchMobileUser do
  @moduledoc """
  Optional Bearer-token authentication for `/api/v1`.

  When a valid `Authorization: Bearer <raw>` header is present, assigns
  `:current_user`, `:current_scope`, and `:mobile_token`. Missing, malformed,
  expired, or unknown tokens never halt the request (public/optional-auth
  endpoints continued as guests).
  """
  import Plug.Conn

  alias LanguageApp.Accounts

  def init(opts), do: opts

  def call(conn, _opts) do
    conn =
      conn
      |> assign(:current_user, nil)
      |> assign(:current_scope, nil)
      |> assign(:mobile_token, nil)

    case bearer_token(conn) do
      nil ->
        conn

      token ->
        case Accounts.get_user_by_mobile_token(token) do
          %{} = user ->
            conn
            |> assign(:current_user, user)
            |> assign(:current_scope, Accounts.scope_for_user(user))
            |> assign(:mobile_token, token)

          _ ->
            conn
        end
    end
  end

  @doc "Extracts the raw bearer token from the `authorization` header, or nil."
  def bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      [header | _] when is_binary(header) ->
        case String.split(String.trim(header), ~r/\s+/, parts: 2) do
          [scheme, token] ->
            token = String.trim(token)

            if String.downcase(scheme) == "bearer" and token != "" do
              token
            end

          _ ->
            nil
        end

      _ ->
        nil
    end
  end
end
