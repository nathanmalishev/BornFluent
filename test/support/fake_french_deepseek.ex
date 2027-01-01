defmodule LanguageApp.FakeFrenchDeepSeek do
  @moduledoc "Test DeepSeek adapter returning French fixtures from the process dictionary."
  @behaviour LanguageApp.Content.DeepSeek

  @impl true
  def generate_story(_level, _opts) do
    case Process.get(:french_story) do
      nil -> raise "FakeFrenchDeepSeek not configured: missing :french_story"
      story -> {:ok, story}
    end
  end

  @impl true
  def verify_story(_story, _level, _opts) do
    case Process.get(:french_verification) do
      nil -> raise "FakeFrenchDeepSeek not configured: missing :french_verification"
      verification -> {:ok, verification}
    end
  end

  @impl true
  def lookup_words(_words, _opts), do: {:ok, %{"words" => []}}

  @impl true
  def grade_answer(_sentence, _answer, _opts), do: {:ok, %{"score" => 95}}
end
