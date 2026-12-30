defmodule LanguageAppWeb.MarketingHTML do
  @moduledoc """
  Templates for the public marketing landing page rendered by
  `LanguageAppWeb.MarketingController`.
  """
  use LanguageAppWeb, :html

  embed_templates "marketing_html/*"
end
