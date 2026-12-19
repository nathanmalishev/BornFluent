defmodule LanguageApp.Practice.SyllableResult do
  @moduledoc """
  Per-syllable result persisted for a finished `LanguageApp.Practice.Attempt`.

  Holds the citation/surface tones, accept set, vendor scores/decisions,
  alternatives and the policy outcome for one syllable. `attempt_id` is set
  programmatically by the context and is intentionally not castable.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Ecto.JSON
  alias LanguageApp.Practice.Attempt

  @outcomes ~w(exact accepted_variant unclear wrong unassessable)

  @cast_fields [
    :index,
    :hanzi,
    :citation_pinyin,
    :surface_pinyin,
    :expected_tone,
    :heard_tone,
    :accept_set,
    :rule_fired,
    :tone_score,
    :tone_decision,
    :tone_confidence,
    :alternatives,
    :initial_expected,
    :initial_heard,
    :initial_score,
    :initial_decision,
    :final_expected,
    :final_heard,
    :final_score,
    :final_decision,
    :policy_outcome,
    :start_ms,
    :end_ms
  ]

  @type t :: %__MODULE__{}

  schema "practice_syllable_results" do
    belongs_to :attempt, Attempt

    field :index, :integer
    field :hanzi, :string
    field :citation_pinyin, :string
    field :surface_pinyin, :string
    field :expected_tone, :integer
    field :heard_tone, :integer
    field :accept_set, JSON, default: []
    field :rule_fired, :string
    field :tone_score, :float
    field :tone_decision, :string
    field :tone_confidence, :string
    field :alternatives, JSON, default: []
    field :initial_expected, :string
    field :initial_heard, :string
    field :initial_score, :float
    field :initial_decision, :string
    field :final_expected, :string
    field :final_heard, :string
    field :final_score, :float
    field :final_decision, :string
    field :policy_outcome, :string
    field :start_ms, :integer
    field :end_ms, :integer
  end

  @doc "Allowed policy outcomes."
  def outcomes, do: @outcomes

  @doc """
  Changeset for a syllable result. `attempt_id` is set programmatically by the
  context and is not cast from attrs.
  """
  def changeset(syllable_result, attrs) do
    syllable_result
    |> cast(attrs, @cast_fields)
    |> validate_required([:attempt_id, :index])
    |> validate_number(:index, greater_than_or_equal_to: 0)
    |> validate_inclusion(:policy_outcome, @outcomes)
    |> unique_constraint(:index, name: :practice_syllable_results_attempt_id_index_index)
  end
end
