defmodule LanguageApp.Terms do
  @moduledoc """
  Terms-of-service consent tracking for custom / AI-generated stories.

  Before a learner can generate a custom story or read/listen to a published
  community custom story, they must accept the custom-story Terms of Service.
  Acceptance is versioned so the gate can be shown again when the terms are
  updated.

    * Signed-in users persist acceptance in `users.terms_accepted_at` and
      `users.terms_version` via `LanguageApp.Accounts.accept_terms/2`.
    * Guests persist acceptance for their browser session via the
      `"terms_accepted_version"` session key (set by
      `LanguageAppWeb.TermsController`).
  """

  @current_version "custom-stories-v1"
  @session_key "terms_accepted_version"

  @type session :: map()

  @doc "Current version of the custom-story Terms of Service."
  @spec current_version() :: String.t()
  def current_version, do: @current_version

  @doc "Session key storing the accepted terms version for guests."
  @spec session_key() :: String.t()
  def session_key, do: @session_key

  @doc "True when `user` has accepted the current terms version."
  @spec user_accepted?(map() | nil) :: boolean()
  def user_accepted?(%{terms_accepted_at: %DateTime{}, terms_version: version}) do
    version == @current_version
  end

  def user_accepted?(_), do: false

  @doc "True when the LiveView/Plug session has accepted the current version."
  @spec session_accepted?(session() | nil) :: boolean()
  def session_accepted?(session) when is_map(session) do
    Map.get(session, @session_key) == @current_version
  end

  def session_accepted?(_), do: false

  @doc """
  True when either the signed-in user or the guest session has accepted the
  current custom-story terms.
  """
  @spec accepted?(map() | nil, session() | nil) :: boolean()
  def accepted?(user, session) do
    user_accepted?(user) or session_accepted?(session)
  end
end
