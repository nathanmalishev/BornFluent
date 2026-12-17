defmodule LanguageApp.Accounts.Scope do
  @moduledoc """
  Represents the caller scope for the current request/LiveView.

  Follows the Phoenix 1.8 `current_scope` convention: plugs and LiveView
  `on_mount` assign `current_scope` (a `%Scope{}` or `nil` when signed out).
  `current_scope.user` is the signed-in `%LanguageApp.Accounts.User{}` or `nil`.

  For convenience `current_user` is also assigned on the connection/socket, and
  `LanguageAppWeb.current_user/1` / `LanguageAppWeb.current_scope/1` read either.
  """
  alias LanguageApp.Accounts.User

  @type t :: %__MODULE__{user: User.t() | nil}

  defstruct user: nil

  @doc """
  Builds a scope for the given user, or returns `nil` when there is no user.
  """
  def for_user(%User{} = user), do: %__MODULE__{user: user}
  def for_user(nil), do: nil

  @doc "Returns the user for the scope, or nil."
  def user(%__MODULE__{user: user}), do: user
  def user(nil), do: nil
end
