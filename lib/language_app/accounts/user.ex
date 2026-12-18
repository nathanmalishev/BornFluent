defmodule LanguageApp.Accounts.User do
  @moduledoc """
  A registered learner account.

  Accounts use a username + password only (no email for the MVP). Passwords are
  never stored in plaintext: `hashed_password` holds a PBKDF2 hash produced by
  `Pbkdf2.hash_pwd_salt/1`. Usernames are stored lowercased and are unique.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @username_min 3
  @username_max 30
  @password_min 8
  @password_max 128
  @signup_credits 150

  @type t :: %__MODULE__{}

  schema "users" do
    field :username, :string
    field :password, :string, virtual: true, redact: true
    field :password_confirmation, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :last_login_at, :utc_datetime
    field :terms_accepted_at, :utc_datetime
    field :terms_version, :string
    field :credits, :integer, default: 150

    has_many :tokens, LanguageApp.Accounts.UserToken

    timestamps(type: :utc_datetime)
  end

  @doc """
  A changeset for registering a new user.

  Options:

    * `:validate_unique` - run a uniqueness check before inserting (default `true`).
      Set to `false` when rendering a validation form.
    * `:hash_password` - hash the password and clear the virtual password field
      (default `true`). Set to `false` when only validating form input.

  Usernames are trimmed and lowercased. Passwords must be #{@password_min}-#{@password_max}
  characters; `password_confirmation` is optional but must match when supplied.
  New accounts are granted #{@signup_credits} free credits.
  """
  def registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:username, :password, :password_confirmation])
    |> normalize_username()
    |> put_change(:credits, @signup_credits)
    |> validate_required([:username, :password])
    |> validate_username()
    |> validate_confirmation(:password, message: "does not match password")
    |> validate_password()
    |> maybe_validate_unique(opts)
    |> maybe_hash_password(opts)
  end

  @doc """
  Changeset recording acceptance of a specific Terms of Service version.
  Managed only by `LanguageApp.Accounts.accept_terms/2`.
  """
  def terms_changeset(user, attrs) do
    user
    |> cast(attrs, [:terms_accepted_at, :terms_version])
    |> validate_required([:terms_accepted_at, :terms_version])
  end

  @doc """
  Changeset for setting a user's credit balance from the admin portal.
  Managed only by `LanguageApp.Accounts.update_credits/2` (or
  `LanguageApp.Admin.set_user_credits/2`).
  """
  def credits_changeset(user, attrs) do
    changeset =
      user
      |> cast(attrs, [:credits])
      |> validate_required([:credits])
      |> validate_number(:credits,
        greater_than_or_equal_to: 0,
        message: "must be zero or greater"
      )

    if blank_credits_attr?(attrs) and changeset.valid? do
      add_error(changeset, :credits, "can't be blank")
    else
      changeset
    end
  end

  defp blank_credits_attr?(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, :credits) -> blank_credit_value?(Map.get(attrs, :credits))
      Map.has_key?(attrs, "credits") -> blank_credit_value?(Map.get(attrs, "credits"))
      true -> false
    end
  end

  defp blank_credits_attr?(attrs) when is_list(attrs) do
    if Keyword.has_key?(attrs, :credits) do
      blank_credit_value?(Keyword.get(attrs, :credits))
    else
      false
    end
  end

  defp blank_credits_attr?(_attrs), do: false

  defp blank_credit_value?(nil), do: true
  defp blank_credit_value?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank_credit_value?(_value), do: false

  @doc "Changeset for updating mutable user fields (username)."
  def username_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:username])
    |> normalize_username()
    |> validate_required([:username])
    |> validate_username()
    |> maybe_validate_unique(opts)
  end

  defp normalize_username(changeset) do
    case get_change(changeset, :username) do
      value when is_binary(value) ->
        normalized = value |> String.trim() |> String.downcase()

        if normalized == value do
          changeset
        else
          put_change(changeset, :username, normalized)
        end

      _ ->
        changeset
    end
  end

  defp validate_username(changeset) do
    changeset
    |> validate_length(:username, min: @username_min, max: @username_max)
    |> validate_format(:username, ~r/^[a-z0-9_]+$/,
      message: "may only contain letters, numbers, and underscores"
    )
  end

  defp validate_password(changeset) do
    changeset
    |> validate_length(:password, min: @password_min, max: @password_max)
  end

  defp maybe_validate_unique(changeset, opts) do
    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:username, LanguageApp.Repo)
      |> unique_constraint(:username)
    else
      changeset
    end
  end

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Pbkdf2.hash_pwd_salt(password))
      |> delete_change(:password)
      |> delete_change(:password_confirmation)
    else
      changeset
    end
  end

  @doc """
  Verifies a password against a user's stored hash.

  When no user (or no hash) is available this still runs a dummy PBKDF2 hash so
  that failed logins for unknown usernames do not reveal timing differences.
  """
  def valid_password?(%__MODULE__{hashed_password: hashed_password}, password)
      when is_binary(hashed_password) and is_binary(password) and byte_size(password) > 0 do
    Pbkdf2.verify_pass(password, hashed_password)
  end

  def valid_password?(_, _) do
    Pbkdf2.no_user_verify()
    false
  end
end
