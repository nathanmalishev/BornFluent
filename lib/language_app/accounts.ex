defmodule LanguageApp.Accounts do
  @moduledoc """
  Accounts context: username/password registration, authentication, and
  database-backed session tokens.

  There is no email address, confirmation, or password recovery in the MVP.
  Passwords are hashed with PBKDF2 (`pbkdf2_elixir`); see
  `LanguageApp.Accounts.User`.

  ## Session tokens

  Logging in creates a random session token. The raw token is placed in the
  signed session cookie (`:user_token`) while only its SHA-256 hash is stored in
  `users_tokens`. Tokens expire after 14 days and can be revoked individually
  by deleting the token (logout) or all at once for a user.

  ## Examples

      {:ok, user} = Accounts.register_user(%{"username" => "learner", "password" => "password123"})
      {:ok, user} = Accounts.authenticate_user("learner", "password123")
      {token, _} = Accounts.generate_user_session_token(user)
      {^user, _} = Accounts.get_user_by_session_token(token)
  """

  import Ecto.Query

  require Logger

  alias LanguageApp.Accounts.{Scope, User, UserToken}
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Terms

  @type session_token :: String.t()

  ## Registration / users

  @doc """
  Registers a new user from a map with string or atom keys.

  Accepted attributes: `username`, `password`, and optional
  `password_confirmation`. Returns `{:ok, %User{}}` or `{:error, changeset}`.
  """
  @spec register_user(map() | keyword()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Returns a changeset for the registration form (no hashing or uniqueness query).
  """
  @spec change_user_registration(User.t(), map()) :: Ecto.Changeset.t()
  def change_user_registration(%User{} = user \\ %User{}, attrs \\ %{}) do
    User.registration_changeset(user, attrs, validate_unique: false, hash_password: false)
  end

  @doc """
  Authenticates a user by username and password.

  Returns `{:ok, user}` on success or `:error` for any failure (unknown
  username, wrong password, or invalid input). The error does not distinguish
  between an unknown username and a bad password.
  """
  @spec authenticate_user(String.t(), String.t()) :: {:ok, User.t()} | :error
  def authenticate_user(username, password) when is_binary(username) and is_binary(password) do
    user = get_user_by_username(username)

    if User.valid_password?(user, password) do
      {:ok, user}
    else
      :error
    end
  end

  def authenticate_user(_, _) do
    User.valid_password?(nil, "")
    :error
  end

  @doc "Gets a user by integer id, or nil."
  @spec get_user(integer() | term()) :: User.t() | nil
  def get_user(id) when is_integer(id), do: Repo.get(User, id)
  def get_user(_), do: nil

  @doc "Gets a user by integer id, raising if not found."
  @spec get_user!(integer()) :: User.t()
  def get_user!(id), do: Repo.get!(User, id)

  @doc """
  Gets a user by username (case-insensitive, trimmed). Returns nil if unknown.
  """
  @spec get_user_by_username(String.t()) :: User.t() | nil
  def get_user_by_username(username) when is_binary(username) do
    Repo.get_by(User, username: username |> String.trim() |> String.downcase())
  end

  def get_user_by_username(_), do: nil

  @doc "Lists all users ordered by id."
  @spec list_users() :: [User.t()]
  def list_users do
    Repo.all(from u in User, order_by: u.id)
  end

  @doc """
  Updates a user's username. Returns `{:ok, user}` or `{:error, changeset}`.
  """
  @spec update_username(User.t(), map()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_username(%User{} = user, attrs) do
    user
    |> User.username_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Returns a changeset for the admin credit-balance form.
  """
  @spec change_user_credits(User.t(), map()) :: Ecto.Changeset.t()
  def change_user_credits(%User{} = user, attrs \\ %{}) do
    User.credits_changeset(user, attrs)
  end

  @doc """
  Sets a user's credit balance to an arbitrary non-negative integer.

  Accepts either an integer or a map/keyword with `:credits` (string or atom
  keys). Returns `{:ok, user}` or `{:error, changeset}`.
  """
  @spec update_credits(User.t(), integer() | map() | keyword()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_credits(%User{} = user, credits) when is_integer(credits) do
    update_credits(user, %{credits: credits})
  end

  def update_credits(%User{} = user, attrs) when is_list(attrs) do
    update_credits(user, Map.new(attrs))
  end

  def update_credits(%User{} = user, attrs) when is_map(attrs) do
    changeset = User.credits_changeset(user, attrs)

    if changeset.valid? do
      changeset
      |> Ecto.Changeset.force_change(:credits, Ecto.Changeset.get_field(changeset, :credits))
      |> Repo.update()
    else
      {:error, changeset}
    end
  end

  @doc """
  Records a user's acceptance of the current (or given) custom-story Terms of
  Service version.

  Returns `{:ok, %User{}}` or `{:error, changeset}`.
  """
  @spec accept_terms(User.t(), String.t()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def accept_terms(%User{} = user, version \\ Terms.current_version()) when is_binary(version) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    user
    |> User.terms_changeset(%{terms_accepted_at: now, terms_version: version})
    |> Repo.update()
  end

  @doc "True when the user has accepted the current custom-story terms version."
  @spec terms_accepted?(User.t() | nil) :: boolean()
  def terms_accepted?(%User{} = user), do: Terms.user_accepted?(user)
  def terms_accepted?(nil), do: false

  @doc """
  Permanently deletes a user account and all user-owned data in a single
  transaction.

  Authored custom stories are deleted first (their chapters, sentences, tokens,
  votes, progress, and reports cascade); deleting the user then cascades
  tokens, settings, progress, tags, listening data, sync revisions, custom
  story requests, practice attempts/results, votes, reports submitted by the
  user, and blocked-author rows. Shared dictionary entries, seed stories,
  media, and practice reference contours are not deleted.

  Returns `:ok` or `{:error, reason}` when the transaction cannot commit.
  """
  @spec delete_account(User.t()) :: :ok | {:error, term()}
  def delete_account(%User{id: user_id} = user) when is_integer(user_id) do
    result =
      Repo.transaction(fn ->
        Repo.delete_all(from s in Story, where: s.author_id == ^user_id)

        case Repo.delete(user) do
          {:ok, _deleted} -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    error ->
      Logger.error("Account deletion failed: #{inspect(error.__struct__)}")
      {:error, error}
  end

  def delete_account(_user), do: {:error, :invalid_user}

  ## Session tokens

  @doc """
  Records the timestamp of a successful login for the user.

  Called from `LanguageAppWeb.UserAuth.log_in_user/3`; updates only
  `last_login_at` so `updated_at` continues to reflect account changes.
  """
  @spec record_login(User.t()) :: :ok
  def record_login(%User{id: id}) when is_integer(id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.update_all(from(u in User, where: u.id == ^id), set: [last_login_at: now])

    :ok
  end

  @doc """
  Generates and persists a new session token for a user.

  Returns `{cookie_token, %UserToken{}}`. The cookie token is what should be
  stored in the session (`:user_token`); the database holds its hash.
  """
  @spec generate_user_session_token(User.t()) :: {session_token(), UserToken.t()}
  def generate_user_session_token(%User{} = user) do
    {cookie_token, token_struct} = UserToken.build_session_token(user)
    token_struct = Repo.insert!(token_struct)
    {cookie_token, token_struct}
  end

  @doc """
  Looks up the user for a session token.

  Returns `{user, token_inserted_at}` when the token exists, matches the
  "session" context, and has not expired; otherwise `nil`.
  """
  @spec get_user_by_session_token(session_token() | term()) :: {User.t(), DateTime.t()} | nil
  def get_user_by_session_token(token) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_session_token_query(token) do
      Repo.one(query)
    else
      _ -> nil
    end
  end

  def get_user_by_session_token(_), do: nil

  @doc """
  Deletes the session token matching the given cookie token. Idempotent.
  """
  @spec delete_user_session_token(session_token()) :: :ok
  def delete_user_session_token(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, raw} ->
        hashed_token = :crypto.hash(:sha256, raw)

        Repo.delete_all(
          from t in UserToken,
            where: t.token == ^hashed_token and t.context == "session"
        )

        :ok

      :error ->
        :ok
    end
  end

  def delete_user_session_token(_), do: :ok

  @doc "Deletes all session tokens for a user (logs out all devices)."
  @spec delete_all_user_session_tokens(integer()) :: :ok
  def delete_all_user_session_tokens(user_id) when is_integer(user_id) do
    Repo.delete_all(from t in UserToken, where: t.user_id == ^user_id and t.context == "session")

    :ok
  end

  ## Mobile bearer tokens

  @doc """
  Generates and persists a new mobile API bearer token for a user.

  Returns `{raw_token, %UserToken{}}`; the raw token is sent to the client and
  only its hash is stored in `users_tokens` with context `"mobile_api"`.
  """
  @spec generate_mobile_token(User.t()) :: {String.t(), UserToken.t()}
  def generate_mobile_token(%User{} = user) do
    {client_token, token_struct} = UserToken.build_mobile_token(user)
    token_struct = Repo.insert!(token_struct)
    {client_token, token_struct}
  end

  @doc """
  Looks up the user for a mobile bearer token (30-day validity).

  Returns `%User{}` when valid, otherwise `nil`.
  """
  @spec get_user_by_mobile_token(String.t() | term()) :: User.t() | nil
  def get_user_by_mobile_token(token) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_mobile_token_query(token) do
      Repo.one(query)
    else
      _ -> nil
    end
  end

  def get_user_by_mobile_token(_), do: nil

  @doc """
  Deletes the mobile bearer token matching the given raw token. Idempotent and
  scoped to `context: "mobile_api"` (never touches web session tokens).
  """
  @spec delete_mobile_token(String.t() | term()) :: :ok
  def delete_mobile_token(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, raw} ->
        hashed_token = :crypto.hash(:sha256, raw)

        Repo.delete_all(
          from t in UserToken,
            where: t.token == ^hashed_token and t.context == "mobile_api"
        )

        :ok

      :error ->
        :ok
    end
  end

  def delete_mobile_token(_), do: :ok

  @doc "Builds a scope struct for a user or nil (see `LanguageApp.Accounts.Scope`)."
  @spec scope_for_user(User.t() | nil) :: Scope.t() | nil
  def scope_for_user(user), do: Scope.for_user(user)
end
