defmodule LanguageApp.TestBlockingGradeAdapter do
  @moduledoc false
  @behaviour LanguageApp.Content.DeepSeek

  @impl true
  def generate_story(_level, _opts), do: {:error, :not_supported}

  @impl true
  def verify_story(_story, _level, _opts), do: {:error, :not_supported}

  @impl true
  def lookup_words(_words, _opts), do: {:error, :not_supported}

  @impl true
  def grade_answer(_sentence, _answer, _opts) do
    parent = Application.get_env(:language_app, :blocking_grade_parent)
    send(parent, {:grade_task, self()})

    receive do
      :release ->
        case Application.get_env(:language_app, :blocking_grade_release, :score) do
          :score -> {:ok, %{"score" => 90}}
          :raise -> raise "blocking grade adapter crashed"
          {:error, reason} -> {:error, reason}
          score when is_integer(score) -> {:ok, %{"score" => score}}
        end
    after
      5_000 -> {:error, :timeout}
    end
  end
end
