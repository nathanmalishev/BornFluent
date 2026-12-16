defmodule LanguageApp.Repo do
  use Ecto.Repo,
    otp_app: :language_app,
    adapter: Ecto.Adapters.Postgres
end
