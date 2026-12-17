defmodule LanguageApp.TermsTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.{Accounts, Terms}

  describe "user acceptance" do
    test "accept_terms/2 records the current version and timestamp" do
      user = user_fixture()

      refute Accounts.terms_accepted?(user)
      refute Terms.user_accepted?(user)

      assert {:ok, accepted} = Accounts.accept_terms(user)
      assert accepted.terms_version == Terms.current_version()
      assert %DateTime{} = accepted.terms_accepted_at
      assert Accounts.terms_accepted?(accepted)
      assert Terms.user_accepted?(accepted)
      assert Accounts.terms_accepted?(Accounts.get_user(user.id))
    end

    test "acceptance of an older terms version is not treated as current" do
      user = user_fixture()

      assert {:ok, accepted} = Accounts.accept_terms(user, "custom-stories-old")
      refute Accounts.terms_accepted?(accepted)
      refute Accounts.terms_accepted?(Accounts.get_user(user.id))
    end

    test "terms_accepted? handles nil" do
      refute Accounts.terms_accepted?(nil)
      refute Terms.user_accepted?(nil)
    end
  end

  describe "session acceptance" do
    test "session_accepted? checks the current version in the session map" do
      refute Terms.session_accepted?(nil)
      refute Terms.session_accepted?(%{})
      refute Terms.session_accepted?(%{Terms.session_key() => "old"})

      assert Terms.session_accepted?(%{Terms.session_key() => Terms.current_version()})
    end

    test "accepted?/2 accepts either user or session acceptance" do
      user = user_fixture()
      session = %{Terms.session_key() => Terms.current_version()}

      refute Terms.accepted?(nil, %{})
      assert Terms.accepted?(nil, session)

      assert {:ok, accepted} = Accounts.accept_terms(user)
      assert Terms.accepted?(accepted, %{})
    end
  end
end
