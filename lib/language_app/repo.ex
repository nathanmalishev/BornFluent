defmodule LanguageApp.Repo do
  use Ecto.Repo,
    otp_app: :language_app,
    adapter: Ecto.Adapters.SQLite3
end
