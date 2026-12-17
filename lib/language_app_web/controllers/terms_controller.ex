defmodule LanguageAppWeb.TermsController do
  @moduledoc """
  Records acceptance of the custom-story Terms of Service.

  `POST /terms/accept` handles both signed-in learners (persisting
  `terms_accepted_at` / `terms_version` on the user) and guests (storing the
  accepted version in the signed browser session). After acceptance the user
  is redirected back to the local `return_to` path (default `/`).
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.{Accounts, Terms}

  @accepted_values ["true", "on", "1"]

  def accept(conn, params) do
    return_to = safe_return_to(params["return_to"])

    if to_string(params["terms_accepted"]) in @accepted_values do
      case persist_user_acceptance(conn) do
        :ok ->
          conn
          |> put_session(Terms.session_key(), Terms.current_version())
          |> put_flash(:info, "Terms of Service accepted.")
          |> redirect(to: return_to)

        {:error, _reason} ->
          conn
          |> put_flash(
            :error,
            "Could not save your Terms of Service acceptance. Please try again."
          )
          |> redirect(to: return_to)
      end
    else
      conn
      |> put_flash(:error, "You must accept the Terms of Service to continue.")
      |> redirect(to: return_to)
    end
  end

  defp persist_user_acceptance(conn) do
    case conn.assigns[:current_user] do
      %Accounts.User{} = user ->
        case Accounts.accept_terms(user) do
          {:ok, _user} -> :ok
          {:error, changeset} -> {:error, changeset}
        end

      _ ->
        :ok
    end
  end

  defp safe_return_to(path) when is_binary(path) do
    if String.starts_with?(path, "/") and not String.starts_with?(path, "//") and
         not String.contains?(path, "\\") do
      path
    else
      "/"
    end
  end

  defp safe_return_to(_), do: "/"
end
