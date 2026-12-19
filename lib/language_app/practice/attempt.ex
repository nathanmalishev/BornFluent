defmodule LanguageApp.Practice.Attempt do
  @moduledoc """
  A single pronunciation practice attempt (word or sentence).

  An attempt is created before calling the assessment provider (with an
  `idempotency_key`) and finished afterwards with the normalized provider
  result and the computed policy outcome. `user_id` and target association ids
  (`dictionary_entry_id` / `sentence_id`) are set programmatically by the
  `LanguageApp.Practice` context and are intentionally not castable.

  JSON columns (`warnings`, `scores`, `raw_result`, `actual_contour`) use
  `LanguageApp.Ecto.JSON`; JSON maps therefore load with string keys.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Ecto.JSON
  alias LanguageApp.Library.Sentence
  alias LanguageApp.Practice.SyllableResult
  alias LanguageApp.Vocabulary.DictionaryEntry

  @kinds ~w(word sentence)
  @score_keys [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity]

  @create_fields [:kind, :text, :pinyin, :task, :provider, :idempotency_key, :is_test]
  @finish_fields [
    :provider,
    :provider_request_id,
    :model_version,
    :engine_route,
    :is_test,
    :assessable,
    :reason,
    :warnings,
    :scores,
    :duration_ms,
    :credits,
    :latency_ms,
    :raw_result,
    :actual_contour
  ]

  @type t :: %__MODULE__{}

  schema "practice_attempts" do
    belongs_to :user, User
    belongs_to :dictionary_entry, DictionaryEntry
    belongs_to :sentence, Sentence

    has_many :syllable_results, SyllableResult, foreign_key: :attempt_id

    field :kind, :string
    field :text, :string
    field :pinyin, :string
    field :task, :string
    field :provider, :string, default: "toneperfect"
    field :provider_request_id, :string
    field :model_version, :string
    field :engine_route, :string
    field :idempotency_key, :string
    field :is_test, :boolean, default: false
    field :assessable, :boolean
    field :reason, :string
    field :warnings, JSON, default: []
    field :scores, JSON, default: %{}
    field :duration_ms, :integer
    field :credits, :integer
    field :latency_ms, :integer
    field :raw_result, JSON, default: %{}
    field :actual_contour, JSON

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed attempt kinds."
  def kinds, do: @kinds

  @doc """
  Creation changeset. Target/user ids are set on the struct by the context
  before this changeset runs and are not cast from attrs.
  """
  def changeset(attempt, attrs) do
    attempt
    |> cast(attrs, @create_fields)
    |> validate_required([:user_id, :kind, :text, :provider, :idempotency_key])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:text, min: 1, max: 2000)
    |> validate_length(:idempotency_key, max: 200)
  end

  @doc "Alias for `changeset/2` used when creating an attempt."
  def create_changeset(attempt, attrs), do: changeset(attempt, attrs)

  @doc """
  Finishes an attempt from a normalized assessment result and optional metadata
  (`:actual_contour`, `:latency_ms`).

  The normalized result map may use atom or string keys. Scores are stored as a
  JSON-friendly map with the seven expected score keys (string keys).
  """
  def finish_changeset(attempt, result, meta \\ %{}) do
    result = result || %{}
    meta = normalize_meta(meta)

    attrs = %{
      provider: fetch(result, :provider) || attempt.provider || "toneperfect",
      provider_request_id:
        fetch(result, :request_id) || fetch(result, :provider_request_id) ||
          attempt.provider_request_id,
      model_version: fetch(result, :model_version),
      engine_route: fetch(result, :engine_route),
      is_test: boolean_with_fallback(fetch(result, :test?), attempt.is_test),
      assessable: boolean_or_nil(fetch(result, :assessable?)),
      reason: fetch(result, :reason),
      warnings: list_or_default(fetch(result, :warnings), []),
      scores: normalize_scores(fetch(result, :scores)),
      duration_ms: fetch(result, :duration_ms),
      credits: fetch(result, :credits),
      latency_ms: fetch(result, :latency_ms) || fetch(meta, :latency_ms),
      raw_result: map_or_default(fetch(result, :raw) || fetch(result, :raw_result), %{})
    }

    attrs =
      if has_meta_key?(meta, :actual_contour) do
        Map.put(attrs, :actual_contour, fetch(meta, :actual_contour))
      else
        attrs
      end

    attempt
    |> cast(attrs, @finish_fields)
    |> validate_required([:provider])
  end

  defp normalize_scores(%{} = scores) do
    Map.new(@score_keys, fn key ->
      {Atom.to_string(key), fetch(scores, key)}
    end)
  end

  defp normalize_scores(_), do: Map.new(@score_keys, &{Atom.to_string(&1), nil})

  defp boolean_with_fallback(nil, fallback), do: fallback == true
  defp boolean_with_fallback(value, _fallback), do: value == true

  defp boolean_or_nil(true), do: true
  defp boolean_or_nil(false), do: false
  defp boolean_or_nil(_), do: nil

  defp list_or_default(value, _default) when is_list(value), do: value
  defp list_or_default(_, default), do: default

  defp map_or_default(value, _default) when is_map(value), do: value
  defp map_or_default(_, default), do: default

  defp normalize_meta(meta) when is_list(meta) do
    if Keyword.keyword?(meta), do: Map.new(meta), else: %{}
  end

  defp normalize_meta(%{} = meta), do: meta
  defp normalize_meta(_), do: %{}

  defp has_meta_key?(meta, key) do
    Map.has_key?(meta, key) or Map.has_key?(meta, Atom.to_string(key))
  end

  defp fetch(map, key) when is_map(map) and is_atom(key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp fetch(map, key) when is_map(map) and is_binary(key), do: Map.get(map, key)
  defp fetch(_, _), do: nil
end
