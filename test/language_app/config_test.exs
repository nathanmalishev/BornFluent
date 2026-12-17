defmodule LanguageApp.ConfigTest do
  use ExUnit.Case, async: true

  test "sensitive parameters are filtered from Phoenix logs" do
    filtered =
      Phoenix.Logger.filter_values(%{
        "username" => "learner",
        "password" => "secret-password",
        "password_confirmation" => "secret-password",
        "token" => "session-token",
        "api_key" => "sk-test-key",
        "secret" => "very-secret",
        "nested" => %{"password" => "nested-secret"}
      })

    assert filtered["username"] == "learner"
    assert filtered["password"] == "[FILTERED]"
    assert filtered["password_confirmation"] == "[FILTERED]"
    assert filtered["token"] == "[FILTERED]"
    assert filtered["api_key"] == "[FILTERED]"
    assert filtered["secret"] == "[FILTERED]"
    assert filtered["nested"]["password"] == "[FILTERED]"
  end

  test "password hashing uses the fast test-only work factor in test" do
    assert Application.get_env(:pbkdf2_elixir, :rounds) == 1
  end
end
