defmodule LanguageApp.Content.Workers.VerifyStoryWorker do
  @moduledoc """
  Oban worker (queue `:verification`) that runs the independent AI verifier on
  a generated draft.

  Steps:

    1. Load the story content; re-run deterministic `Validator.validate/3`
       (defence in depth — a draft that fails is marked failed and never
       published).
    2. Call `LanguageApp.Content.Verifier.verify/3` (independent reviewer
       prompt, default model `deepseek-v4-pro`).
    3. Persist `verification_status` (`"passed"`/`"failed"`),
       `verification_notes`, `verified_at` via `Library.record_verification/2`.
    4. If both deterministic validation and AI verification pass, publish
       automatically via `Pipeline.maybe_publish/1` once audio/timings are also
       complete. If audio is not ready yet the story stays a draft and
       `GenerateAudioWorker` triggers publication when it finishes.
    5. On failure, the story is marked `"failed"` (left as a draft) and a
       bounded regeneration job (`GenerateStoryWorker`) is enqueued with the
       failure notes as feedback, up to `@max_regenerations` times. Once the
       limit is reached the failed draft stays as-is with clear notes.

  Transport/verifier response errors return `{:error, reason}` so Oban retries
  up to `max_attempts: 3`; deterministic/verifier rejections are handled by the
  bounded regeneration flow above.

  Unique for `[story_id]` during a 24h period.
  """

  use Oban.Worker,
    queue: :verification,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:story_id]]

  require Logger

  alias LanguageApp.Content.{Cast, Pipeline, StoryLength, Verifier}
  alias LanguageApp.Content.Workers.{GenerateStoryWorker, JobEnqueuer}
  alias LanguageApp.CustomStories
  alias LanguageApp.Languages
  alias LanguageApp.Library

  @max_regenerations 2
  @regeneration_limit_note "Regeneration limit reached; story left as a draft for inspection."

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    story_id = parse_id(args["story_id"])

    case story_id && Library.get_story_with_content(story_id) do
      nil ->
        {:cancel, "story not found: #{inspect(args["story_id"])}"}

      story ->
        regeneration_attempt = parse_non_neg_int(args["regeneration_attempt"])
        story_json = story_payload(story)
        language = story.language_code || "zh"
        level = story.hsk_level
        tokenizer = Languages.tokenizer(language)
        validator = Languages.validator(language)
        index = tokenizer.load_index()

        validation_opts =
          custom_story_validation_opts(story, args) ++ [language: language]

        validation = validator.validate(story_json, level, index, validation_opts)

        if validation.valid? do
          case Verifier.verify(story_json, level, validation_opts ++ [stats: validation.stats]) do
            {:ok, verification} ->
              passed = verification.passed
              verified_at = DateTime.utc_now() |> DateTime.truncate(:second)
              notes = Verifier.notes(verification)

              attrs = %{
                verification_status: if(passed, do: "passed", else: "failed"),
                verification_notes: notes,
                verified_at: verified_at
              }

              with {:ok, updated} <- Library.record_verification(story, attrs) do
                if passed do
                  publish_result(updated, verification.score)
                else
                  handle_verification_failure(
                    story,
                    updated,
                    regeneration_attempt,
                    notes,
                    args,
                    verification.score
                  )
                end
              else
                {:error, changeset} -> {:error, {:story_update_failed, changeset.errors}}
              end

            {:error, reason} ->
              # Verifier transport/schema error: transient, let Oban retry.
              {:error, {:verifier_error, reason}}
          end
        else
          notes = "Deterministic validation failed:\n" <> validation.feedback
          verified_at = DateTime.utc_now() |> DateTime.truncate(:second)

          attrs = %{
            verification_status: "failed",
            verification_notes: String.slice(notes, 0, 2000),
            verified_at: verified_at
          }

          case Library.record_verification(story, attrs) do
            {:ok, updated} ->
              handle_verification_failure(
                story,
                updated,
                regeneration_attempt,
                notes,
                args,
                nil
              )

            {:error, changeset} ->
              {:error, {:story_update_failed, changeset.errors}}
          end
        end
    end
  end

  defp publish_result(updated, score) do
    case Pipeline.maybe_publish(updated.id) do
      {:ok, result_story} ->
        {:ok,
         %{
           story_id: updated.id,
           passed: true,
           status: result_story.status,
           score: score
         }}

      {:error, reason} ->
        {:error, {:publish_failed, reason}}
    end
  end

  defp handle_verification_failure(story, updated, attempt, notes, args, score) do
    can_regenerate? = story.source in ["generated", "custom"] and attempt < @max_regenerations

    if can_regenerate? do
      next_attempt = attempt + 1
      base_slug = base_slug(args, story)
      next_slug = "#{base_slug}-r#{next_attempt}"

      regen_args =
        %{
          "language" => story.language_code || "zh",
          "hsk_level" => story.hsk_level,
          "slug" => next_slug,
          "base_slug" => base_slug,
          "key_prefix" => args["key_prefix"] || default_key_prefix(story),
          "regeneration_attempt" => next_attempt,
          "feedback" => String.slice(notes, 0, 2000)
        }
        |> maybe_put("request_id", args["request_id"])
        |> maybe_put("voice", args["voice"])

      case enqueue_regeneration(regen_args) do
        :ok ->
          {:ok,
           %{
             story_id: story.id,
             passed: false,
             status: updated.status,
             score: score,
             regenerated: true,
             regeneration_attempt: next_attempt
           }}

        {:error, reason} ->
          {:error, {:regeneration_enqueue_failed, reason}}
      end
    else
      updated = maybe_append_limit_note(story, updated)

      if updated.source == "custom" do
        CustomStories.mark_failed_for_story(updated, updated.verification_notes || notes)
      end

      {:ok,
       %{
         story_id: story.id,
         passed: false,
         status: updated.status,
         score: score,
         regenerated: false,
         regeneration_attempt: attempt
       }}
    end
  end

  defp maybe_append_limit_note(story, updated) do
    if story.source in ["generated", "custom"] do
      notes = String.trim(to_string(updated.verification_notes || ""))

      notes =
        if notes == "",
          do: @regeneration_limit_note,
          else: notes <> "\n" <> @regeneration_limit_note

      case Library.record_verification(updated, %{
             verification_status: updated.verification_status,
             verification_notes: notes,
             verified_at: updated.verified_at
           }) do
        {:ok, saved} -> saved
        {:error, _} -> updated
      end
    else
      updated
    end
  end

  defp custom_story_validation_opts(%{source: "custom"} = story, args) do
    request =
      case parse_id(args["request_id"]) do
        nil ->
          CustomStories.get_request_by_story_id(story.id)

        request_id ->
          CustomStories.get_request(request_id) || CustomStories.get_request_by_story_id(story.id)
      end

    length_opts =
      case request do
        %{max_story_tokens: max_tokens} when is_integer(max_tokens) ->
          StoryLength.options(max_tokens)

        _ ->
          []
      end

    # Custom stories must never fail publication solely because learner-chosen
    # words are above the chosen level, unlevelled, or not in the dictionary;
    # the generator prompt still asks for level-appropriate vocabulary.
    length_opts ++
      [
        max_out_of_level_tokens: 1_000_000,
        max_level_delta: 9,
        allow_unknown_words: true,
        allow_custom_characters: true,
        soft_level: true
      ]
  end

  defp custom_story_validation_opts(_story, _args), do: []

  defp default_key_prefix(story) do
    language = story.language_code || "zh"

    case {story.source, LanguageApp.Languages.code_or_default(language)} do
      {"custom", "zh"} -> "custom"
      {"custom", code} -> "#{code}/custom"
      {_, "zh"} -> "seed"
      {_, code} -> LanguageApp.Languages.data(code)[:storage_prefix] || "seed"
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp enqueue_regeneration(args) do
    case JobEnqueuer.insert(GenerateStoryWorker, args) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "VerifyStoryWorker could not enqueue regeneration for story args #{inspect(Map.take(args, ["hsk_level", "slug"]))}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp base_slug(args, story) do
    cond do
      is_binary(args["base_slug"]) and args["base_slug"] != "" ->
        args["base_slug"]

      is_binary(args["slug"]) and args["slug"] != "" ->
        args["slug"]

      true ->
        prefix =
          story.language_code
          |> then(&LanguageApp.Languages.code_or_default(&1))
          |> then(&LanguageApp.Languages.data(&1)[:slug_prefix])
          |> Kernel.||("hsk")

        case story.cover_image_url do
          cover when is_binary(cover) ->
            case Regex.run(~r{/covers/(.+)\.svg$}, cover) do
              [_, slug] -> slug
              _ -> "#{prefix}#{story.hsk_level}-story-#{story.id}"
            end

          _ ->
            "#{prefix}#{story.hsk_level}-story-#{story.id}"
        end
    end
  end

  @doc "Builds the plain story JSON payload passed to the verifier."
  @spec story_payload(LanguageApp.Library.Story.t()) :: map()
  def story_payload(story) do
    chapters =
      (story.chapters || [])
      |> Enum.sort_by(& &1.position)
      |> Enum.map(fn chapter ->
        sentences =
          (chapter.sentences || [])
          |> Enum.sort_by(& &1.position)
          |> Enum.map(fn sentence ->
            %{
              "speaker" => sentence.speaker || "narrator",
              "zh_text" => sentence.zh_text,
              "pinyin" => sentence.pinyin,
              "en_text" => sentence.en_text
            }
          end)

        %{
          "title_zh" => chapter.title_zh,
          "title_en" => chapter.title_en,
          "sentences" => sentences
        }
      end)

    payload = %{
      "title_zh" => story.title_zh,
      "title_en" => story.title_en,
      "description" => story.description,
      "characters" => Cast.character_entries(story.cast),
      "chapters" => chapters
    }

    case Cast.gender(story.cast, Cast.narrator()) do
      gender when is_binary(gender) -> Map.put(payload, "narrator_gender", gender)
      _ -> payload
    end
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp parse_id(_), do: nil

  defp parse_non_neg_int(value) when is_integer(value) and value >= 0, do: value

  defp parse_non_neg_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} when int >= 0 -> int
      _ -> 0
    end
  end

  defp parse_non_neg_int(_), do: 0
end
