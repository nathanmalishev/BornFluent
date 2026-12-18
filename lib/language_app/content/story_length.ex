defmodule LanguageApp.Content.StoryLength do
  @moduledoc """
  Token-length settings shared by custom-story requests, prompts, validators,
  and workers.

  Custom story requests choose a maximum Chinese word token count between
  `min_tokens/0` (30) and `max_tokens/0` (500). The validator always enforces
  the minimum and the request's selected maximum. Per-chapter sentence ranges
  scale with the selected maximum so short and long stories remain structurally
  feasible while the default maximum preserves the original 4..6 sentence
  structure.
  """

  @min_tokens 30
  @max_tokens 500
  @default_tokens 200

  @doc "Minimum allowed story size in Chinese word tokens."
  @spec min_tokens() :: pos_integer()
  def min_tokens, do: @min_tokens

  @doc "Maximum allowed story size in Chinese word tokens."
  @spec max_tokens() :: pos_integer()
  def max_tokens, do: @max_tokens

  @doc "Default maximum story size in Chinese word tokens."
  @spec default_tokens() :: pos_integer()
  def default_tokens, do: @default_tokens

  @doc """
  Returns the allowed `{min_sentences, max_sentences}` per chapter for a given
  maximum token count.

  The default maximum (200) keeps the existing 4..6 sentences per chapter.
  """
  @spec sentence_range(integer() | nil) :: {pos_integer(), pos_integer()}
  def sentence_range(max_tokens) when is_integer(max_tokens) do
    cond do
      max_tokens <= 50 -> {1, 3}
      max_tokens <= 100 -> {2, 4}
      max_tokens <= 150 -> {3, 5}
      max_tokens <= 200 -> {4, 6}
      max_tokens <= 300 -> {5, 7}
      max_tokens <= 400 -> {6, 8}
      true -> {7, 10}
    end
  end

  def sentence_range(_max_tokens), do: sentence_range(@default_tokens)

  @doc """
  Returns prompt/validator options for a custom story's maximum token count.

  Includes `:min_tokens_total`, `:max_tokens_total`,
  `:min_sentences_per_chapter`, and `:max_sentences_per_chapter`.
  """
  @spec options(integer() | nil) :: keyword()
  def options(max_tokens) do
    max_tokens = normalize_max_tokens(max_tokens)
    {min_sentences, max_sentences} = sentence_range(max_tokens)

    [
      min_tokens_total: @min_tokens,
      max_tokens_total: max_tokens,
      min_sentences_per_chapter: min_sentences,
      max_sentences_per_chapter: max_sentences
    ]
  end

  defp normalize_max_tokens(max_tokens) when is_integer(max_tokens), do: max_tokens
  defp normalize_max_tokens(_max_tokens), do: @default_tokens
end
