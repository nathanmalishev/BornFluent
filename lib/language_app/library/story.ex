defmodule LanguageApp.Library.Story do
  @moduledoc """
  A graded Mandarin story (a container for chapters).

  Fields:

    * `title_zh`, `title_en`, `description`, `cover_image_url`
    * `hsk_level` - discrete HSK 3.0 level, integer 1..9 (required)
    * `status` - `"draft"` or `"published"`
    * `source` - `"seed"`, `"generated"`, or `"custom"`
    * `author_id` - nullable user id for user-submitted custom stories
    * `verification_status` - `"pending"`, `"passed"`, or `"failed"`
    * `verification_notes`, `verified_at`, `published_at`
    * `cast` - optional map `%{"characters" => [...], "voices" => %{speaker => voice}}`
      for multi-voice stories (narrator is implicit)

  Only stories with `status == "published"` appear in the library.

  `cover_image_url` stores a storage object key (resolve it with
  `LanguageApp.Storage.signed_get_url/2` before rendering), not a permanent
  public URL.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Library.Chapter

  @statuses ~w(draft published)
  @sources ~w(seed generated custom)
  @verification_statuses ~w(pending passed failed)

  @type t :: %__MODULE__{}

  schema "stories" do
    belongs_to :author, User

    field :language_code, :string, default: "zh"
    field :title_zh, :string
    field :title_en, :string
    field :description, :string
    field :hsk_level, :integer
    field :cover_image_url, :string
    field :status, :string, default: "draft"
    field :source, :string, default: "seed"
    field :verification_status, :string, default: "pending"
    field :verification_notes, :string
    field :verified_at, :utc_datetime
    field :published_at, :utc_datetime
    field :cast, :map

    has_many :chapters, Chapter

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed story statuses."
  def statuses, do: @statuses

  @doc "Allowed story sources."
  def sources, do: @sources

  @doc "Allowed verification statuses."
  def verification_statuses, do: @verification_statuses

  @content_fields [
    :language_code,
    :title_zh,
    :title_en,
    :description,
    :hsk_level,
    :cover_image_url
  ]
  @privileged_fields [
    :author_id,
    :status,
    :source,
    :verification_status,
    :verification_notes,
    :verified_at,
    :published_at,
    :cast
  ]

  @doc """
  Content changeset for creating or updating a story from generic input.

  Casts only content fields (`title_zh`, `title_en`, `description`, `hsk_level`,
  `cover_image_url`). Publishing/verification/lifecycle fields (`author_id`,
  `status`, `source`, `verification_status`, `verification_notes`, `verified_at`,
  `published_at`) cannot be mass-assigned through this changeset; use
  `system_changeset/2`, `publish_changeset/2`, or `verification_changeset/2`
  from trusted server-side flows.

  `title_zh` and `hsk_level` (1..9) are required.
  """
  def changeset(story, attrs) do
    story
    |> cast(attrs, @content_fields)
    |> common_validations()
  end

  @doc """
  Internal/system changeset used by content generation and seed restoration.

  Casts content and privileged lifecycle fields. Never pass user-controlled
  params to this changeset.
  """
  def system_changeset(story, attrs) do
    story
    |> cast(attrs, @content_fields ++ @privileged_fields)
    |> common_validations()
  end

  @doc """
  Verification result changeset used by the content verification pipeline.

  Casts only `verification_status`, `verification_notes`, and `verified_at`.
  """
  def verification_changeset(story, attrs) do
    story
    |> cast(attrs, [:verification_status, :verification_notes, :verified_at])
    |> validate_required([:verification_status])
    |> validate_inclusion(:verification_status, @verification_statuses)
  end

  @doc """
  Publication changeset used by `LanguageApp.Library.publish_story/1`.

  Casts only `status` and `published_at`.
  """
  def publish_changeset(story, attrs) do
    story
    |> cast(attrs, [:status, :published_at])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
  end

  defp common_validations(changeset) do
    changeset
    |> validate_required([:title_zh, :hsk_level, :status, :source, :verification_status])
    |> validate_length(:title_zh, min: 1, max: 200)
    |> validate_length(:title_en, max: 200)
    |> validate_number(:hsk_level, greater_than_or_equal_to: 1, less_than_or_equal_to: 9)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:source, @sources)
    |> validate_inclusion(:language_code, ~w(zh ru es fr))
    |> validate_inclusion(:verification_status, @verification_statuses)
    |> validate_cast()
  end

  defp validate_cast(changeset) do
    case get_field(changeset, :cast) do
      nil ->
        changeset

      %{} = cast ->
        if is_list(Map.get(cast, "characters", [])) and
             is_map(Map.get(cast, "voices", %{})) do
          changeset
        else
          add_error(changeset, :cast, "must contain characters (list) and voices (map)")
        end

      _ ->
        add_error(changeset, :cast, "must be a map")
    end
  end
end
