defmodule LanguageApp.Content.Workers.GenerateStoryWorker do
  @moduledoc """
  Oban worker (queue `:content`) that generates a story draft:

    1. `Pipeline.generate_draft/2` - LLM generation + deterministic validation
       with bounded feedback retries (no AI verifier yet).
    2. Persists the draft (`source: "generated"`, `status: "draft"`,
       `verification_status: "pending"`) with chapters, sentences, tokens and a
       cover.
    3. Enqueues `GenerateAudioWorker` (queue `:audio`) and
       `VerifyStoryWorker` (queue `:verification`), both unique per story.

  Regeneration attempts are triggered by `VerifyStoryWorker` when the AI
  verifier rejects a story. They pass `"feedback"` and `"regeneration_attempt"`
  in the job args; the attempt counter is part of the unique key and bounded by
  `VerifyStoryWorker`.

  If generation/validation fails after retries, a failed draft story is kept
  (`verification_status: "failed"`, notes explaining the failure) and the job
  is cancelled so it does not burn retries on deterministic failures.

  Custom-story requests (`args["request_id"]`) run through the same worker: it
  loads the `CustomStories.Request`, uses its word list as `target_words`,
  includes the user's known/learning words as `preferred_words`, persists the
  draft with `source: "custom"` + `author_id`, and propagates the request id
  and chosen voice to the audio/verification jobs. Request status transitions
  are broadcast over PubSub.

  Unique for `[hsk_level, slug, regeneration_attempt, request_id]` during a
  24h period; `max_attempts: 3` (Oban default exponential backoff retries
  transient failures).
  """

  use Oban.Worker,
    queue: :content,
    max_attempts: 3,
    unique: [
      period: 86_400,
      keys: [:language, :hsk_level, :slug, :regeneration_attempt, :request_id]
    ]

  require Logger

  alias LanguageApp.Content.{Pipeline, Speech, StoryLength, Workers}
  alias LanguageApp.CustomStories
  alias LanguageApp.Languages
  alias LanguageApp.CustomStories.Request
  alias LanguageApp.Library

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"request_id" => request_id} = args} = job) do
    case parse_id(request_id) do
      nil ->
        {:cancel, "invalid custom request_id: #{inspect(request_id)}"}

      id ->
        attempt = Map.get(job, :attempt) || 1
        max_attempts = Map.get(job, :max_attempts) || 3
        perform_custom(id, args, attempt, max_attempts)
    end
  end

  def perform(%Oban.Job{args: args}) do
    perform_standard(args)
  end

  defp perform_standard(args) do
    language = args["language"] || "zh"
    level = parse_level(args["hsk_level"])
    slug = args["slug"] || default_slug(language, level)

    if level_valid?(language, level) do
      key_prefix = args["key_prefix"] || Languages.data(language)[:storage_prefix]
      regeneration_attempt = parse_non_neg_int(args["regeneration_attempt"])
      base_slug = args["base_slug"] || slug

      opts = [
        slug: slug,
        language: language,
        source: "generated",
        key_prefix: key_prefix,
        feedback: normalize_feedback(args["feedback"]),
        avoid_words: normalize_avoid_words(args["avoid_words"])
      ]

      persist_opts =
        Keyword.put(opts, :after_persist, fn story ->
          with :ok <- enqueue_audio(story.id, slug, args) do
            enqueue_verification(story.id, %{
              "language" => language,
              "slug" => slug,
              "base_slug" => base_slug,
              "key_prefix" => key_prefix,
              "regeneration_attempt" => regeneration_attempt
            })
          end
        end)

      case Pipeline.generate_draft(level, opts) do
        {:ok, draft} ->
          case Pipeline.persist_draft(level, draft, persist_opts) do
            {:ok, story} ->
              {:ok,
               %{
                 story_id: story.id,
                 slug: slug,
                 level: level,
                 regeneration_attempt: regeneration_attempt
               }}

            {:error, {:after_persist_failed, reason}} ->
              {:error, {:prerequisite_enqueue_failed, reason}}

            {:error, reason} ->
              failure_notes = "Persisting draft failed: #{inspect(reason)}"

              record_failed_draft(level, slug, failure_notes, regeneration_attempt,
                language: language
              )

              {:cancel, failure_notes}
          end

        {:error, failure} ->
          notes = failure_notes(level, failure, language)
          record_failed_draft(level, slug, notes, regeneration_attempt, language: language)
          {:cancel, notes}
      end
    else
      {:cancel, "invalid hsk_level: #{inspect(args["hsk_level"])}"}
    end
  end

  ## Custom stories

  defp perform_custom(request_id, args, attempt, max_attempts) do
    case CustomStories.get_request(request_id) do
      nil ->
        {:cancel, "custom story request not found: #{inspect(request_id)}"}

      %Request{status: "published", story_id: story_id} ->
        {:ok, %{request_id: request_id, story_id: story_id, skipped: true}}

      %Request{} = request ->
        perform_custom_request(request, args, attempt, max_attempts)
    end
  end

  defp perform_custom_request(%Request{} = request, args, attempt, max_attempts) do
    language = request.language_code || "zh"
    level = request.hsk_level

    if level_valid?(language, level) do
      _ = CustomStories.mark_processing(request)

      regeneration_attempt = parse_non_neg_int(args["regeneration_attempt"])
      base_slug = args["base_slug"] || "custom-#{request.id}"

      slug =
        args["slug"] ||
          if(regeneration_attempt > 0,
            do: "#{base_slug}-r#{regeneration_attempt}",
            else: base_slug
          )

      key_prefix =
        args["key_prefix"] ||
          case Languages.code_or_default(language) do
            "zh" -> "custom"
            code -> "#{code}/custom"
          end

      case custom_generation_inputs(request, level, language) do
        {:ok, {target_words, preferred_words, story_prompt}} ->
          opts =
            [
              slug: slug,
              language: language,
              source: "custom",
              author_id: request.user_id,
              key_prefix: key_prefix,
              target_words: target_words,
              target_word_mode: if(target_words == [], do: nil, else: :primary),
              candidate_count: if(target_words == [], do: 1, else: 3),
              preferred_words: preferred_words,
              story_prompt: story_prompt,
              story_format: request.format,
              custom_title: request.title,
              feedback: normalize_feedback(args["feedback"]),
              avoid_words: normalize_avoid_words(args["avoid_words"]),
              relax_level: true,
              allow_custom_characters: true,
              deepseek_opts: [
                max_tokens: StoryLength.max_output_tokens(request.max_story_tokens)
              ]
            ]
            |> Keyword.merge(StoryLength.options(request.max_story_tokens))

          generate_custom_draft(
            level,
            opts,
            request,
            slug,
            key_prefix,
            base_slug,
            regeneration_attempt,
            attempt,
            max_attempts
          )

        {:error, notes} ->
          _ = CustomStories.mark_failed(request, notes)
          {:cancel, notes}
      end
    else
      notes = "invalid level: #{inspect(request.hsk_level)}"
      _ = CustomStories.mark_failed(request, notes)
      {:cancel, notes}
    end
  end

  defp custom_generation_inputs(%Request{kind: "prompt"} = request, level, language) do
    preferred_words =
      CustomStories.preferred_words(request.user_id, request.vocab_preference, level,
        language: language
      )

    {:ok, {[], preferred_words, request.prompt}}
  end

  defp custom_generation_inputs(%Request{kind: "known_words"} = request, level, language) do
    tag_ids = request.tag_ids || []

    words =
      CustomStories.known_words(request.user_id, level,
        language: language,
        tag_ids: tag_ids
      )

    words =
      if words == [] and tag_ids != [] do
        # Categories may have been deleted between queueing and generation.
        # Fall back to the full saved word list instead of failing the request.
        CustomStories.known_words(request.user_id, level, language: language)
      else
        words
      end

    case words do
      [] ->
        label = Languages.level_label(language, level)
        {:error, "No words in the word list at or below #{label}; save some words first."}

      words ->
        target_words = CustomStories.feasible_target_words(words, request.max_story_tokens)
        {:ok, {target_words, [], nil}}
    end
  end

  defp custom_generation_inputs(%Request{} = request, level, language) do
    preferred_words =
      if request.vocab_preference == "level" do
        []
      else
        CustomStories.preferred_words(request.user_id, request.vocab_preference, level,
          language: language
        )
      end

    tag_ids = request.tag_ids || []

    tag_words =
      if tag_ids == [] do
        []
      else
        CustomStories.tagged_words(request.user_id, tag_ids, language: language, level: level)
      end

    words =
      (request.word_list || [])
      |> Kernel.++(tag_words)
      |> Enum.uniq()

    target_words = CustomStories.feasible_target_words(words, request.max_story_tokens)

    if target_words == [] do
      {:error,
       "No recognized words remain in this word-list request; add words or choose another category."}
    else
      {:ok, {target_words, preferred_words, nil}}
    end
  end

  defp generate_custom_draft(
         level,
         opts,
         request,
         slug,
         key_prefix,
         base_slug,
         regeneration_attempt,
         attempt,
         max_attempts
       ) do
    language = request.language_code || "zh"

    case Pipeline.generate_draft(level, opts) do
      {:ok, draft} ->
        persist_custom_draft(
          level,
          draft,
          opts,
          request,
          slug,
          key_prefix,
          base_slug,
          regeneration_attempt
        )

      {:error, %{stage: :generation} = failure} when attempt < max_attempts ->
        Logger.warning(
          "Custom story request #{request.id} generation attempt #{attempt}/#{max_attempts} failed transiently: #{inspect(Map.get(failure, :reason))}"
        )

        {:error, {:generation_failed, Map.get(failure, :reason)}}

      {:error, failure} ->
        notes = failure_notes(level, failure, language)

        record_failed_draft(level, slug, notes, regeneration_attempt,
          language: language,
          source: "custom",
          author_id: request.user_id
        )

        _ = CustomStories.mark_failed(request, notes)
        {:cancel, notes}
    end
  end

  defp persist_custom_draft(
         level,
         draft,
         opts,
         request,
         slug,
         key_prefix,
         base_slug,
         regeneration_attempt
       ) do
    language = request.language_code || "zh"
    voice = Speech.resolve_voice(request.voice, language)

    total_tokens = get_in(draft.validation.stats, [:total_tokens]) || 0

    persist_opts =
      Keyword.put(opts, :after_persist, fn story ->
        with {:ok, attached_request} <-
               CustomStories.attach_story(request, story.id, broadcast: false),
             {:ok, attached_request} <-
               CustomStories.settle_credit_charge(attached_request, total_tokens) do
          audio_args =
            %{"story_id" => story.id, "slug" => slug}
            |> Map.put("key_prefix", key_prefix)
            |> Map.put("voice", voice)
            |> Map.put("request_id", attached_request.id)

          verify_args = %{
            "story_id" => story.id,
            "language" => language,
            "slug" => slug,
            "base_slug" => base_slug,
            "key_prefix" => key_prefix,
            "regeneration_attempt" => regeneration_attempt,
            "request_id" => attached_request.id,
            "voice" => voice
          }

          with :ok <- insert_job(Workers.GenerateAudioWorker, audio_args) do
            insert_job(Workers.VerifyStoryWorker, verify_args)
          end
        else
          {:error, %Ecto.Changeset{} = changeset} ->
            {:error, {:attach_failed, changeset}}

          {:error, reason} ->
            {:error, reason}
        end
      end)

    case Pipeline.persist_draft(level, draft, persist_opts) do
      {:ok, story} ->
        updated_request = CustomStories.get_request(request.id) || request

        CustomStories.broadcast_request_update(%{
          updated_request
          | story_id: story.id,
            status: "processing",
            error: nil
        })

        {:ok,
         %{
           story_id: story.id,
           request_id: request.id,
           slug: slug,
           level: level,
           regeneration_attempt: regeneration_attempt
         }}

      {:error, {:after_persist_failed, {:attach_failed, changeset}}} ->
        notes = "Attaching custom request failed: #{inspect(changeset.errors)}"
        _ = CustomStories.mark_failed(request, notes)
        {:cancel, notes}

      {:error, {:after_persist_failed, :insufficient_credits}} ->
        notes = "Not enough credits to fund the regenerated story."

        record_failed_draft(level, slug, notes, regeneration_attempt,
          language: language,
          source: "custom",
          author_id: request.user_id
        )

        _ = CustomStories.mark_failed(request, notes)
        {:cancel, notes}

      {:error, {:after_persist_failed, reason}} ->
        {:error, {:prerequisite_enqueue_failed, reason}}

      {:error, reason} ->
        notes = "Persisting draft failed: #{inspect(reason)}"

        record_failed_draft(level, slug, notes, regeneration_attempt,
          language: language,
          source: "custom",
          author_id: request.user_id
        )

        _ = CustomStories.mark_failed(request, notes)
        {:cancel, notes}
    end
  end

  ## Internal

  defp enqueue_audio(story_id, slug, args) do
    args =
      %{"story_id" => story_id, "slug" => slug}
      |> maybe_put("key_prefix", args["key_prefix"])
      |> maybe_put("voice", args["voice"])
      |> maybe_put("request_id", args["request_id"])

    insert_job(Workers.GenerateAudioWorker, args)
  end

  defp enqueue_verification(story_id, extra_args) do
    insert_job(Workers.VerifyStoryWorker, Map.put(extra_args, "story_id", story_id))
  end

  defp insert_job(worker, args), do: Workers.JobEnqueuer.insert(worker, args)

  defp record_failed_draft(level, slug, notes, regeneration_attempt, extra) do
    language = Keyword.get(extra, :language, "zh")
    label = Languages.level_label(language, level)

    title_zh =
      case language do
        "ru" -> "Незавершённая история (#{label})"
        "es" -> "Historia sin terminar (#{label})"
        "fr" -> "Histoire inachevée (#{label})"
        _ -> "未完成的故事（#{label}）"
      end

    title_en = "Unfinished Story (#{label})"

    attempts_note =
      if regeneration_attempt > 0,
        do: "Regeneration attempt #{regeneration_attempt}. ",
        else: ""

    attrs = %{
      language_code: language,
      title_zh: title_zh,
      title_en: title_en,
      description: "Automatic generation failed and was kept as a failed draft for inspection.",
      hsk_level: level,
      status: "draft",
      source: Keyword.get(extra, :source, "generated"),
      verification_status: "failed",
      verification_notes:
        attempts_note <> "slug=#{slug}\n" <> String.slice(to_string(notes), 0, 1800)
    }

    attrs = maybe_put(attrs, :author_id, Keyword.get(extra, :author_id))

    case Library.system_create_story(attrs) do
      {:ok, _story} ->
        :ok

      {:error, changeset} ->
        Logger.warning("could not record failed draft: #{inspect(changeset.errors)}")
    end

    :ok
  end

  defp failure_notes(level, failure, language) do
    errors_text =
      case Map.get(failure, :errors) do
        errors when is_list(errors) -> LanguageApp.Content.Validator.build_feedback(errors)
        _ -> ""
      end

    label = Languages.level_label(language, level)
    message = "#{failure.stage}: #{inspect(Map.get(failure, :reason))}"
    String.slice("#{label} generation failed. #{message}\n#{errors_text}", 0, 1800)
  end

  defp level_valid?(language, level) do
    is_integer(level) and level in Languages.levels(language)
  end

  defp default_slug(language, level) do
    prefix = Languages.data(language)[:slug_prefix] || "hsk"
    "#{prefix}#{level}-#{System.unique_integer([:positive])}"
  end

  defp normalize_feedback(feedback) when is_binary(feedback) do
    case String.trim(feedback) do
      "" -> nil
      trimmed -> String.slice(trimmed, 0, 2000)
    end
  end

  defp normalize_feedback(_), do: nil

  defp normalize_avoid_words(words) when is_list(words) do
    cleaned =
      words |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    if cleaned == [], do: nil, else: Enum.uniq(cleaned)
  end

  defp normalize_avoid_words(_), do: nil

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp parse_id(_), do: nil

  defp parse_level(level) when is_integer(level), do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(level) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp parse_level(_), do: nil

  defp parse_non_neg_int(value) when is_integer(value) and value >= 0, do: value

  defp parse_non_neg_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} when int >= 0 -> int
      _ -> 0
    end
  end

  defp parse_non_neg_int(_), do: 0

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, []), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
