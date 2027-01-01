defmodule LanguageApp.FakeSpanishDeepSeek do
  @moduledoc "Test DeepSeek adapter returning Spanish fixtures from the process dictionary."
  @behaviour LanguageApp.Content.DeepSeek

  @impl true
  def generate_story(_level, _opts), do: {:ok, Process.get(:spanish_story)}

  @impl true
  def verify_story(_story, _level, _opts), do: {:ok, Process.get(:spanish_verification)}

  @impl true
  def lookup_words(_words, _opts), do: {:ok, %{"words" => []}}

  @impl true
  def grade_answer(_sentence, _answer, _opts), do: {:ok, %{"score" => 95}}
end
