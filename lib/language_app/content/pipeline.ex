defmodule LanguageApp.Content.Pipeline do
  @moduledoc """
  End-to-end content generation pipeline for the Mandarin graded reader.

  Stages:

    1. **Generate text** via `LanguageApp.Content.DeepSeek.generate_story/2`
       with HSK-level vocabulary/grammar/style guidance, allowed vocabulary,
       optional target words and retry feedback.
    2. **Deterministic validation** via `LanguageApp.Content.Validator`. On
       schema/vocabulary/pinyin/translation/structure errors, retry generation
       with the validator's feedback (bounded by `:max_attempts`, default 3).
    3. **Independent AI verification** via `LanguageApp.Content.Verifier`
       (separate call, default model `deepseek-v4-pro`). On failure, retry
       generation with the verifier issues (still bounded by `:max_attempts`).
    4. **Audio + timings**: per-sentence TTS through `LanguageApp.Content.Speech`
       (`Task.async_stream` with `max_concurrency: 4` by default), normalized
       timings mapped to tokens by grapheme offsets (`LanguageApp.Content.Timing`),
       MP3 clips stored via `LanguageApp.Storage.put/3`, plus a concatenated
       chapter MP3 per chapter.
    5. **Cover**: deterministic warm SVG via `LanguageApp.Content.Cover`.
    6. **Auto-publish**: only when deterministic validation and AI verification
       both pass. The returned story record has `status: "published"`,
       `verification_status: "passed"` and `verified_at`/`published_at` set.
       Otherwise the pipeline returns an error (workers persist a failed draft
       with notes instead).

  ## Audio/timing contract

  * Sentence clips are stored at
    `<prefix>/audio/<slug>/chapter-<n>/sentence-<m>.mp3` (1-based in keys) and
    referenced by `sentences.audio_url`.
  * `sentences.audio_start_ms`/`audio_end_ms` are the sentence clip's offsets
    **within the concatenated chapter MP3** (which starts at 0 for sentence 1).
  * `tokens.start_ms`/`end_ms` are **relative to the sentence clip** (0 at the
    start of `sentences.audio_url`). To highlight while playing chapter audio,
    add `sentence.audio_start_ms`.
  * Chapter audio is the raw byte concatenation of the chapter's sentence MP3
    clips (same output format from Azure, so MP3 frames concatenate cleanly
    across voices and durations add up); `chapters.audio_duration_ms` is the
    sum of sentence clip durations.
  * Each story has a cast (narrator + up to 3 HSK role-noun characters) and a
    persisted voice map. Every sentence is synthesized with its speaker's
    voice (`sentence.speaker`), so a character sounds the same throughout the
    story while stories vary. Custom stories pass `speech_opts[:main_voice]`
    for the narrator; character voices are chosen randomly with
    gender-appropriate preferences. Pin a single voice with
    `speech_opts[:voice]` or `AZURE_SPEECH_VOICE` to opt out of multi-voice
    assignment.
  * Each distinct dictionary word used by a story also gets a standalone
    pronunciation clip (`<prefix>/audio/words/<hash>.mp3`) via
    `LanguageApp.Content.WordAudio`, stored on `dictionary_entries.audio_url`
    and included in the manifest record under `"word_audio"`. Flashcards play
    this dedicated clip instead of slicing robot-like timings out of the
    sentence clip.

  ## Options

    * `:slug` - stable slug for storage keys/manifest
    * `:key_prefix` - storage prefix, default `"seed"`
    * `:max_attempts` - generation attempts per story (default 3)
    * `:dictionary_index` - preloaded `Tokenizer.index()` (default DB index)
    * `:deepseek` - DeepSeek adapter module override
    * `:deepseek_opts` - extra options passed to the adapter
    * `:speech` - Speech adapter module override
    * `:speech_opts` - extra options passed to Speech
    * `:tts_concurrency` - TTS parallelism (default 4)
    * `:target_words` - custom-story learner word pool (used as context, not
      all words are required)
    * `:required_words` - optional list of Simplified words or entry maps that
      must each appear in the story (coverage-targeted generation)
    * `:target_word_mode` - `:primary` turns `:target_words` into the story's
      primary mandate (custom stories): prompts prioritise the selected words
      and candidate ranking maximises how many appear
    * `:candidate_count` - number of complete story candidates to generate
      and rank (default 1; custom word-list stories use 3)
    * `:relax_level` - tolerate out-of-level dictionary words and retry
      unknown-word failures with relaxed validation (custom stories never
      fail solely because learner words are hard/above level)
    * `:preferred_words` - optional preferred vocabulary from the learner's
      known/learning words
    * `:custom_title` - optional learner-chosen story title applied verbatim to
      the matching title field
    * `:story_prompt` - optional learner-written story prompt/premise
    * `:story_format` - `"story"` (single narrator) or `"dialogue"
      (multi-voice dialogue)
    * `:source` - story source, default `"seed"`
    * `:author_id` - optional user id for user-submitted custom stories
    * `:allowed_words` / `:prompt_word_limit` / `:prompt_word_max_level` -
      control the vocabulary list embedded in the generation prompt
    * `:min_tokens_total` / `:max_tokens_total` /
      `:min_sentences_per_chapter` / `:max_sentences_per_chapter` /
      `:chapter_count` - structure and story-length constraints passed to the
      prompt, validator, and verifier (used by custom-story length controls)
    * `:max_out_of_level_tokens` / `:max_level_delta` - deterministic validator
      overrides (see `LanguageApp.Content.Validator`)
    * `:verifier_min_score` - minimum verifier score (default 70)
  """

  alias LanguageApp.Content.{
    Cast,
    Cover,
    DeepSeek,
    Speech,
    Timing,
    Verifier,
    WordAudio
  }

  alias LanguageApp.Languages

  alias LanguageApp.CustomStories
  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.Repo
  alias LanguageApp.Storage

  @default_max_attempts 3
  @default_tts_concurrency 4
  @default_prompt_word_limit 6000
  @default_prompt_word_max_level 6
  @default_key_prefix "seed"

  @type failure :: %{
          stage: atom(),
          reason: term(),
          attempts: [map()],
          errors: [map()] | nil,
          verification: map() | nil
        }

  ## Full pipeline

  @doc """
  Generates one complete, verified, published story record (manifest shape)
  with audio, timings and cover stored via `LanguageApp.Storage`.

  Returns `{:ok, story_record}` or `{:error, failure}`.
  """
  @spec generate_story(1..9, keyword()) :: {:ok, map()} | {:error, failure()}
  def generate_story(level, opts \\ []) when is_integer(level) do
    language = Keyword.get(opts, :language, "zh")
    opts = Keyword.put_new(opts, :key_prefix, default_key_prefix(language))

    with {:ok, text_result} <- generate_text(level, opts) do
      slug =
        Keyword.get(opts, :slug) ||
          default_slug(level, text_result.story, Keyword.get(opts, :language, "zh"))

      opts = Keyword.put(opts, :slug, slug)
      record = build_record(level, text_result, opts)

      with {:ok, record} <- attach_audio(record, opts),
           {:ok, cover_key} <- Cover.put(record, opts) do
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        record =
          record
          |> Map.put("cover_image_url", cover_key)
          |> Map.put("status", "published")
          |> Map.put("verification_status", "passed")
          |> Map.put("verified_at", DateTime.to_iso8601(now))
          |> Map.put("published_at", DateTime.to_iso8601(now))
          |> Map.put(
            "verification",
            Map.put(
              record["verification"] || %{},
              "verified_at",
              DateTime.to_iso8601(now)
            )
          )

        {:ok, record}
      else
        {:error, %{stage: _} = failure} ->
          {:error, failure}

        {:error, reason} ->
          {:error,
           %{
             stage: :audio_or_cover,
             reason: reason,
             attempts: text_result.attempts,
             errors: nil,
             verification: nil
           }}
      end
    end
  end

  @doc """
  Runs only the text generation stage: LLM generation + deterministic
  validation retries + independent AI verification.

  Returns `{:ok, %{story, validation, verification, attempts, history}}` or
  `{:error, failure}`.
  """
  @spec generate_text(1..9, keyword()) :: {:ok, map()} | {:error, failure()}
  def generate_text(level, opts \\ []) when is_integer(level) do
    language = Keyword.get(opts, :language, "zh")
    tokenizer = Languages.tokenizer(language)

    index =
      Keyword.get_lazy(opts, :dictionary_index, fn -> tokenizer.load_index(language: language) end)

    max_attempts = Keyword.get(opts, :max_attempts, @default_max_attempts)
    deepseek_opts = deepseek_opts(Keyword.put(opts, :language, language))

    base_prompt_opts =
      [
        language: language,
        allowed_words: allowed_words_for(level, index, opts),
        partial_word_list:
          level > Keyword.get(opts, :prompt_word_max_level, @default_prompt_word_max_level),
        target_words: Keyword.get(opts, :target_words) || [],
        target_word_mode: Keyword.get(opts, :target_word_mode),
        required_words: Keyword.get(opts, :required_words) || [],
        preferred_words: Keyword.get(opts, :preferred_words) || [],
        custom_title: Keyword.get(opts, :custom_title),
        story_prompt: Keyword.get(opts, :story_prompt),
        authored_source: Keyword.get(opts, :authored_source),
        story_format: Keyword.get(opts, :story_format),
        chapter_count: Keyword.get(opts, :chapter_count),
        min_sentences_per_chapter: Keyword.get(opts, :min_sentences_per_chapter),
        max_sentences_per_chapter: Keyword.get(opts, :max_sentences_per_chapter),
        min_tokens_total: Keyword.get(opts, :min_tokens_total),
        max_tokens_total: Keyword.get(opts, :max_tokens_total)
      ]

    verifier_opts =
      deepseek_opts ++
        [
          language: language,
          target_words: Keyword.get(opts, :target_words) || [],
          target_word_mode: Keyword.get(opts, :target_word_mode),
          soft_level:
            Keyword.get(opts, :soft_level, false) or
              Keyword.get(opts, :relax_level, false),
          required_words: Keyword.get(opts, :required_words) || [],
          authored: Keyword.get(opts, :authored, false),
          verifier_min_score: Keyword.get(opts, :verifier_min_score, 70)
        ] ++
        Keyword.take(opts, [
          :chapter_count,
          :min_sentences_per_chapter,
          :max_sentences_per_chapter,
          :min_tokens_total,
          :max_tokens_total
        ])

    validator_opts =
      Keyword.take(opts, [
        :min_tokens_total,
        :max_tokens_total,
        :chapter_count,
        :min_sentences_per_chapter,
        :max_sentences_per_chapter,
        :max_out_of_level_tokens,
        :max_level_delta,
        :max_unknown_words,
        :max_missing_level_words,
        :required_words,
        :max_missing_required_words,
        :authored_source,
        :allow_unknown_words,
        :allow_custom_characters,
        :max_characters,
        :min_tokens_per_sentence,
        :target_words,
        :relax_level
      ]) ++ [language: language]

    validator_opts =
      if Keyword.get(opts, :relax_level, false) do
        validator_opts
        |> Keyword.put(:max_out_of_level_tokens, 1_000_000)
        |> Keyword.put(:max_level_delta, 9)
      else
        validator_opts
      end

    attempt_loop(
      level,
      index,
      deepseek_opts,
      base_prompt_opts,
      verifier_opts,
      validator_opts,
      max_attempts,
      1,
      [],
      nil
    )
  end

  ## Text-only draft for workers (no AI verify / audio / cover)

  @doc """
  Generates a deterministic-validated draft (no AI verifier, audio or cover).
  Used by `GenerateStoryWorker`.

  Accepts `:feedback` (verifier/validator notes from a previous failed attempt),
  `:avoid_words` (words to exclude from the prompt), plus the custom-story
  options `:target_word_mode` (`:primary`), `:candidate_count` (best-of-N
  candidates ranked by selected-word coverage), and `:relax_level` (tolerate
  out-of-level and unknown/hard words with relaxed fallback).

  Returns `{:ok, %{story, validation, attempts, history}}` or
  `{:error, failure}`.
  """
  @spec generate_draft(1..9, keyword()) :: {:ok, map()} | {:error, failure()}
  def generate_draft(level, opts \\ []) when is_integer(level) do
    language = Keyword.get(opts, :language, "zh")
    tokenizer = Languages.tokenizer(language)

    index =
      Keyword.get_lazy(opts, :dictionary_index, fn -> tokenizer.load_index(language: language) end)

    max_attempts = Keyword.get(opts, :max_attempts, @default_max_attempts)
    deepseek_opts = deepseek_opts(Keyword.put(opts, :language, language))

    base_prompt_opts =
      [
        language: language,
        allowed_words: allowed_words_for(level, index, opts),
        partial_word_list:
          level > Keyword.get(opts, :prompt_word_max_level, @default_prompt_word_max_level),
        target_words: Keyword.get(opts, :target_words) || [],
        target_word_mode: Keyword.get(opts, :target_word_mode),
        required_words: Keyword.get(opts, :required_words) || [],
        preferred_words: Keyword.get(opts, :preferred_words) || [],
        custom_title: Keyword.get(opts, :custom_title),
        story_prompt: Keyword.get(opts, :story_prompt),
        story_format: Keyword.get(opts, :story_format),
        avoid_words: Keyword.get(opts, :avoid_words) || [],
        chapter_count: Keyword.get(opts, :chapter_count),
        min_sentences_per_chapter: Keyword.get(opts, :min_sentences_per_chapter),
        max_sentences_per_chapter: Keyword.get(opts, :max_sentences_per_chapter),
        min_tokens_total: Keyword.get(opts, :min_tokens_total),
        max_tokens_total: Keyword.get(opts, :max_tokens_total)
      ]

    validator_opts =
      Keyword.take(opts, [
        :min_tokens_total,
        :max_tokens_total,
        :chapter_count,
        :min_sentences_per_chapter,
        :max_sentences_per_chapter,
        :max_out_of_level_tokens,
        :max_level_delta,
        :max_unknown_words,
        :max_missing_level_words,
        :required_words,
        :max_missing_required_words,
        :allow_unknown_words,
        :allow_custom_characters,
        :max_characters,
        :min_tokens_per_sentence,
        :target_words,
        :relax_level
      ]) ++ [language: language]

    validator_opts =
      if Keyword.get(opts, :relax_level, false) do
        validator_opts
        |> Keyword.put(:max_out_of_level_tokens, 1_000_000)
        |> Keyword.put(:max_level_delta, 9)
      else
        validator_opts
      end

    target_words = Keyword.get(opts, :target_words) || []
    candidate_count = max(1, parse_positive_int(Keyword.get(opts, :candidate_count), 1))
    initial_feedback = Keyword.get(opts, :feedback)

    if candidate_count > 1 do
      candidate_draft_loop(
        level,
        index,
        deepseek_opts,
        base_prompt_opts,
        validator_opts,
        max_attempts,
        initial_feedback,
        target_words,
        candidate_count
      )
    else
      draft_loop(
        level,
        index,
        deepseek_opts,
        base_prompt_opts,
        validator_opts,
        max_attempts,
        1,
        [],
        initial_feedback
      )
    end
  end

  ## Persistence helpers

  @doc """
  Persists a validated draft (from `generate_draft/2`) as an unpublished
  `source: "generated"` story with chapters, sentences, tokens and a cover.

  Options:

    * `:after_persist` - optional 1-arity callback run inside the same
      transaction after the story tree is inserted. It must return `:ok`,
      `{:ok, term}` or `{:error, reason}`. Any error rolls back the story tree
      and returns `{:error, {:after_persist_failed, reason}}`.

  Returns `{:ok, %Story{}}` or `{:error, reason}`.
  """
  @spec persist_draft(1..9, map(), keyword()) :: {:ok, Story.t()} | {:error, term()}
  def persist_draft(level, draft, opts \\ []) when is_integer(level) do
    language = Keyword.get(opts, :language, "zh")
    opts = Keyword.put_new(opts, :key_prefix, default_key_prefix(language))
    story_json = draft.story
    validation = draft.validation

    cover_story = Map.merge(story_json, %{"hsk_level" => level, "language" => language})

    cover_key =
      case Cover.put(cover_story, opts) do
        {:ok, key} -> key
        {:error, _} -> nil
      end

    story_attrs = %{
      language_code: language,
      title_zh: story_json["title_zh"],
      title_en: story_json["title_en"],
      description: story_json["description"],
      hsk_level: level,
      cover_image_url: cover_key,
      status: "draft",
      source: Keyword.get(opts, :source, "generated"),
      author_id: Keyword.get(opts, :author_id),
      verification_status: "pending",
      verification_notes: nil,
      verified_at: nil,
      published_at: nil,
      cast: initial_cast(story_json)
    }

    transaction_result =
      Repo.transaction(fn ->
        story =
          case Library.system_create_story(story_attrs) do
            {:ok, created} -> created
            {:error, changeset} -> Repo.rollback({:story_create_failed, changeset.errors})
          end

        story_json["chapters"]
        |> Enum.with_index()
        |> Enum.each(fn {chapter, chapter_idx} ->
          chapter_tokens = Enum.at(validation.tokens, chapter_idx) || []

          chapter_struct =
            insert_or_rollback(
              Library.create_chapter(story.id, %{
                position: chapter_idx,
                title_zh:
                  chapter["title_zh"] ||
                    case language do
                      "ru" -> "Глава #{chapter_idx + 1}"
                      "es" -> "Capítulo #{chapter_idx + 1}"
                      "fr" -> "Chapitre #{chapter_idx + 1}"
                      _ -> "第#{chapter_idx + 1}章"
                    end,
                title_en: chapter["title_en"]
              }),
              :chapter_create_failed
            )

          chapter["sentences"]
          |> Enum.with_index()
          |> Enum.each(fn {sentence, sentence_idx} ->
            tokens = Enum.at(chapter_tokens, sentence_idx) || []

            sentence_hsk_level =
              Library.sentence_hsk_level_from_levels(
                Enum.map(tokens, & &1.hsk_level),
                story.hsk_level
              )

            sentence_struct =
              insert_or_rollback(
                Library.create_sentence(chapter_struct.id, %{
                  position: sentence_idx,
                  hsk_level: sentence_hsk_level,
                  zh_text: sentence["zh_text"],
                  pinyin: sentence["pinyin"],
                  en_text: sentence["en_text"],
                  speaker: sentence["speaker"] || "narrator"
                }),
                :sentence_create_failed
              )

            tokens
            |> Enum.with_index()
            |> Enum.each(fn {token, token_idx} ->
              insert_or_rollback(
                Library.create_token(sentence_struct.id, %{
                  position: token_idx,
                  surface: token.surface,
                  lemma: Map.get(token, :lemma),
                  dictionary_entry_id: token.dictionary_entry_id,
                  pinyin: token.pinyin,
                  hsk_level: token.hsk_level,
                  char_start: token.char_start,
                  char_end: token.char_end
                }),
                :token_create_failed
              )
            end)
          end)
        end)

        case run_after_persist(opts[:after_persist], story) do
          :ok -> story
          {:error, reason} -> Repo.rollback({:after_persist_failed, reason})
        end
      end)

    case transaction_result do
      {:ok, story} ->
        {:ok, story}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp run_after_persist(nil, _story), do: :ok

  defp run_after_persist(callback, story) when is_function(callback, 1) do
    case callback.(story) do
      :ok -> :ok
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, {:unexpected_after_persist_result, other}}
    end
  end

  @doc """
  Converts a loaded `%Story{}` (with preloaded ordered content) into the
  manifest-shaped record map used by `attach_audio/2` and friends.
  """
  @spec story_to_record(Story.t()) :: map()
  def story_to_record(%Story{} = story) do
    word_audio =
      (story.chapters || [])
      |> Enum.flat_map(fn chapter -> chapter.sentences || [] end)
      |> Enum.flat_map(fn sentence -> sentence.tokens || [] end)
      |> Enum.flat_map(fn token ->
        entry = Map.get(token, :dictionary_entry)
        audio_url = entry && Map.get(entry, :audio_url)

        if present_string?(audio_url) do
          [
            %{
              "simplified" => Map.get(entry, :simplified),
              "pinyin" => Map.get(entry, :pinyin) || "",
              "audio_url" => audio_url
            }
          ]
        else
          []
        end
      end)
      |> Enum.uniq_by(&{&1["simplified"], &1["pinyin"]})
      |> Enum.sort_by(&{&1["simplified"], &1["pinyin"]})

    chapters =
      (story.chapters || [])
      |> Enum.sort_by(& &1.position)
      |> Enum.map(fn chapter ->
        sentences =
          (chapter.sentences || [])
          |> Enum.sort_by(& &1.position)
          |> Enum.map(fn sentence ->
            tokens =
              (sentence.tokens || [])
              |> Enum.sort_by(& &1.position)
              |> Enum.map(fn token ->
                entry = token.dictionary_entry
                # Token structs don't declare belongs_to :dictionary_entry as
                # preloaded field in the struct? They do: belongs_to creates
                # the association field.
                %{
                  "position" => token.position,
                  "surface" => token.surface,
                  "lemma" => Map.get(token, :lemma),
                  "pinyin" => token.pinyin,
                  "hsk_level" => token.hsk_level,
                  "char_start" => token.char_start,
                  "char_end" => token.char_end,
                  "dictionary_simplified" => entry && entry.simplified,
                  "dictionary_pinyin" => entry && entry.pinyin,
                  "start_ms" => token.start_ms,
                  "end_ms" => token.end_ms
                }
              end)

            %{
              "position" => sentence.position,
              "zh_text" => sentence.zh_text,
              "pinyin" => sentence.pinyin,
              "en_text" => sentence.en_text,
              "speaker" => sentence.speaker || "narrator",
              "audio_url" => sentence.audio_url,
              "english_audio_url" => sentence.english_audio_url,
              "audio_start_ms" => sentence.audio_start_ms,
              "audio_end_ms" => sentence.audio_end_ms,
              "tokens" => tokens
            }
          end)

        %{
          "position" => chapter.position,
          "title_zh" => chapter.title_zh,
          "title_en" => chapter.title_en,
          "audio_url" => chapter.audio_url,
          "audio_duration_ms" => chapter.audio_duration_ms,
          "sentences" => sentences
        }
      end)

    %{
      "language" => story.language_code || "zh",
      "slug" => slug_from_cover(story.cover_image_url, story.id),
      "hsk_level" => story.hsk_level,
      "title_zh" => story.title_zh,
      "title_en" => story.title_en,
      "description" => story.description,
      "cover_image_url" => story.cover_image_url,
      "status" => story.status,
      "source" => story.source,
      "verification_status" => story.verification_status,
      "verification_notes" => story.verification_notes,
      "verified_at" => iso_or_nil(story.verified_at),
      "published_at" => iso_or_nil(story.published_at),
      "cast" => Cast.normalize(story.cast),
      "word_audio" => word_audio,
      "chapters" => chapters
    }
  end

  @doc """
  Writes audio keys/timings from a record map back to an existing story's
  chapters, sentences and tokens (matched by position). Used by the audio
  worker; idempotent.
  """
  @spec save_audio_to_db(integer(), map()) :: {:ok, Story.t()} | {:error, term()}
  def save_audio_to_db(story_id, record) when is_integer(story_id) and is_map(record) do
    result =
      Repo.transaction(fn ->
        story =
          case Repo.get(Story, story_id) do
            nil ->
              Repo.rollback(:story_not_found)

            story ->
              if is_map(record["cast"]) do
                case Library.system_update_story(story, %{cast: record["cast"]}) do
                  {:ok, updated} -> updated
                  {:error, changeset} -> Repo.rollback({:story_cast_update_failed, changeset})
                end
              else
                story
              end
          end

        for word_record <- record["word_audio"] || [] do
          simplified = word_record["simplified"]
          pinyin = word_record["pinyin"]
          audio_url = word_record["audio_url"]

          if is_binary(simplified) and simplified != "" and is_binary(audio_url) and
               audio_url != "" do
            case WordAudio.put_audio_url(
                   simplified,
                   pinyin,
                   audio_url,
                   record["language"] || story.language_code
                 ) do
              {:error, reason} ->
                Repo.rollback({:word_audio_update_failed, simplified, reason})

              _ ->
                :ok
            end
          end
        end

        for chapter_record <- record["chapters"] || [] do
          position = chapter_record["position"] || 0

          chapter =
            Repo.get_by(Chapter, story_id: story.id, position: position) ||
              Repo.rollback({:chapter_not_found, position})

          update_or_rollback!(
            Library.update_chapter(chapter, %{
              audio_url: chapter_record["audio_url"],
              audio_duration_ms: chapter_record["audio_duration_ms"]
            }),
            :chapter_update_failed
          )

          for sentence_record <- chapter_record["sentences"] || [] do
            s_pos = sentence_record["position"] || 0

            sentence =
              Repo.get_by(Sentence, chapter_id: chapter.id, position: s_pos) ||
                Repo.rollback({:sentence_not_found, position, s_pos})

            update_or_rollback!(
              Library.update_sentence(sentence, %{
                audio_url: sentence_record["audio_url"],
                english_audio_url: sentence_record["english_audio_url"],
                audio_start_ms: sentence_record["audio_start_ms"],
                audio_end_ms: sentence_record["audio_end_ms"]
              }),
              :sentence_update_failed
            )

            for token_record <- sentence_record["tokens"] || [] do
              t_pos = token_record["position"] || 0

              token =
                Repo.get_by(Token, sentence_id: sentence.id, position: t_pos) ||
                  Repo.rollback({:token_not_found, position, s_pos, t_pos})

              update_or_rollback!(
                Library.update_token(token, %{
                  start_ms: token_record["start_ms"],
                  end_ms: token_record["end_ms"]
                }),
                :token_update_failed
              )
            end
          end
        end

        story
      end)

    case result do
      {:ok, story} -> {:ok, story}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Returns true only when the story content is complete for publication:
  non-empty chapters, chapter audio present on every chapter, sentence audio
  present on every sentence, and integer `start_ms`/`end_ms` timings present on
  every token.

  Accepts a loaded `%Story{}` struct or a manifest-shaped record map.
  """
  @spec audio_complete?(Story.t() | map()) :: boolean()
  def audio_complete?(%Story{} = story) do
    story |> story_to_record() |> audio_complete?()
  end

  def audio_complete?(record) when is_map(record) do
    chapters = record["chapters"] || []

    chapters != [] and
      Enum.all?(chapters, fn chapter ->
        chapter_audio? = present_string?(chapter["audio_url"])
        sentences = chapter["sentences"] || []

        chapter_audio? and sentences != [] and
          Enum.all?(sentences, fn sentence ->
            sentence_audio? = present_string?(sentence["audio_url"])
            tokens = sentence["tokens"] || []

            sentence_audio? and tokens != [] and
              Enum.all?(tokens, fn token ->
                is_integer(token["start_ms"]) and is_integer(token["end_ms"])
              end)
          end)
      end)
  end

  @doc """
  Publishes a story automatically only if:

    * verification passed (`verification_status: "passed"` and `verified_at`
      set), and
    * audio/timings are complete for every chapter, sentence, and token
      (`audio_complete?/1`).

  Otherwise leaves the story as a draft (or failed) and returns it unchanged,
  so a later audio or verification worker can publish it idempotently once all
  prerequisites are met.

  Returns `{:ok, story}` or `{:error, reason}`.
  """
  @spec maybe_publish(integer()) :: {:ok, Story.t()} | {:error, term()}
  def maybe_publish(story_id) when is_integer(story_id) do
    case Library.get_story_with_content(story_id) do
      nil ->
        {:error, :not_found}

      %Story{verification_status: "passed", verified_at: %DateTime{}} = story ->
        cond do
          story.status == "published" ->
            maybe_mark_custom_published(story)
            {:ok, story}

          not audio_complete?(story) ->
            {:ok, story}

          true ->
            case Library.publish_story(story) do
              {:ok, published} = ok ->
                maybe_mark_custom_published(published)
                ok

              other ->
                other
            end
        end

      %Story{} = story ->
        {:ok, story}
    end
  end

  defp present_string?(value), do: is_binary(value) and value != ""

  defp maybe_mark_custom_published(%Story{source: "custom"} = story) do
    CustomStories.mark_published_for_story(story)
  end

  defp maybe_mark_custom_published(_story), do: :ok

  ## Audio attachment

  @doc """
  Generates sentence audio clips, normalized token timings, concatenated
  chapter MP3s, and updates the story record with storage keys.

  Returns `{:ok, record}` or `{:error, %{stage: :audio, ...}}`.
  """
  @spec attach_audio(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def attach_audio(record, opts \\ []) when is_map(record) do
    language = record["language"] || Keyword.get(opts, :language, "zh")
    slug = record["slug"] || default_slug(record["hsk_level"] || 1, record, language)
    prefix = Keyword.get(opts, :key_prefix, default_key_prefix(language))
    concurrency = Keyword.get(opts, :tts_concurrency, @default_tts_concurrency)
    speech_opts = speech_opts(opts) |> Keyword.put_new(:language, language)
    cast = Cast.assign_voices(record["cast"] || initial_cast(record), speech_opts)
    record = Map.put(record, "cast", cast)

    chapters = record["chapters"] || []

    chapters_result =
      chapters
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, []}, fn {chapter, chapter_idx}, {:ok, acc} ->
        case attach_chapter_audio(
               chapter,
               chapter_idx,
               slug,
               prefix,
               concurrency,
               speech_opts,
               cast
             ) do
          {:ok, updated_chapter} ->
            {:cont, {:ok, [updated_chapter | acc]}}

          {:error, reason} ->
            {:halt, {:error, %{stage: :audio, reason: reason, chapter: chapter_idx}}}
        end
      end)

    case chapters_result do
      {:ok, updated_chapters} ->
        record = Map.put(record, "chapters", Enum.reverse(updated_chapters))

        word_opts = [
          key_prefix: prefix,
          speech_opts: speech_opts,
          language: language,
          tts_concurrency: concurrency
        ]

        case WordAudio.ensure_entries_for_record(record, word_opts) do
          {:ok, word_audio} ->
            {:ok, Map.put(record, "word_audio", word_audio)}

          {:error, reason} ->
            {:error, %{stage: :audio, reason: reason}}
        end

      {:error, failure} ->
        {:error, failure}
    end
  end

  defp attach_chapter_audio(chapter, chapter_idx, slug, prefix, concurrency, speech_opts, cast) do
    sentences = chapter["sentences"] || []
    chapter_number = chapter_idx + 1

    results =
      sentences
      |> Enum.with_index()
      |> Task.async_stream(
        fn {sentence, sentence_idx} ->
          synthesize_sentence(
            sentence,
            chapter_number,
            sentence_idx,
            slug,
            prefix,
            speech_opts,
            cast
          )
        end,
        max_concurrency: concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    outcome =
      Enum.reduce_while(results, {:ok, []}, fn
        {:ok, {:ok, result}}, {:ok, acc} ->
          {:cont, {:ok, [result | acc]}}

        {:ok, {:error, reason}}, _acc ->
          {:halt, {:error, reason}}

        {:exit, reason}, _acc ->
          {:halt, {:error, {:tts_task_exited, reason}}}
      end)

    with {:ok, reversed_results} <- outcome do
      sentence_results = Enum.reverse(reversed_results)

      offsets =
        Timing.sentence_offsets(Enum.map(sentence_results, & &1.duration_ms))

      {updated_sentences, _} =
        sentence_results
        |> Enum.zip(offsets)
        |> Enum.map_reduce(0, fn {result, offset}, _cursor ->
          sentence = result.sentence

          updated_sentence =
            sentence
            |> Map.put("audio_url", result.clip_key)
            |> Map.put("english_audio_url", result.english_clip_key)
            |> Map.put("audio_start_ms", offset.audio_start_ms)
            |> Map.put("audio_end_ms", offset.audio_end_ms)
            |> Map.put(
              "tokens",
              apply_token_timings(sentence["tokens"] || [], result.words, result.duration_ms)
            )

          {updated_sentence, offset.audio_end_ms}
        end)

      chapter_audio = sentence_results |> Enum.map(& &1.audio) |> IO.iodata_to_binary()
      chapter_duration = offsets |> List.last() |> then(&if(&1, do: &1.audio_end_ms, else: 0))
      chapter_key = chapter_audio_key(slug, chapter_number, prefix)

      with {:ok, _} <- Storage.put(chapter_key, chapter_audio, "audio/mpeg") do
        {:ok,
         chapter
         |> Map.put("audio_url", chapter_key)
         |> Map.put("audio_duration_ms", chapter_duration)
         |> Map.put("sentences", updated_sentences)}
      else
        {:error, reason} -> {:error, {:storage_put_failed, chapter_key, reason}}
      end
    end
  end

  defp synthesize_sentence(
         sentence,
         chapter_number,
         sentence_idx,
         slug,
         prefix,
         speech_opts,
         cast
       ) do
    zh_text = sentence["zh_text"]
    speaker = sentence["speaker"] || Cast.narrator()
    voice = Cast.voice_for(cast, speaker)

    speech_opts =
      if is_binary(voice), do: Keyword.put(speech_opts, :voice, voice), else: speech_opts

    case Speech.synthesize(zh_text, speech_opts) do
      {:ok, result} ->
        sentence_number = sentence_idx + 1
        clip_key = sentence_audio_key(slug, chapter_number, sentence_number, prefix)
        tokens = sentence["tokens"] || []

        case Storage.put(clip_key, result.audio, "audio/mpeg") do
          {:ok, _key} ->
            updated_tokens = apply_token_timings(tokens, result.words, result.audio_duration_ms)

            with {:ok, english_clip_key} <-
                   attach_english_clip(
                     sentence,
                     chapter_number,
                     sentence_idx,
                     slug,
                     prefix,
                     speech_opts
                   ) do
              {:ok,
               %{
                 sentence: Map.put(sentence, "tokens", updated_tokens),
                 clip_key: clip_key,
                 english_clip_key: english_clip_key,
                 duration_ms: result.audio_duration_ms,
                 audio: result.audio,
                 words: result.words
               }}
            end

          {:error, reason} ->
            {:error, {:storage_put_failed, clip_key, reason}}
        end

      {:error, reason} ->
        {:error, {:speech_failed, chapter_number, sentence_idx + 1, reason}}
    end
  end

  defp attach_english_clip(sentence, chapter_number, sentence_idx, slug, prefix, speech_opts) do
    english_text = sentence["en_text"] || ""

    if is_binary(english_text) and String.trim(english_text) != "" do
      sentence_number = sentence_idx + 1

      english_opts =
        speech_opts
        |> Keyword.put(:english_voice, Speech.english_voice(speech_opts))
        |> Keyword.put(:voice, Speech.english_voice(speech_opts))

      case Speech.synthesize(String.trim(english_text), english_opts) do
        {:ok, result} ->
          clip_key = sentence_english_audio_key(slug, chapter_number, sentence_number, prefix)

          case Storage.put(clip_key, result.audio, "audio/mpeg") do
            {:ok, _key} ->
              {:ok, clip_key}

            {:error, reason} ->
              {:error, {:storage_put_failed, clip_key, reason}}
          end

        {:error, reason} ->
          {:error, {:english_speech_failed, chapter_number, sentence_number, reason}}
      end
    else
      {:ok, nil}
    end
  end

  defp maybe_relaxed_draft(story, level, index, validator_opts) do
    if Keyword.get(validator_opts, :relax_level, false) and
         not Keyword.get(validator_opts, :allow_unknown_words, false) do
      relaxed_opts =
        validator_opts
        |> Keyword.put(:allow_unknown_words, true)
        |> Keyword.put(:max_out_of_level_tokens, 1_000_000)
        |> Keyword.put(:max_level_delta, 9)

      validation =
        LanguageApp.Languages.validator(Keyword.get(validator_opts, :language, "zh")).validate(
          story,
          level,
          index,
          relaxed_opts
        )

      if validation.valid?, do: {:ok, validation}, else: :error
    else
      :error
    end
  end

  defp parse_positive_int(value, _default) when is_integer(value) and value > 0, do: value

  defp parse_positive_int(value, default) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} when int > 0 -> int
      _ -> default
    end
  end

  defp parse_positive_int(_value, default), do: default

  ## Attempt loops

  defp attempt_loop(
         level,
         index,
         deepseek_opts,
         base_prompt_opts,
         verifier_opts,
         validator_opts,
         max_attempts,
         attempt,
         history,
         feedback
       ) do
    prompt_opts =
      base_prompt_opts
      |> Keyword.put(:feedback, feedback)
      |> maybe_put_avoid_words(Map.get(history_meta(history), :avoid_words))

    case DeepSeek.generate_story(level, deepseek_opts ++ prompt_opts) do
      {:ok, raw_story} ->
        story =
          raw_story
          |> sanitize_story()
          |> apply_custom_title(
            Keyword.get(base_prompt_opts, :custom_title),
            Keyword.get(base_prompt_opts, :language, "zh")
          )

        validation =
          LanguageApp.Languages.validator(Keyword.get(validator_opts, :language, "zh")).validate(
            story,
            level,
            index,
            validator_opts
          )

        if validation.valid? do
          case Verifier.verify(story, level, verifier_opts ++ [stats: validation.stats]) do
            {:ok, verification} ->
              attempt_record = %{
                attempt: attempt,
                stage: :verified,
                verification_passed: verification.passed,
                score: verification.score,
                deterministic_valid: true
              }

              if verification.passed do
                {:ok,
                 %{
                   story: story,
                   validation: validation,
                   verification: verification,
                   attempts: attempt,
                   history: history ++ [attempt_record]
                 }}
              else
                next_feedback = verifier_feedback(verification)

                cond do
                  attempt < max_attempts ->
                    attempt_loop(
                      level,
                      index,
                      deepseek_opts,
                      base_prompt_opts,
                      verifier_opts,
                      validator_opts,
                      max_attempts,
                      attempt + 1,
                      history ++ [attempt_record],
                      next_feedback
                    )

                  true ->
                    {:error,
                     %{
                       stage: :verification,
                       reason: {:verifier_rejected, verification.score},
                       errors: verification.issues,
                       verification: verification,
                       attempts: history ++ [attempt_record]
                     }}
                end
              end

            {:error, reason} ->
              attempt_record = %{attempt: attempt, stage: :verifier_error, error: inspect(reason)}

              cond do
                attempt < max_attempts ->
                  attempt_loop(
                    level,
                    index,
                    deepseek_opts,
                    base_prompt_opts,
                    verifier_opts,
                    validator_opts,
                    max_attempts,
                    attempt + 1,
                    history ++ [attempt_record],
                    "The verification call failed (#{inspect(reason)}). Return a complete, valid story JSON."
                  )

                true ->
                  {:error,
                   %{
                     stage: :verification,
                     reason: {:verifier_error, reason},
                     errors: nil,
                     verification: nil,
                     attempts: history ++ [attempt_record]
                   }}
              end
          end
        else
          attempt_record = %{
            attempt: attempt,
            stage: :deterministic_validation,
            errors: validation.errors,
            stats: validation.stats
          }

          avoid_words = collect_avoid_words(validation.tokens, level)

          cond do
            attempt < max_attempts ->
              next_prompt_opts =
                base_prompt_opts
                |> Keyword.put(:avoid_words, avoid_words)

              # Recurse with explicit avoid words via a small wrapper: store on
              # feedback tuple? Simpler: pass avoid_words through history by
              # augmenting prompt opts directly in a dedicated clause.
              attempt_loop_with_avoid(
                level,
                index,
                deepseek_opts,
                next_prompt_opts,
                verifier_opts,
                validator_opts,
                max_attempts,
                attempt + 1,
                history ++ [attempt_record],
                validation.feedback,
                avoid_words
              )

            true ->
              {:error,
               %{
                 stage: :deterministic_validation,
                 reason: :validation_failed,
                 errors: validation.errors,
                 verification: nil,
                 attempts: history ++ [attempt_record]
               }}
          end
        end

      {:error, reason} ->
        attempt_record = %{attempt: attempt, stage: :generation_error, error: inspect(reason)}

        cond do
          attempt < max_attempts ->
            attempt_loop(
              level,
              index,
              deepseek_opts,
              base_prompt_opts,
              verifier_opts,
              validator_opts,
              max_attempts,
              attempt + 1,
              history ++ [attempt_record],
              "The previous generation call failed (#{inspect(reason)}). Return a complete, valid story JSON."
            )

          true ->
            {:error,
             %{
               stage: :generation,
               reason: reason,
               errors: nil,
               verification: nil,
               attempts: history ++ [attempt_record]
             }}
        end
    end
  end

  # Variant of the loop that carries avoid_words from the most recent
  # deterministic failure so the next prompt explicitly forbids them.
  defp attempt_loop_with_avoid(
         level,
         index,
         deepseek_opts,
         base_prompt_opts,
         verifier_opts,
         validator_opts,
         max_attempts,
         attempt,
         history,
         feedback,
         avoid_words
       ) do
    prompt_opts =
      base_prompt_opts
      |> Keyword.put(:feedback, feedback)
      |> Keyword.put(:avoid_words, avoid_words)

    case DeepSeek.generate_story(level, deepseek_opts ++ prompt_opts) do
      {:ok, raw_story} ->
        story =
          raw_story
          |> sanitize_story()
          |> apply_custom_title(
            Keyword.get(base_prompt_opts, :custom_title),
            Keyword.get(base_prompt_opts, :language, "zh")
          )

        validation =
          LanguageApp.Languages.validator(Keyword.get(validator_opts, :language, "zh")).validate(
            story,
            level,
            index,
            validator_opts
          )

        if validation.valid? do
          case Verifier.verify(story, level, verifier_opts ++ [stats: validation.stats]) do
            {:ok, verification} ->
              attempt_record = %{
                attempt: attempt,
                stage: :verified,
                verification_passed: verification.passed,
                score: verification.score,
                deterministic_valid: true
              }

              if verification.passed do
                {:ok,
                 %{
                   story: story,
                   validation: validation,
                   verification: verification,
                   attempts: attempt,
                   history: history ++ [attempt_record]
                 }}
              else
                next_feedback = verifier_feedback(verification)

                cond do
                  attempt < max_attempts ->
                    attempt_loop_with_avoid(
                      level,
                      index,
                      deepseek_opts,
                      base_prompt_opts,
                      verifier_opts,
                      validator_opts,
                      max_attempts,
                      attempt + 1,
                      history ++ [attempt_record],
                      next_feedback,
                      []
                    )

                  true ->
                    {:error,
                     %{
                       stage: :verification,
                       reason: {:verifier_rejected, verification.score},
                       errors: verification.issues,
                       verification: verification,
                       attempts: history ++ [attempt_record]
                     }}
                end
              end

            {:error, reason} ->
              attempt_record = %{attempt: attempt, stage: :verifier_error, error: inspect(reason)}

              cond do
                attempt < max_attempts ->
                  attempt_loop_with_avoid(
                    level,
                    index,
                    deepseek_opts,
                    base_prompt_opts,
                    verifier_opts,
                    validator_opts,
                    max_attempts,
                    attempt + 1,
                    history ++ [attempt_record],
                    "The verification call failed (#{inspect(reason)}). Return a complete, valid story JSON.",
                    []
                  )

                true ->
                  {:error,
                   %{
                     stage: :verification,
                     reason: {:verifier_error, reason},
                     errors: nil,
                     verification: nil,
                     attempts: history ++ [attempt_record]
                   }}
              end
          end
        else
          attempt_record = %{
            attempt: attempt,
            stage: :deterministic_validation,
            errors: validation.errors,
            stats: validation.stats
          }

          avoid_words = collect_avoid_words(validation.tokens, level)

          cond do
            attempt < max_attempts ->
              attempt_loop_with_avoid(
                level,
                index,
                deepseek_opts,
                base_prompt_opts,
                verifier_opts,
                validator_opts,
                max_attempts,
                attempt + 1,
                history ++ [attempt_record],
                validation.feedback,
                avoid_words
              )

            true ->
              {:error,
               %{
                 stage: :deterministic_validation,
                 reason: :validation_failed,
                 errors: validation.errors,
                 verification: nil,
                 attempts: history ++ [attempt_record]
               }}
          end
        end

      {:error, reason} ->
        attempt_record = %{attempt: attempt, stage: :generation_error, error: inspect(reason)}

        cond do
          attempt < max_attempts ->
            attempt_loop_with_avoid(
              level,
              index,
              deepseek_opts,
              base_prompt_opts,
              verifier_opts,
              validator_opts,
              max_attempts,
              attempt + 1,
              history ++ [attempt_record],
              "The previous generation call failed (#{inspect(reason)}). Return a complete, valid story JSON.",
              avoid_words
            )

          true ->
            {:error,
             %{
               stage: :generation,
               reason: reason,
               errors: nil,
               verification: nil,
               attempts: history ++ [attempt_record]
             }}
        end
    end
  end

  defp candidate_draft_loop(
         level,
         index,
         deepseek_opts,
         base_prompt_opts,
         validator_opts,
         max_attempts,
         feedback,
         target_words,
         candidate_count
       ) do
    # Spread the retry budget across candidates so best-of-N does not multiply
    # total LLM calls by N * max_attempts.
    candidate_max_attempts = max(1, div(max_attempts + candidate_count - 1, candidate_count))

    results =
      Enum.map(1..candidate_count, fn _candidate ->
        draft_loop(
          level,
          index,
          deepseek_opts,
          base_prompt_opts,
          validator_opts,
          candidate_max_attempts,
          1,
          [],
          feedback
        )
      end)

    valid_drafts =
      results
      |> Enum.flat_map(fn
        {:ok, draft} -> [draft]
        {:error, _failure} -> []
      end)

    case valid_drafts do
      [] ->
        failures =
          Enum.flat_map(results, fn
            {:error, failure} -> [failure]
            _ -> []
          end)

        case last_deterministic_failure(failures) do
          nil ->
            {:error, choose_candidate_failure(failures)}

          failure ->
            feedback = failure_feedback(failure)

            case draft_loop(
                   level,
                   index,
                   deepseek_opts,
                   base_prompt_opts,
                   validator_opts,
                   1,
                   1,
                   [],
                   feedback
                 ) do
              {:ok, draft} ->
                total_attempts =
                  attempts_from_results(results) + draft.attempts

                {:ok, Map.put(draft, :attempts, total_attempts)}

              {:error, retry_failure} ->
                {:error, choose_candidate_failure(failures ++ [retry_failure])}
            end
        end

      drafts ->
        best = Enum.max_by(drafts, &draft_coverage_score(&1, target_words), fn -> hd(drafts) end)

        {best, rescue_attempts} =
          maybe_rescue_candidate(
            best,
            level,
            index,
            deepseek_opts,
            base_prompt_opts,
            validator_opts,
            target_words
          )

        total_attempts =
          attempts_from_results(results)
          |> Kernel.+(rescue_attempts)
          |> max(1)

        {:ok, Map.put(best, :attempts, total_attempts)}
    end
  end

  defp last_deterministic_failure(failures) do
    failures
    |> Enum.reject(&(Map.get(&1, :stage) == :generation))
    |> List.last()
  end

  defp failure_feedback(%{errors: errors}) when is_list(errors) and errors != [] do
    LanguageApp.Content.Validator.build_feedback(errors)
  end

  defp failure_feedback(%{stage: :deterministic_validation, reason: reason}) do
    "The previous attempt failed deterministic validation (#{inspect(reason)}). Return a complete valid story JSON."
  end

  defp failure_feedback(_failure), do: nil

  defp choose_candidate_failure([]) do
    %{stage: :generation, reason: :no_candidates, errors: nil, attempts: []}
  end

  defp choose_candidate_failure(failures) do
    Enum.find(failures, &(Map.get(&1, :stage) == :generation)) ||
      List.last(failures)
  end

  defp attempts_from_results(results) do
    results
    |> Enum.map(fn
      {:ok, draft} -> draft.attempts
      {:error, failure} -> length(Map.get(failure, :attempts, []))
    end)
    |> Enum.sum()
  end

  defp maybe_rescue_candidate(
         best,
         level,
         index,
         deepseek_opts,
         base_prompt_opts,
         validator_opts,
         target_words
       ) do
    if target_words != [] and target_present_count(best, target_words) == 0 do
      rescue_feedback =
        "Your previous attempt did not use ANY of the learner's selected words. " <>
          "The PRIMARY MANDATE is to build the story around these selected words: " <>
          Enum.join(target_words, ", ") <>
          ". Rewrite the story so it uses as many of them as possible as exact dictionary words."

      case draft_loop(
             level,
             index,
             deepseek_opts,
             base_prompt_opts,
             validator_opts,
             1,
             1,
             [],
             rescue_feedback
           ) do
        {:ok, rescue_draft} ->
          attempts = rescue_draft.attempts

          if draft_coverage_score(rescue_draft, target_words) >
               draft_coverage_score(best, target_words) do
            {rescue_draft, attempts}
          else
            {best, attempts}
          end

        {:error, failure} ->
          {best, length(Map.get(failure, :attempts, []))}
      end
    else
      {best, 0}
    end
  end

  defp draft_coverage_score(draft, target_words) do
    target_stats = get_in(draft.validation.stats, [:target_words]) || %{}
    present = Map.get(target_stats, :present, 0)
    present_words = Map.get(target_stats, :present_words, [])

    occurrences =
      if target_words == [] or present_words == [] do
        0
      else
        normalized = MapSet.new(present_words, &String.downcase(to_string(&1)))

        draft.validation.tokens
        |> List.flatten()
        |> Enum.count(fn token ->
          MapSet.member?(normalized, String.downcase(to_string(token.surface)))
        end)
      end

    {present, occurrences, Map.get(draft.validation.stats, :total_tokens, 0)}
  end

  defp target_present_count(draft, target_words) do
    {present, _occurrences, _tokens} = draft_coverage_score(draft, target_words)
    present
  end

  defp draft_loop(
         level,
         index,
         deepseek_opts,
         base_prompt_opts,
         validator_opts,
         max_attempts,
         attempt,
         history,
         feedback
       ) do
    prompt_opts = Keyword.put(base_prompt_opts, :feedback, feedback)

    case DeepSeek.generate_story(level, deepseek_opts ++ prompt_opts) do
      {:ok, raw_story} ->
        story =
          raw_story
          |> sanitize_story()
          |> apply_custom_title(
            Keyword.get(base_prompt_opts, :custom_title),
            Keyword.get(base_prompt_opts, :language, "zh")
          )

        validation =
          LanguageApp.Languages.validator(Keyword.get(validator_opts, :language, "zh")).validate(
            story,
            level,
            index,
            validator_opts
          )

        if validation.valid? do
          {:ok,
           %{
             story: story,
             validation: validation,
             attempts: attempt,
             history:
               history ++
                 [%{attempt: attempt, stage: :deterministic_valid, stats: validation.stats}]
           }}
        else
          attempt_record = %{
            attempt: attempt,
            stage: :deterministic_validation,
            errors: validation.errors,
            stats: validation.stats
          }

          cond do
            attempt < max_attempts ->
              draft_loop(
                level,
                index,
                deepseek_opts,
                base_prompt_opts,
                validator_opts,
                max_attempts,
                attempt + 1,
                history ++ [attempt_record],
                validation.feedback
              )

            true ->
              relaxed = maybe_relaxed_draft(story, level, index, validator_opts)

              case relaxed do
                {:ok, relaxed_validation} ->
                  {:ok,
                   %{
                     story: story,
                     validation: relaxed_validation,
                     attempts: attempt,
                     history:
                       history ++
                         [
                           %{
                             attempt: attempt,
                             stage: :deterministic_valid_relaxed,
                             stats: relaxed_validation.stats
                           }
                         ]
                   }}

                :error ->
                  {:error,
                   %{
                     stage: :deterministic_validation,
                     reason: :validation_failed,
                     errors: validation.errors,
                     verification: nil,
                     attempts: history ++ [attempt_record]
                   }}
              end
          end
        end

      {:error, reason} ->
        attempt_record = %{attempt: attempt, stage: :generation_error, error: inspect(reason)}

        if attempt < max_attempts do
          draft_loop(
            level,
            index,
            deepseek_opts,
            base_prompt_opts,
            validator_opts,
            max_attempts,
            attempt + 1,
            history ++ [attempt_record],
            "The previous generation call failed (#{inspect(reason)}). Return a complete, valid story JSON."
          )
        else
          {:error,
           %{
             stage: :generation,
             reason: reason,
             errors: nil,
             verification: nil,
             attempts: history ++ [attempt_record]
           }}
        end
    end
  end

  ## Record construction

  defp build_record(level, text_result, opts) do
    language = Keyword.get(opts, :language, "zh")
    prompt_pack = Languages.prompt_pack(language)
    story = text_result.story
    validation = text_result.validation
    verification = text_result.verification
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    slug = opts[:slug] || default_slug(level, story, language)

    chapters =
      story["chapters"]
      |> Enum.with_index()
      |> Enum.map(fn {chapter, chapter_idx} ->
        chapter_tokens = Enum.at(validation.tokens, chapter_idx) || []

        sentences =
          chapter["sentences"]
          |> Enum.with_index()
          |> Enum.map(fn {sentence, sentence_idx} ->
            tokens = Enum.at(chapter_tokens, sentence_idx) || []

            %{
              "position" => sentence_idx,
              "zh_text" => sentence["zh_text"],
              "pinyin" => sentence["pinyin"],
              "en_text" => sentence["en_text"],
              "speaker" => sentence["speaker"] || "narrator",
              "audio_url" => nil,
              "english_audio_url" => nil,
              "audio_start_ms" => nil,
              "audio_end_ms" => nil,
              "tokens" => manifest_tokens(tokens)
            }
          end)

        %{
          "position" => chapter_idx,
          "title_zh" =>
            chapter["title_zh"] ||
              case language do
                "ru" -> "Глава #{chapter_idx + 1}"
                "es" -> "Capítulo #{chapter_idx + 1}"
                "fr" -> "Chapitre #{chapter_idx + 1}"
                _ -> "第#{chapter_idx + 1}章"
              end,
          "title_en" => chapter["title_en"],
          "audio_url" => nil,
          "audio_duration_ms" => nil,
          "sentences" => sentences
        }
      end)

    record = %{
      "language" => language,
      "slug" => slug,
      "hsk_level" => level,
      "title_zh" => story["title_zh"],
      "title_en" => story["title_en"],
      "description" => story["description"],
      "cover_image_url" => nil,
      "status" => "published",
      "source" => Keyword.get(opts, :source, "seed"),
      "verification_status" => "passed",
      "verification_notes" => Verifier.notes(verification),
      "verified_at" => DateTime.to_iso8601(now),
      "published_at" => DateTime.to_iso8601(now),
      "cast" => initial_cast(story),
      "verification" => %{
        "passed" => verification.passed,
        "score" => verification.score,
        "summary" => verification.summary,
        "issues" => Enum.map(verification.issues, &Map.new/1),
        "model" => DeepSeek.verifier_model(deepseek_opts(opts)),
        "prompt_version" => prompt_pack.verify_prompt_version()
      },
      "generation" => %{
        "model" => DeepSeek.model(deepseek_opts(opts)),
        "prompt_version" =>
          if(Keyword.get(opts, :authored_source),
            do: prompt_pack.authored_prompt_version(),
            else: prompt_pack.story_prompt_version()
          ),
        "attempts" => text_result.attempts,
        "history" => text_result.history,
        "stats" => validation.stats
      },
      "chapters" => chapters
    }

    case coverage_record(validation) do
      nil -> record
      coverage -> Map.put(record, "coverage", coverage)
    end
  end

  defp coverage_record(%{stats: %{required_words: %{required: n} = info}})
       when is_integer(n) and n > 0 do
    %{
      "required_words" => info.words,
      "present_words" => info.present_words,
      "missing_words" => info.missing,
      "required_count" => info.required,
      "present_count" => info.present
    }
  end

  defp coverage_record(_validation), do: nil

  defp manifest_tokens(tokens) do
    tokens
    |> Enum.with_index()
    |> Enum.map(fn {token, idx} ->
      known? = not is_nil(token.dictionary_entry_id) and not is_nil(token.hsk_level)

      %{
        "position" => idx,
        "surface" => token.surface,
        "lemma" => Map.get(token, :lemma),
        "pinyin" => token.pinyin,
        "hsk_level" => token.hsk_level,
        "char_start" => token.char_start,
        "char_end" => token.char_end,
        "dictionary_simplified" =>
          if(known?, do: Map.get(token, :lemma) || token.surface, else: nil),
        "dictionary_pinyin" =>
          if(known?, do: Map.get(token, :dictionary_pinyin) || token.pinyin, else: nil),
        "start_ms" => nil,
        "end_ms" => nil
      }
    end)
  end

  defp apply_token_timings(tokens, words, duration_ms) do
    atom_tokens =
      Enum.map(tokens, fn token ->
        %{
          position: token["position"],
          surface: token["surface"],
          char_start: token["char_start"],
          char_end: token["char_end"]
        }
      end)

    mapped = Timing.map_tokens(atom_tokens, words, duration_ms)

    by_position =
      Map.new(mapped, fn token -> {token.position, {token.start_ms, token.end_ms}} end)

    Enum.map(tokens, fn token ->
      {start_ms, end_ms} = Map.get(by_position, token["position"], {nil, nil})
      Map.merge(token, %{"start_ms" => start_ms, "end_ms" => end_ms})
    end)
  end

  ## Sanitizing generated JSON

  @doc """
  Applies a learner-supplied custom title verbatim to the matching title fields.

  Han-containing titles override `title_zh` (Chinese); Cyrillic-containing
  titles override `title_zh` for Russian. For Latin-script target languages
  (Spanish/French), target-script titles override `title_zh` and
  Latin-containing titles override `title_en`. If a title mixes target-script
  and Latin text, both fields get the provided title. When the custom title is
  nil/blank the sanitized story is returned unchanged.
  """
  @spec apply_custom_title(term(), String.t() | nil, String.t()) :: term()
  def apply_custom_title(story, title, language \\ "zh")

  def apply_custom_title(story, title, language) when is_map(story) and is_binary(title) do
    trimmed = String.trim(title)

    if trimmed == "" do
      story
    else
      has_target? =
        case language do
          "ru" -> Regex.match?(~r/\p{Cyrillic}/u, trimmed)
          "es" -> Regex.match?(~r/[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]/u, trimmed)
          "fr" -> Regex.match?(~r/\p{Latin}/u, trimmed)
          _ -> Regex.match?(~r/\p{Han}/u, trimmed)
        end

      has_latin? = Regex.match?(~r/[A-Za-z]/, trimmed)

      cond do
        has_target? and has_latin? ->
          story |> Map.put("title_zh", trimmed) |> Map.put("title_en", trimmed)

        has_target? ->
          Map.put(story, "title_zh", trimmed)

        true ->
          Map.put(story, "title_en", trimmed)
      end
    end
  end

  def apply_custom_title(story, _title, _language), do: story

  @doc """
  Trims string fields and keeps the expected keys in a JSON-friendly shape.
  Malformed structures are passed through unchanged so the validator reports
  them clearly.
  """
  @spec sanitize_story(term()) :: term()
  def sanitize_story(%{} = story) do
    # Some models wrap the object in {"story": {...}} or {"data": {...}}.
    case Map.get(story, "story") || Map.get(story, :story) do
      %{} = inner ->
        if fetch(story, "chapters") == nil and fetch(story, "title_zh") == nil do
          sanitize_story(inner)
        else
          sanitize_story_flat(story)
        end

      _ ->
        sanitize_story_flat(story)
    end
  end

  def sanitize_story(other), do: other

  defp sanitize_story_flat(story) do
    chapters = fetch(story, "chapters")

    chapters =
      if is_list(chapters) do
        Enum.map(chapters, &sanitize_chapter/1)
      else
        chapters
      end

    %{
      "title_zh" => trim_value(fetch(story, "title_zh")),
      "title_en" => trim_value(fetch(story, "title_en")),
      "description" => trim_value(fetch(story, "description")),
      "narrator_gender" => sanitize_gender(fetch(story, "narrator_gender")),
      "characters" => sanitize_characters(fetch(story, "characters")),
      "chapters" => chapters
    }
  end

  defp sanitize_characters(characters) when is_list(characters) do
    Enum.map(characters, fn
      value when is_binary(value) ->
        String.trim(value)

      %{} = character ->
        name =
          fetch(character, "name") || fetch(character, "character") ||
            fetch(character, "role")

        gender = sanitize_gender(fetch(character, "gender"))

        if is_binary(name) do
          %{"name" => String.trim(name), "gender" => gender}
        else
          character
        end

      other ->
        other
    end)
  end

  defp sanitize_characters(other), do: other

  defp sanitize_gender(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> String.downcase(trimmed)
    end
  end

  defp sanitize_gender(_), do: nil

  defp sanitize_chapter(chapter) when is_map(chapter) do
    sentences = fetch(chapter, "sentences")

    sentences =
      if is_list(sentences) do
        Enum.map(sentences, fn sentence ->
          if is_map(sentence) do
            %{
              "speaker" => sanitize_speaker(fetch(sentence, "speaker")),
              "zh_text" => trim_value(fetch(sentence, "zh_text")),
              "pinyin" => trim_value(fetch(sentence, "pinyin")),
              "en_text" => trim_value(fetch(sentence, "en_text"))
            }
          else
            sentence
          end
        end)
      else
        sentences
      end

    %{
      "title_zh" => trim_value(fetch(chapter, "title_zh")),
      "title_en" => trim_value(fetch(chapter, "title_en")),
      "sentences" => sentences
    }
  end

  defp sanitize_chapter(other), do: other

  defp sanitize_speaker(value) when is_binary(value) do
    case String.trim(value) do
      "" -> "narrator"
      trimmed -> trimmed
    end
  end

  defp sanitize_speaker(_), do: "narrator"

  defp trim_value(value) when is_binary(value), do: String.trim(value)
  defp trim_value(value), do: value

  ## Prompt helpers

  defp allowed_words_for(level, index, opts) do
    case Keyword.get(opts, :allowed_words) do
      words when is_list(words) ->
        words

      _ ->
        max_level = Keyword.get(opts, :prompt_word_max_level, @default_prompt_word_max_level)
        limit = Keyword.get(opts, :prompt_word_limit, @default_prompt_word_limit)
        include_level = min(level, max_level)

        index.by_simplified
        |> Map.values()
        |> Enum.filter(fn entry ->
          is_integer(entry.hsk_level) and entry.hsk_level <= include_level
        end)
        |> Enum.sort_by(fn entry ->
          {entry.hsk_level || 99, entry.frequency_rank || 1_000_000_000, entry.simplified}
        end)
        |> Enum.map(& &1.simplified)
        |> Enum.uniq()
        |> Enum.take(limit)
    end
  end

  defp collect_avoid_words(chapters_tokens, level) when is_list(chapters_tokens) do
    chapters_tokens
    |> List.flatten()
    |> Enum.filter(fn token ->
      is_nil(token.hsk_level) or token.hsk_level > level
    end)
    |> Enum.map(& &1.surface)
    |> Enum.uniq()
  end

  defp collect_avoid_words(_, _), do: []

  defp verifier_feedback(verification) do
    issues =
      verification.issues
      |> Enum.take(15)
      |> Enum.map(fn issue ->
        "- [#{issue.severity}/#{issue.category}] #{issue.sentence}: #{issue.description}"
      end)

    """
    The independent AI verifier rejected the previous story (score #{verification.score}). Fix all of these issues and return a complete new JSON story:

    #{String.trim(verification.summary || "")}
    #{Enum.join(issues, "\n")}
    """
    |> String.trim()
  end

  ## Options / helpers

  defp deepseek_opts(opts) do
    base = Keyword.get(opts, :deepseek_opts, [])
    base = Keyword.put_new(base, :language, Keyword.get(opts, :language, "zh"))

    base =
      case Keyword.get(opts, :deepseek) do
        nil -> base
        adapter -> Keyword.put(base, :adapter, adapter)
      end

    base =
      case Keyword.get(opts, :model) do
        nil -> base
        model -> Keyword.put(base, :model, model)
      end

    case Keyword.get(opts, :verifier_model) do
      nil -> base
      model -> Keyword.put(base, :verifier_model, model)
    end
  end

  defp speech_opts(opts) do
    base = Keyword.get(opts, :speech_opts, [])

    case Keyword.get(opts, :speech) do
      nil -> base
      adapter -> Keyword.put(base, :adapter, adapter)
    end
  end

  defp initial_cast(story_or_record) do
    Cast.normalize(%{
      "characters" => get_any(story_or_record, "characters") || [],
      "narrator_gender" => get_any(story_or_record, "narrator_gender"),
      "voices" => %{}
    })
  end

  defp maybe_put_avoid_words(prompt_opts, words) when is_list(words) and words != [] do
    Keyword.put(prompt_opts, :avoid_words, words)
  end

  defp maybe_put_avoid_words(prompt_opts, _), do: prompt_opts

  defp history_meta(_history), do: %{}

  defp default_key_prefix(language) do
    Languages.data(language)[:storage_prefix] || @default_key_prefix
  end

  defp default_slug(level, story_or_record, language) do
    title_zh = get_any(story_or_record, "title_zh") || "story"
    title_en = get_any(story_or_record, "title_en") || ""
    hash = :erlang.phash2({language, level, title_zh, title_en})
    prefix = Languages.data(language)[:slug_prefix] || "hsk"
    "#{prefix}#{level}-#{Integer.to_string(hash, 36)}"
  end

  @doc "Sanitizes a slug for use in storage keys."
  @spec sanitize_slug(String.t()) :: String.t()
  def sanitize_slug(slug) when is_binary(slug) do
    cleaned =
      slug
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")

    if cleaned == "", do: "story", else: cleaned
  end

  @doc "Deterministic storage key for a standalone dictionary word clip."
  def word_audio_key(simplified, pinyin, prefix \\ nil) do
    WordAudio.key(simplified, pinyin, prefix)
  end

  def sentence_audio_key(slug, chapter_number, sentence_number, prefix \\ @default_key_prefix) do
    "#{prefix}/audio/#{sanitize_slug(slug)}/chapter-#{chapter_number}/sentence-#{sentence_number}.mp3"
  end

  def sentence_english_audio_key(
        slug,
        chapter_number,
        sentence_number,
        prefix \\ @default_key_prefix
      ) do
    "#{prefix}/audio/#{sanitize_slug(slug)}/chapter-#{chapter_number}/sentence-#{sentence_number}-en.mp3"
  end

  def chapter_audio_key(slug, chapter_number, prefix \\ @default_key_prefix) do
    "#{prefix}/audio/#{sanitize_slug(slug)}/chapter-#{chapter_number}.mp3"
  end

  defp slug_from_cover(nil, id), do: "story-#{id}"

  defp slug_from_cover(cover, id) do
    case Regex.run(~r{/covers/(.+)\.svg$}, cover) do
      [_, slug] -> slug
      _ -> "story-#{id}"
    end
  end

  defp iso_or_nil(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso_or_nil(_), do: nil

  defp insert_or_rollback({:ok, record}, _label), do: record

  defp insert_or_rollback({:error, changeset}, label),
    do: Repo.rollback({label, changeset.errors})

  defp update_or_rollback!({:ok, record}, _label), do: record

  defp update_or_rollback!({:error, changeset}, label),
    do: Repo.rollback({label, changeset.errors})

  defp get_any(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp safe_atom("title_zh"), do: :title_zh
  defp safe_atom("title_en"), do: :title_en
  defp safe_atom("description"), do: :description
  defp safe_atom("characters"), do: :characters
  defp safe_atom("name"), do: :name
  defp safe_atom("character"), do: :character
  defp safe_atom("role"), do: :role
  defp safe_atom("gender"), do: :gender
  defp safe_atom("narrator_gender"), do: :narrator_gender
  defp safe_atom("chapters"), do: :chapters
  defp safe_atom("sentences"), do: :sentences
  defp safe_atom("zh_text"), do: :zh_text
  defp safe_atom("pinyin"), do: :pinyin
  defp safe_atom("en_text"), do: :en_text
  defp safe_atom(_), do: nil
end
