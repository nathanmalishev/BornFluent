exclude =
  if System.get_env("R2_LIVE_TEST") == "1" do
    []
  else
    [:live_r2]
  end

ExUnit.start(exclude: exclude)
Ecto.Adapters.SQL.Sandbox.mode(LanguageApp.Repo, :manual)
