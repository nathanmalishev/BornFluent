defmodule LanguageAppWeb.WelcomeHTML do
  @moduledoc """
  Template for the first-run study-language chooser.
  """
  use LanguageAppWeb, :html

  embed_templates "welcome_html/*"
end
