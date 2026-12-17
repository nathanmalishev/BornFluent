defmodule LanguageAppWeb.LegalHTML do
  @moduledoc """
  Templates for the public legal pages rendered by `LanguageAppWeb.LegalController`.
  """
  use LanguageAppWeb, :html

  embed_templates "legal_html/*"
end
