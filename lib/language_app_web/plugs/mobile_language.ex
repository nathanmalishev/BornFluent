defmodule LanguageAppWeb.Plugs.MobileLanguage do
  @moduledoc """
  Resolves the optional `language` query parameter for `/api/v1` requests and
  stores it in the request process for `ContentIds`/`CatalogCache`/`MediaManifest`.
  Defaults to Chinese; unknown values return a 422 mobile error envelope.
  """
  alias LanguageApp.Languages
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageAppWeb.MobileJSON

  def init(opts), do: opts

  def call(conn, _opts) do
    value =
      case conn.query_params["language"] do
        nil -> "zh"
        "" -> "zh"
        code when is_binary(code) -> code
        _ -> :invalid
      end

    case value do
      :invalid ->
        MobileJSON.error(conn, 422, "validation_error", "Validation failed.", %{
          "language" => ["is invalid"]
        })

      code ->
        case Languages.normalize(code) do
          nil ->
            MobileJSON.error(conn, 422, "validation_error", "Validation failed.", %{
              "language" => ["is not a supported language"]
            })

          normalized ->
            ContentIds.put_language(normalized)
            conn
        end
    end
  end
end
