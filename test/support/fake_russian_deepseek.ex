defmodule LanguageApp.FakeRussianDeepSeek do
  @moduledoc "Test DeepSeek adapter that returns Russian story fixtures from the process dictionary."
  @behaviour LanguageApp.Content.DeepSeek

  @impl true
  def generate_story(_level, _opts), do: {:ok, Process.get(:russian_story)}

  @impl true
  def verify_story(_story, _level, _opts), do: {:ok, Process.get(:russian_verification)}

  @impl true
  def lookup_words(_words, _opts), do: {:ok, %{"words" => []}}

  @impl true
  def grade_answer(_sentence, _answer, _opts), do: {:ok, %{"score" => 95}}
end
