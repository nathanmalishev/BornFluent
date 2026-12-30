defmodule LanguageAppWeb.OriginPolicyTest do
  use ExUnit.Case, async: true

  alias LanguageAppWeb.OriginPolicy

  test "allows the canonical host, www, and the Fly hostname" do
    assert OriginPolicy.allowed_origins(host: "bornfluent.app", fly_app: "bornfluent") == [
             "https://bornfluent.app",
             "https://www.bornfluent.app",
             "https://bornfluent.fly.dev",
             "https://www.bornfluent.fly.dev"
           ]
  end

  test "supports extra comma-separated origins and dedupes them" do
    origins =
      OriginPolicy.allowed_origins(
        host: "bornfluent.app",
        fly_app: "bornfluent",
        extra: ["https://staging.bornfluent.app", " https://bornfluent.app ", ""]
      )

    assert "https://staging.bornfluent.app" in origins
    assert Enum.count(origins, &(&1 == "https://bornfluent.app")) == 1
    refute "" in origins
  end
end
