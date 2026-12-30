defmodule LanguageAppWeb.OriginPolicy do
  @moduledoc """
  Builds the allowed LiveView/WebSocket origins for production.

  `PHX_HOST` is the canonical host used for URL generation, but the app can
  still be reached through the Fly hostname (and `www`) while DNS is being
  switched over, or for direct Fly checks. Phoenix rejects LiveView socket
  connections whose `Origin` is not in `:check_origin`, so every active host
  must be listed here.
  """

  @spec allowed_origins(keyword()) :: [String.t()]
  def allowed_origins(opts \\ []) do
    host =
      opts
      |> Keyword.get(:host, "bornfluent.app")
      |> to_string()
      |> String.trim()

    fly_app =
      opts
      |> Keyword.get(:fly_app, "bornfluent")
      |> to_string()
      |> String.trim()

    extra =
      opts
      |> Keyword.get(:extra, [])
      |> List.wrap()
      |> Enum.map(&to_string/1)
      |> Enum.map(&String.trim/1)

    hosts =
      [
        host,
        if(host == "", do: "", else: "www." <> host),
        if(fly_app == "", do: "", else: fly_app <> ".fly.dev"),
        if(fly_app == "", do: "", else: "www." <> fly_app <> ".fly.dev")
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    (Enum.map(hosts, &"https://#{&1}") ++ extra)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end
end
