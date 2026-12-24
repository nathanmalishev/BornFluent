defmodule LanguageApp.AccountsMobileTokenTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.Repo

  describe "mobile bearer tokens" do
    test "stores only the SHA-256 hash of the raw token bytes" do
      user = user_fixture()
      {token, token_struct} = Accounts.generate_mobile_token(user)

      assert token_struct.context == "mobile_api"
      assert token_struct.user_id == user.id
      assert byte_size(token_struct.token) == 32

      assert token_struct.token ==
               :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

      assert token_struct.token != token

      assert %{id: id} = Accounts.get_user_by_mobile_token(token)
      assert id == user.id
    end

    test "returns nil for unknown, malformed, or nil tokens" do
      assert Accounts.get_user_by_mobile_token("not-a-real-token") == nil
      assert Accounts.get_user_by_mobile_token("") == nil
      assert Accounts.get_user_by_mobile_token(nil) == nil
      assert Accounts.get_user_by_mobile_token(123) == nil
    end

    test "tokens are valid for 29 days and expire after 31 days" do
      user = user_fixture()
      {token, token_struct} = Accounts.generate_mobile_token(user)

      backdate(token_struct, 29)
      assert %{id: id} = Accounts.get_user_by_mobile_token(token)
      assert id == user.id

      backdate(token_struct, 31)
      assert Accounts.get_user_by_mobile_token(token) == nil
    end

    test "delete_mobile_token revokes only the presented mobile token and is idempotent" do
      user = user_fixture()
      {token1, _} = Accounts.generate_mobile_token(user)
      {token2, _} = Accounts.generate_mobile_token(user)

      assert :ok = Accounts.delete_mobile_token(token1)
      assert Accounts.get_user_by_mobile_token(token1) == nil
      assert %{id: id} = Accounts.get_user_by_mobile_token(token2)
      assert id == user.id

      assert :ok = Accounts.delete_mobile_token(token1)
      assert :ok = Accounts.delete_mobile_token("malformed")
      assert :ok = Accounts.delete_mobile_token(nil)
    end

    test "mobile and session tokens are isolated" do
      user = user_fixture()
      {mobile_token, _} = Accounts.generate_mobile_token(user)
      {session_token, _} = Accounts.generate_user_session_token(user)

      assert Accounts.get_user_by_mobile_token(session_token) == nil
      assert Accounts.get_user_by_session_token(mobile_token) == nil

      assert :ok = Accounts.delete_user_session_token(mobile_token)
      assert %{id: _} = Accounts.get_user_by_mobile_token(mobile_token)

      assert :ok = Accounts.delete_mobile_token(session_token)
      assert {user, _inserted_at} = Accounts.get_user_by_session_token(session_token)
      assert user.id == user.id
    end

    test "mobile logout does not delete web session tokens" do
      user = user_fixture()
      {mobile_token, _mobile_struct} = Accounts.generate_mobile_token(user)
      {session_token, _session_struct} = Accounts.generate_user_session_token(user)

      assert :ok = Accounts.delete_mobile_token(mobile_token)
      assert Accounts.get_user_by_mobile_token(mobile_token) == nil
      assert {session_user, _} = Accounts.get_user_by_session_token(session_token)
      assert session_user.id == user.id
    end

    test "deleting a user cascades mobile tokens" do
      user = user_fixture()
      {_token, token_struct} = Accounts.generate_mobile_token(user)

      assert {:ok, _} = Repo.delete(user)
      assert Repo.get(UserToken, token_struct.id) == nil
    end

    test "mobile token validity metadata" do
      assert UserToken.mobile_context() == "mobile_api"
      assert UserToken.mobile_validity_in_days() == 30
      assert UserToken.session_validity_in_days() == 14
    end
  end

  defp backdate(token_struct, days) do
    old = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    Repo.update_all(
      from(t in UserToken, where: t.id == ^token_struct.id),
      set: [inserted_at: DateTime.truncate(old, :second)]
    )
  end
end
