defmodule LanguageApp.AccountsTest do
  use LanguageApp.DataCase

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.{Scope, User, UserToken}

  @password "password1234"

  describe "register_user/1" do
    test "creates a user with a normalized username and hashed password" do
      assert {:ok, %User{} = user} =
               Accounts.register_user(%{
                 "username" => "  Learner_01 ",
                 "password" => @password,
                 "password_confirmation" => @password
               })

      assert user.id
      assert user.username == "learner_01"
      assert user.hashed_password
      assert String.starts_with?(user.hashed_password, "$pbkdf2")
      refute user.hashed_password == @password
      refute user.hashed_password =~ @password
      assert is_nil(user.password)
      assert is_nil(user.password_confirmation)
      assert user.credits == 150

      assert User.valid_password?(user, @password)
      refute User.valid_password?(user, "password1235")
    end

    test "accepts atom-keyed attributes without password_confirmation" do
      assert {:ok, %User{} = user} =
               Accounts.register_user(%{username: "atom_user", password: @password})

      assert User.valid_password?(user, @password)
    end

    test "rejects missing username or password" do
      assert {:error, changeset} = Accounts.register_user(%{})
      errors = errors_on(changeset)
      assert "can't be blank" in errors.username
      assert "can't be blank" in errors.password
      assert is_nil(Ecto.Changeset.get_change(changeset, :hashed_password))
    end

    test "validates username length and format" do
      for bad <- ["ab", "has space", "bad-dash", "bad.dot", "中文名", String.duplicate("a", 31)] do
        assert {:error, changeset} =
                 Accounts.register_user(%{username: bad, password: @password})

        assert Map.has_key?(errors_on(changeset), :username),
               "expected #{inspect(bad)} to be rejected"
      end
    end

    test "validates password length" do
      assert {:error, changeset} =
               Accounts.register_user(%{username: "short_pass", password: "short"})

      assert "should be at least 8 character(s)" in errors_on(changeset).password

      assert {:error, changeset} =
               Accounts.register_user(%{
                 username: "long_pass",
                 password: String.duplicate("a", 129)
               })

      assert "should be at most 128 character(s)" in errors_on(changeset).password
    end

    test "validates password confirmation when provided" do
      assert {:error, changeset} =
               Accounts.register_user(%{
                 username: "mismatch_user",
                 password: @password,
                 password_confirmation: "different"
               })

      assert "does not match password" in errors_on(changeset).password_confirmation
    end

    test "enforces unique usernames case-insensitively" do
      assert {:ok, _user} = Accounts.register_user(%{username: "Alice", password: @password})

      assert {:error, changeset} =
               Accounts.register_user(%{username: "alice", password: @password})

      assert "has already been taken" in errors_on(changeset).username
    end

    test "does not persist a user on validation failure" do
      assert {:error, _} = Accounts.register_user(%{username: "x", password: "short"})
      assert Accounts.list_users() == []
    end
  end

  describe "change_user_registration/2" do
    test "returns a changeset without hashing or hitting uniqueness" do
      changeset =
        Accounts.change_user_registration(%User{}, %{username: "fresh", password: @password})

      refute Ecto.Changeset.get_change(changeset, :hashed_password)
      assert is_nil(Ecto.Changeset.get_change(changeset, :hashed_password))
    end
  end

  describe "authenticate_user/2" do
    setup do
      user = user_fixture(%{username: "learner", password: @password})
      %{user: user}
    end

    test "returns the user for matching credentials", %{user: user} do
      assert {:ok, authenticated} = Accounts.authenticate_user("learner", @password)
      assert authenticated.id == user.id
    end

    test "normalizes case and whitespace in the username", %{user: user} do
      assert {:ok, authenticated} = Accounts.authenticate_user("  Learner  ", @password)
      assert authenticated.id == user.id
    end

    test "returns :error for a wrong password" do
      assert :error = Accounts.authenticate_user("learner", "wrong-password")
    end

    test "returns :error for an unknown username" do
      assert :error = Accounts.authenticate_user("nobody", @password)
    end

    test "returns :error for invalid input" do
      assert :error = Accounts.authenticate_user(nil, @password)
      assert :error = Accounts.authenticate_user("learner", nil)
      assert :error = Accounts.authenticate_user(123, 456)
    end
  end

  describe "user lookups" do
    test "get_user/1, get_user!/1, get_user_by_username/1, and list_users/0" do
      user = user_fixture(%{username: "find_me"})

      assert Accounts.get_user(user.id).id == user.id
      assert Accounts.get_user!(user.id).id == user.id
      assert Accounts.get_user(nil) == nil
      assert Accounts.get_user("1") == nil
      assert Accounts.get_user_by_username("FIND_ME").id == user.id
      assert Accounts.get_user_by_username("missing") == nil
      assert Accounts.get_user_by_username(nil) == nil
      assert Enum.map(Accounts.list_users(), & &1.id) |> Enum.member?(user.id)
    end

    test "update_username/2 validates and normalizes" do
      user = user_fixture(%{username: "old_name"})

      assert {:ok, updated} = Accounts.update_username(user, %{username: "New_Name"})
      assert updated.username == "new_name"
      assert {:error, changeset} = Accounts.update_username(updated, %{username: "x"})
      assert Map.has_key?(errors_on(changeset), :username)
    end

    test "update_credits/2 sets arbitrary non-negative balances" do
      user = user_fixture()
      assert user.credits == 150

      assert {:ok, updated} = Accounts.update_credits(user, 25)
      assert updated.credits == 25
      assert Accounts.get_user(user.id).credits == 25

      assert {:ok, updated} = Accounts.update_credits(updated, %{"credits" => "0"})
      assert updated.credits == 0

      assert {:ok, updated} = Accounts.update_credits(updated, credits: 30)
      assert updated.credits == 30
      assert Accounts.get_user(user.id).credits == 30

      assert {:error, changeset} = Accounts.update_credits(updated, -1)
      assert Map.has_key?(errors_on(changeset), :credits)

      assert {:error, changeset} = Accounts.update_credits(updated, %{"credits" => "abc"})
      assert Map.has_key?(errors_on(changeset), :credits)
    end

    test "update_credits/2 rejects blank balances" do
      user = user_fixture()
      {:ok, user} = Accounts.update_credits(user, 42)

      for blank <- ["", "   ", nil] do
        assert {:error, changeset} = Accounts.update_credits(user, %{"credits" => blank})
        assert Map.has_key?(errors_on(changeset), :credits)
        assert Accounts.get_user(user.id).credits == 42
      end

      assert {:error, changeset} = Accounts.update_credits(user, credits: "")
      assert Map.has_key?(errors_on(changeset), :credits)
      assert Accounts.get_user(user.id).credits == 42
    end

    test "update_credits/2 persists an explicit value even when it matches the cached struct" do
      user = user_fixture()
      stale_user = Accounts.get_user(user.id)
      assert stale_user.credits == 150

      # Simulate another process consuming a credit after the admin loaded the page.
      assert {:ok, depleted} = Accounts.update_credits(stale_user, 149)
      assert depleted.credits == 149

      assert {:ok, restored} = Accounts.update_credits(stale_user, 150)
      assert restored.credits == 150
      assert Accounts.get_user(user.id).credits == 150
    end
  end

  describe "session tokens" do
    setup do
      %{user: user_fixture()}
    end

    test "generate_user_session_token/1 stores only a hash of the cookie token", %{user: user} do
      assert {token, %UserToken{} = token_struct} = Accounts.generate_user_session_token(user)
      assert is_binary(token)
      assert token_struct.user_id == user.id
      assert token_struct.context == "session"
      refute token_struct.token == token
      assert byte_size(token_struct.token) == 32
      # token_struct.token is SHA-256(raw bytes), token is base64(raw bytes)
      raw = Base.url_decode64!(token, padding: false)
      assert token_struct.token == :crypto.hash(:sha256, raw)

      assert {resolved_user, %DateTime{}} = Accounts.get_user_by_session_token(token)
      assert resolved_user.id == user.id
    end

    test "unknown or malformed tokens resolve to nil", %{user: _user} do
      assert Accounts.get_user_by_session_token("not-a-real-token") == nil
      assert Accounts.get_user_by_session_token(nil) == nil
      assert Accounts.get_user_by_session_token(123) == nil
    end

    test "delete_user_session_token/1 revokes only that session", %{user: user} do
      {token_one, _} = Accounts.generate_user_session_token(user)
      {token_two, _} = Accounts.generate_user_session_token(user)

      assert Accounts.delete_user_session_token(token_one) == :ok
      assert Accounts.get_user_by_session_token(token_one) == nil
      assert {resolved, _} = Accounts.get_user_by_session_token(token_two)
      assert resolved.id == user.id

      # idempotent
      assert Accounts.delete_user_session_token(token_one) == :ok
      assert Accounts.delete_user_session_token("garbage") == :ok
    end

    test "delete_all_user_session_tokens/1 revokes every session for the user", %{user: user} do
      {token_one, _} = Accounts.generate_user_session_token(user)
      {token_two, _} = Accounts.generate_user_session_token(user)
      other = user_fixture()
      {other_token, _} = Accounts.generate_user_session_token(other)

      assert Accounts.delete_all_user_session_tokens(user.id) == :ok
      assert Accounts.get_user_by_session_token(token_one) == nil
      assert Accounts.get_user_by_session_token(token_two) == nil
      assert {resolved, _} = Accounts.get_user_by_session_token(other_token)
      assert resolved.id == other.id
    end

    test "tokens older than 14 days are rejected", %{user: user} do
      {token, token_struct} = Accounts.generate_user_session_token(user)

      old_inserted_at = DateTime.add(DateTime.utc_now(), -15 * 86_400, :second)

      Repo.update_all(
        from(t in UserToken, where: t.id == ^token_struct.id),
        set: [inserted_at: old_inserted_at]
      )

      assert Accounts.get_user_by_session_token(token) == nil
    end

    test "tokens within 14 days remain valid", %{user: user} do
      {token, token_struct} = Accounts.generate_user_session_token(user)

      recent_inserted_at = DateTime.add(DateTime.utc_now(), -13 * 86_400, :second)

      Repo.update_all(
        from(t in UserToken, where: t.id == ^token_struct.id),
        set: [inserted_at: recent_inserted_at]
      )

      assert {resolved, _} = Accounts.get_user_by_session_token(token)
      assert resolved.id == user.id
    end

    test "deleting a user cascades their tokens", %{user: user} do
      {token, _} = Accounts.generate_user_session_token(user)
      Repo.delete!(user)
      assert Accounts.get_user_by_session_token(token) == nil
    end
  end

  describe "Scope" do
    test "for_user/1 wraps a user and returns nil for nil" do
      user = user_fixture()
      assert %Scope{user: ^user} = Scope.for_user(user)
      assert Scope.user(Scope.for_user(user)).id == user.id
      assert Scope.for_user(nil) == nil
      assert Accounts.scope_for_user(user).user.id == user.id
      assert Accounts.scope_for_user(nil) == nil
    end
  end
end
