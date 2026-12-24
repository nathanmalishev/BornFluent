defmodule LanguageApp.Accounts.UserToken do
  @moduledoc """
  A database-backed session token for a user.

  Tokens are stored hashed (SHA-256 of the random bytes) so a read-only database
  leak does not reveal usable session cookies. The raw token is only stored in
  the signed Phoenix session cookie. Session tokens expire after 14 days.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias LanguageApp.Accounts.UserToken

  @hash_algorithm :sha256
  @rand_size 32
  @session_validity_in_days 14
  @mobile_validity_in_days 30
  @mobile_context "mobile_api"

  @type t :: %__MODULE__{}

  schema "users_tokens" do
    field :token, :binary
    field :context, :string

    belongs_to :user, LanguageApp.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "Changeset for inserting a token."
  def changeset(token, attrs) do
    token
    |> cast(attrs, [:token, :context])
    |> validate_required([:token, :context])
    |> unique_constraint([:context, :token])
  end

  @doc """
  Builds a random session token for a user.

  Returns `{cookie_token, token_struct}` where `cookie_token` is the URL-safe
  base64 string stored in the session cookie and `token_struct` holds the
  SHA-256 hash persisted in the database.

  The user struct may carry a virtual `authenticated_at` field; if present it
  is stored with the token.
  """
  def build_session_token(%{id: user_id}) do
    raw = :crypto.strong_rand_bytes(@rand_size)
    cookie_token = Base.url_encode64(raw, padding: false)
    hashed_token = :crypto.hash(@hash_algorithm, raw)

    token_struct = %UserToken{
      token: hashed_token,
      context: "session",
      user_id: user_id
    }

    {cookie_token, token_struct}
  end

  @doc """
  Returns an Ecto query for a valid session token, selecting `{user, inserted_at}`.

  Invalid, unknown, or expired tokens return `:error`.
  """
  def verify_session_token_query(cookie_token) when is_binary(cookie_token) do
    case Base.url_decode64(cookie_token, padding: false) do
      {:ok, raw} ->
        hashed_token = :crypto.hash(@hash_algorithm, raw)
        cutoff = DateTime.add(DateTime.utc_now(), -@session_validity_in_days * 86_400, :second)

        query =
          from token in UserToken,
            join: user in assoc(token, :user),
            where:
              token.token == ^hashed_token and token.context == "session" and
                token.inserted_at > ^cutoff,
            select: {user, token.inserted_at}

        {:ok, query}

      :error ->
        :error
    end
  end

  def verify_session_token_query(_), do: :error

  @doc "Returns the number of days a session token remains valid."
  def session_validity_in_days, do: @session_validity_in_days

  @doc "Returns the token context used for mobile bearer tokens."
  def mobile_context, do: @mobile_context

  @doc """
  Builds a random bearer token for the mobile API.

  Returns `{raw_token, token_struct}` where the client keeps `raw_token` and
  only its SHA-256 hash is persisted (`context: "mobile_api"`).
  """
  def build_mobile_token(%{id: user_id}) do
    raw = :crypto.strong_rand_bytes(@rand_size)
    client_token = Base.url_encode64(raw, padding: false)
    hashed_token = :crypto.hash(@hash_algorithm, raw)

    token_struct = %UserToken{
      token: hashed_token,
      context: @mobile_context,
      user_id: user_id
    }

    {client_token, token_struct}
  end

  @doc """
  Returns an Ecto query for a valid mobile bearer token, selecting the user.

  Invalid, unknown, or expired tokens return `:error`. Tokens are valid for 30
  days.
  """
  def verify_mobile_token_query(client_token) when is_binary(client_token) do
    case Base.url_decode64(client_token, padding: false) do
      {:ok, raw} ->
        hashed_token = :crypto.hash(@hash_algorithm, raw)
        cutoff = DateTime.add(DateTime.utc_now(), -@mobile_validity_in_days * 86_400, :second)

        query =
          from token in UserToken,
            join: user in assoc(token, :user),
            where:
              token.token == ^hashed_token and token.context == @mobile_context and
                token.inserted_at > ^cutoff,
            select: user

        {:ok, query}

      :error ->
        :error
    end
  end

  def verify_mobile_token_query(_), do: :error

  @doc "Returns the number of days a mobile bearer token remains valid."
  def mobile_validity_in_days, do: @mobile_validity_in_days
end
