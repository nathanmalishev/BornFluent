defmodule LanguageApp.Practice do
  @moduledoc """
  Practice context: practice item queries, attempt persistence, reference
  contour cache and target syllable computation.

  Practice reuses existing content tables (`dictionary_entries`, `sentences`,
  `tokens`, `chapters`, `stories`) and adds three tables:

    * `practice_attempts` - one row per word/sentence recording attempt
    * `practice_syllable_results` - per-syllable results for a finished attempt
    * `practice_reference_contours` - cached reference assets/syllable targets

  ## Target visibility

    * Words come from `dictionary_entries` filtered by discrete HSK level.
    * Sentences come only from published, non-custom stories; drafts and
      custom stories are excluded from listings and `get_practice_sentence/1`.

  ## Attempts

  `start_attempt/4` creates a pending attempt with a fresh idempotency UUID;
  `finish_attempt/4` updates the attempt and inserts its syllable results in a
  single transaction. Attempt reads are always scoped by `user_id`.

  ## Audio

  Sentence audio keys (`sentences.audio_url`) and word reference-contour audio
  keys (`practice_reference_contours.audio_storage_key`) are resolved with
  `LanguageApp.Storage.signed_get_url/2` in `resolve_item_audio/2`.
  """

  import Ecto.Query

  require Logger

  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}

  alias LanguageApp.Practice.{
    Assessment,
    Attempt,
    ChartPayload,
    Concurrency,
    Pinyin,
    Policy,
    ReferenceContour,
    Sandhi,
    SyllableResult,
    WordAudio
  }

  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.DictionaryEntry

  @default_limit 20
  @max_limit 100
  @word_task "isolated_word"
  @sentence_task "connected_speech"

  @type level :: integer() | String.t() | nil

  ## Practice words

  @doc """
  Lists dictionary entries for practice, optionally filtered by HSK level.

  Ordered by `frequency_rank` ascending (nulls last), then `id`. Options:

    * `:limit` - max rows (default 20, capped at 100)
  """
  @spec list_practice_words(level(), keyword()) :: [DictionaryEntry.t()]
  def list_practice_words(level \\ nil, opts \\ []) do
    limit = limit_from_opts(opts)

    DictionaryEntry
    |> filter_word_level(level)
    |> order_by([d], asc_nulls_last: d.frequency_rank, asc: d.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc "Gets a practice dictionary entry by id, or nil for invalid/missing ids."
  @spec get_practice_word(integer() | term()) :: DictionaryEntry.t() | nil
  def get_practice_word(id) when is_integer(id), do: Repo.get(DictionaryEntry, id)
  def get_practice_word(_), do: nil

  ## Practice sentences

  @doc """
  Lists sentences from published non-custom stories, optionally filtered by
  story HSK level.

  Sentences are preloaded with ordered `tokens` and `chapter` (with `story`).
  Ordered by story HSK level, story id, chapter position, sentence position,
  sentence id. Options:

    * `:limit` - max rows (default 20, capped at 100)
    * `:story_id` - optional story id filter (published non-custom stories only)
  """
  @spec list_practice_sentences(level(), keyword()) :: [Sentence.t()]
  def list_practice_sentences(level \\ nil, opts \\ []) do
    limit = limit_from_opts(opts)
    tokens_query = from t in Token, order_by: [asc: t.position, asc: t.id]
    chapter_query = from c in Chapter, preload: [:story]

    Sentence
    |> join(:inner, [s], c in Chapter, on: c.id == s.chapter_id)
    |> join(:inner, [s, c], st in Story, on: st.id == c.story_id)
    |> where([s, c, st], st.status == "published" and st.source != "custom")
    |> filter_sentence_level(level)
    |> filter_sentence_story_id(opt(opts, :story_id))
    |> order_by([s, c, st],
      asc: st.hsk_level,
      asc: st.id,
      asc: c.position,
      asc: s.position,
      asc: s.id
    )
    |> limit(^limit)
    |> preload([s], chapter: ^chapter_query, tokens: ^tokens_query)
    |> Repo.all()
  end

  @doc """
  Gets a practice sentence by id when it belongs to a published non-custom
  story, with ordered tokens and chapter/story preloaded. Returns nil for
  drafts, custom stories, missing rows, or invalid ids.
  """
  @spec get_practice_sentence(integer() | term()) :: Sentence.t() | nil
  def get_practice_sentence(id) when is_integer(id) do
    tokens_query = from t in Token, order_by: [asc: t.position, asc: t.id]
    chapter_query = from c in Chapter, preload: [:story]

    Sentence
    |> join(:inner, [s], c in Chapter, on: c.id == s.chapter_id)
    |> join(:inner, [s, c], st in Story, on: st.id == c.story_id)
    |> where(
      [s, c, st],
      s.id == ^id and st.status == "published" and st.source != "custom"
    )
    |> preload([s], chapter: ^chapter_query, tokens: ^tokens_query)
    |> Repo.one()
  end

  def get_practice_sentence(_), do: nil

  @doc """
  Maps per-syllable assessment results (one per Hanzi) onto sentence grapheme
  indexes and tokens.

  Iterates `String.graphemes(sentence.zh_text)` filtering `\\p{Han}` (so
  punctuation/whitespace are skipped, not treated as syllables), validates the
  Hanzi count matches the result syllable count, and attaches the enclosing
  token fields (`token_id`, `token_position`, `token_surface`,
  `token_start_ms`, `token_end_ms`) by `char_start`/`char_end`.

  Returns `{:ok, [%{index, grapheme_index, hanzi, token_*, syllable}]}` or
  `{:error, {:mismatch, expected_hanzi_count, got_syllable_count}}` (never
  guesses alignment on mismatch).
  """
  @spec sentence_character_map(Sentence.t() | map(), map() | list()) ::
          {:ok, [map()]} | {:error, {:mismatch, non_neg_integer(), non_neg_integer()}}
  def sentence_character_map(sentence, result) do
    text = fetch(sentence, :zh_text) || ""
    result_syllables = result_syllable_list(result)

    hanzi_entries =
      text
      |> String.graphemes()
      |> Enum.with_index()
      |> Enum.filter(fn {grapheme, _index} -> Regex.match?(~r/^\p{Han}$/u, grapheme) end)

    expected = length(hanzi_entries)
    got = length(result_syllables)

    if expected != got do
      {:error, {:mismatch, expected, got}}
    else
      tokens = sentence_tokens(sentence)

      characters =
        hanzi_entries
        |> Enum.zip(result_syllables)
        |> Enum.with_index()
        |> Enum.map(fn {{{hanzi, grapheme_index}, syllable}, index} ->
          token = token_for_grapheme(tokens, grapheme_index)

          %{
            index: index,
            grapheme_index: grapheme_index,
            hanzi: hanzi,
            token_id: token && fetch(token, :id),
            token_position: token && fetch(token, :position),
            token_surface: token && fetch(token, :surface),
            token_start_ms: token && fetch(token, :start_ms),
            token_end_ms: token && fetch(token, :end_ms),
            syllable: syllable
          }
        end)

      {:ok, characters}
    end
  end

  @doc """
  Canonical syllable targets for a sentence using token pinyin +
  `Practice.Pinyin` + `Practice.Sandhi` (or a cached reference contour row).

  Falls back to whole-sentence `zh_text`/`pinyin` when token pinyin alignment
  fails. Returns `{:ok, [syllable_map]}` or `{:error, reason}`. After scoring,
  `Practice` uses TonePerfect response-derived syllables for surface tones so
  content pinyin alignment failures do not block grading.
  """
  @spec sentence_target_syllables(Sentence.t() | map()) :: {:ok, [map()]} | {:error, term()}
  def sentence_target_syllables(%Sentence{} = sentence),
    do: ensure_target_syllables("sentence", sentence)

  def sentence_target_syllables(_), do: {:error, :invalid_target}

  ## Reference contours and target syllables

  @doc """
  Gets a cached reference contour by target kind (`"word"`/`"sentence"`) and
  target key (e.g. `"dictionary_entry:1"`), or nil.
  """
  @spec get_reference_contour(String.t() | atom(), String.t() | term()) ::
          ReferenceContour.t() | nil
  def get_reference_contour(kind, target_key) do
    with kind when is_binary(kind) <- normalize_kind(kind),
         key when is_binary(key) and key != "" <- target_key do
      Repo.get_by(ReferenceContour, target_kind: kind, target_key: key)
    else
      _ -> nil
    end
  end

  @doc """
  Creates or updates a reference contour keyed by `(target_kind, target_key)`.

  Accepts atom- or string-keyed attrs; returns `{:ok, contour}` or
  `{:error, changeset}`. Uses the existing row when present so timestamps and
  the id are preserved.
  """
  @spec upsert_reference_contour(map() | keyword() | map()) ::
          {:ok, ReferenceContour.t()} | {:error, Ecto.Changeset.t()}
  def upsert_reference_contour(attrs) do
    attrs = normalize_attrs(attrs)
    kind = normalize_kind(fetch(attrs, :target_kind))
    key = fetch(attrs, :target_key)

    attrs =
      attrs
      |> Map.delete("target_kind")
      |> Map.delete("target_key")
      |> Map.put(:target_kind, kind)
      |> Map.put(:target_key, key)

    case existing_contour(kind, key) do
      nil ->
        %ReferenceContour{}
        |> ReferenceContour.changeset(attrs)
        |> Repo.insert()

      %ReferenceContour{} = existing ->
        existing
        |> ReferenceContour.changeset(attrs)
        |> Repo.update()
    end
  end

  @doc """
  Returns canonical syllable targets for a word or sentence target.

  If a `practice_reference_contours` row exists with non-empty `syllables`, the
  cached syllable list is normalized and returned. Otherwise the targets are
  computed purely from content:

    * words: `dictionary_entries.simplified` + `dictionary_entries.pinyin`
    * sentences: preloaded/looked-up `tokens` pinyin (`citation_tones_from_tokens`)
      with fallback to `sentences.zh_text` + `sentences.pinyin`

  `Practice.Pinyin` + `Practice.Sandhi` supply citation/surface tones and
  accept sets. This v1 helper is read-only (it does not write reference contour
  rows; asset persistence happens in the reference-asset pipeline).

  Returns `{:ok, [syllable_map]}` with atom keys (`index`, `hanzi`,
  `citation_pinyin`, `citation_tone`, `surface_tone`, `accept_set`,
  `rule_fired`, `start_ms`, `end_ms`) or `{:error, reason}`.
  """
  @spec ensure_target_syllables(String.t() | atom(), map() | integer()) ::
          {:ok, [map()]} | {:error, term()}
  def ensure_target_syllables(kind, target) do
    with kind when is_binary(kind) <- normalize_kind(kind),
         {:ok, target_key} <- target_key(kind, target) do
      case get_reference_contour(kind, target_key) do
        %ReferenceContour{syllables: syllables} when is_list(syllables) and syllables != [] ->
          {:ok, Enum.map(syllables, &normalize_contour_syllable/1)}

        _ ->
          compute_target_syllables(kind, target)
      end
    else
      _ -> {:error, :invalid_target}
    end
  end

  ## Attempts

  @doc """
  Creates a pending practice attempt for `user_id` and `kind` (`"word"` or
  `"sentence"`) from a target struct/map.

  Target text/pinyin/task are derived server-side from the target:
  words use `simplified`/`pinyin` + `isolated_word`; sentences use
  `zh_text`/`pinyin` + `connected_speech`. Generates an idempotency UUID unless
  `attrs[:idempotency_key]` is provided.

  Returns `{:ok, %Attempt{}}` or `{:error, reason | changeset}`.
  """
  @spec start_attempt(integer(), String.t() | atom(), map() | integer(), keyword() | map()) ::
          {:ok, Attempt.t()} | {:error, term()}
  def start_attempt(user_id, kind, target, attrs \\ []) do
    attrs = normalize_attrs(attrs)
    normalized_kind = normalize_kind(kind)

    cond do
      not is_integer(user_id) ->
        {:error, :invalid_user}

      is_nil(normalized_kind) ->
        {:error, :invalid_kind}

      true ->
        with {:ok, target_attrs} <- attempt_target_attrs(normalized_kind, target) do
          idempotency_key =
            fetch(attrs, :idempotency_key) ||
              Ecto.UUID.generate()

          provider = fetch(attrs, :provider) || "toneperfect"
          is_test = fetch(attrs, :is_test) == true
          task = fetch(attrs, :task) || target_attrs.task

          attempt = %Attempt{
            user_id: user_id,
            kind: normalized_kind,
            dictionary_entry_id: target_attrs.dictionary_entry_id,
            sentence_id: target_attrs.sentence_id
          }

          create_attrs = %{
            kind: normalized_kind,
            text: target_attrs.text,
            pinyin: target_attrs.pinyin,
            task: task,
            provider: provider,
            idempotency_key: idempotency_key,
            is_test: is_test
          }

          attempt
          |> Attempt.create_changeset(create_attrs)
          |> Repo.insert()
        end
    end
  end

  @doc """
  Finishes an attempt in a single transaction: updates attempt metadata/scores
  from the normalized assessment result and inserts the policy syllable results.

  `normalized_result` is the map returned by `Practice.Assessment`; `policy` is
  the map returned by `Practice.Policy.evaluate/3`. `meta` may include
  `:actual_contour` and `:latency_ms`.

  Returns `{:ok, attempt}` with ordered `syllable_results` preloaded, or
  `{:error, reason}` if the transaction rolls back.
  """
  @spec finish_attempt(Attempt.t(), map() | nil, map() | list(), map() | keyword()) ::
          {:ok, Attempt.t()} | {:error, term()}
  def finish_attempt(%Attempt{} = attempt, normalized_result, policy, meta \\ %{}) do
    Repo.transaction(fn ->
      finished =
        attempt
        |> Attempt.finish_changeset(normalized_result, meta)
        |> Repo.update!()

      policy
      |> policy_syllables()
      |> Enum.each(fn syllable ->
        %SyllableResult{attempt_id: finished.id}
        |> SyllableResult.changeset(syllable_result_attrs(syllable))
        |> Repo.insert!()
      end)

      Repo.preload(finished,
        syllable_results: from(s in SyllableResult, order_by: s.index)
      )
    end)
  end

  @doc """
  Gets an attempt owned by `user_id` with ordered syllable results preloaded.
  Returns nil for missing attempts or attempts belonging to another user.
  """
  @spec get_attempt(integer() | term(), integer() | term()) :: Attempt.t() | nil
  def get_attempt(user_id, id) when is_integer(user_id) and is_integer(id) do
    Attempt
    |> where([a], a.id == ^id and a.user_id == ^user_id)
    |> preload(syllable_results: ^from(s in SyllableResult, order_by: s.index))
    |> Repo.one()
  end

  def get_attempt(_, _), do: nil

  @doc """
  Lists attempts owned by `user_id`, newest first.

  Options:

    * `:limit` - max rows (default 20, capped at 100)
    * `:kind` - filter by `"word"`/`"sentence"` (atom or string)
    * `:preload` - when `true`, preload ordered `syllable_results`
  """
  @spec list_attempts(integer() | term(), keyword()) :: [Attempt.t()]
  def list_attempts(user_id, opts \\ [])

  def list_attempts(user_id, opts) when is_integer(user_id) do
    limit = limit_from_opts(opts)

    query =
      from a in Attempt,
        where: a.user_id == ^user_id,
        order_by: [desc: a.inserted_at, desc: a.id],
        limit: ^limit

    query =
      case opt(opts, :kind) do
        nil ->
          query

        kind ->
          case normalize_kind(kind) do
            nil -> where(query, [a], false)
            normalized -> where(query, [a], a.kind == ^normalized)
          end
      end

    query =
      if opt(opts, :preload) == true do
        preload(query, syllable_results: ^from(s in SyllableResult, order_by: s.index))
      else
        query
      end

    Repo.all(query)
  end

  def list_attempts(_, _), do: []

  ## Audio

  @doc """
  Resolves browser-playable audio for a practice item, or nil.

    * sentences: signs `sentences.audio_url` (storage key) with
      `LanguageApp.Storage.signed_get_url/2`
    * words: looks up the word reference contour and signs its
      `audio_storage_key`

  Accepts a target struct/map or integer target id.
  """
  @spec resolve_item_audio(String.t() | atom(), map() | integer()) :: String.t() | nil
  def resolve_item_audio(kind, target) do
    case normalize_kind(kind) do
      "sentence" ->
        with %Sentence{} = sentence <- resolve_sentence_target(target),
             key when is_binary(key) and key != "" <- fetch(sentence, :audio_url) do
          signed_url(key)
        else
          _ -> nil
        end

      "word" ->
        with id when is_integer(id) <- target_id(target),
             %ReferenceContour{audio_storage_key: key} when is_binary(key) and key != "" <-
               get_reference_contour("word", "dictionary_entry:#{id}") do
          signed_url(key)
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Wrapper around `LanguageApp.Practice.WordAudio.ensure_audio/2`: returns
  cached or freshly generated model audio for a dictionary entry.
  """
  @spec ensure_word_audio(DictionaryEntry.t() | map(), keyword()) ::
          {:ok, WordAudio.audio_result()} | {:error, term()}
  def ensure_word_audio(entry, opts \\ []), do: WordAudio.ensure_audio(entry, opts)

  @doc "True when Azure TTS word-audio credentials are configured."
  @spec word_audio_configured?(keyword()) :: boolean()
  def word_audio_configured?(opts \\ []), do: WordAudio.configured?(opts)

  @doc """
  True when lazy word-audio generation should run in LiveView (Azure
  credentials configured and `auto_generate` not disabled in config).
  """
  @spec word_audio_auto_enabled?() :: boolean()
  def word_audio_auto_enabled? do
    config = Application.get_env(:language_app, WordAudio, [])
    Keyword.get(config, :auto_generate, true) != false and word_audio_configured?()
  end

  @doc """
  True when assessment is available: the test `Fake` adapter is configured or
  a `TONEPERFECT_API_KEY` / configured `:api_key` is present. Absent keys never
  raise.
  """
  @spec assessment_enabled?() :: boolean()
  def assessment_enabled? do
    if Application.get_env(:language_app, :practice_enabled, true) == false do
      false
    else
      adapter = Assessment.adapter([])
      api_key = Assessment.config()[:api_key] || System.get_env("TONEPERFECT_API_KEY")

      cond do
        adapter == LanguageApp.Practice.Assessment.Fake ->
          true

        is_binary(api_key) and String.trim(api_key) != "" ->
          true

        true ->
          false
      end
    end
  end

  ## Assessment flow

  @doc """
  Returns the practice runtime config (rate limit, window, concurrency).
  """
  @spec config() :: keyword()
  def config, do: Application.get_env(:language_app, __MODULE__, [])

  @doc "Per-user assessment rate limit (default 30 requests per window)."
  @spec rate_limit() :: pos_integer()
  def rate_limit do
    case config()[:rate_limit] do
      value when is_integer(value) and value > 0 -> value
      _ -> 30
    end
  end

  @doc "Per-user assessment rate-limit window in milliseconds (default 10 min)."
  @spec rate_window_ms() :: pos_integer()
  def rate_window_ms do
    case config()[:rate_window_ms] do
      value when is_integer(value) and value > 0 -> value
      _ -> 600_000
    end
  end

  @doc """
  Assesses a word recording end-to-end: starts an attempt (fresh idempotency
  UUID), calls the configured `Practice.Assessment` adapter behind the
  concurrency gate, evaluates `Practice.Policy`, persists the attempt and
  syllable results, emits a no-audio/no-key telemetry event, and returns a
  JSON-friendly payload map.

  Returns `{:ok, payload}` or `{:error, reason}`. Adapter errors are returned
  as-is (e.g. `{:error, {:toneperfect, :insufficient_credits, details}}`);
  a busy concurrency gate returns `{:error, :busy}`.
  """
  @spec assess_word(
          integer() | map() | nil,
          DictionaryEntry.t(),
          binary(),
          String.t() | nil,
          String.t() | nil,
          keyword()
        ) ::
          {:ok, map()} | {:error, term()}
  def assess_word(user, entry, audio, filename, content_type, opts \\ []) when is_binary(audio) do
    assess_target(user, "word", entry, audio, filename, content_type, opts)
  end

  @doc """
  Assesses a sentence recording end-to-end (`task: connected_speech`).

  The reference `text` is `sentence.zh_text` kept exactly as stored including
  punctuation (TonePerfect reads Hanzi and punctuation as provided; `language`
  is always `zh-CN`, `task` is `connected_speech`, and no pinyin override is
  sent for sentences). Verify punctuation handling with a live key; the test
  key returns a fixed fixture. Returns `{:ok, payload}` with `characters`
  mapped onto sentence graphemes/tokens (or `characters: []` +
  `alignment_error: true` on mismatch) or `{:error, reason}`.
  """
  @spec assess_sentence(
          integer() | map() | nil,
          Sentence.t(),
          binary(),
          String.t() | nil,
          String.t() | nil,
          keyword()
        ) ::
          {:ok, map()} | {:error, term()}
  def assess_sentence(user, sentence, audio, filename, content_type, opts \\ [])
      when is_binary(audio) do
    assess_target(user, "sentence", sentence, audio, filename, content_type, opts)
  end

  @doc """
  Rebuilds a JSON-friendly result payload (including `chart` spans and
  policy notes/copy/summary) from a persisted attempt and its syllable results.
  Used by `PracticeLive` after `assessment_ready`.
  """
  @spec result_for_attempt(Attempt.t(), keyword()) :: map()
  def result_for_attempt(%Attempt{} = attempt, opts \\ []) do
    attempt = ensure_syllables_loaded(attempt)
    syllable_results = attempt.syllable_results || []

    normalized = normalized_from_attempt(attempt, syllable_results)
    surface = surface_from_attempt_syllables(syllable_results, attempt)

    policy =
      if surface == [] and normalized.syllables != [] do
        Policy.evaluate(normalized, [])
      else
        Policy.evaluate(normalized, surface)
      end

    payload =
      attempt
      |> build_payload(policy)
      |> Map.put(:chart, chart_payload_for(attempt, policy, opts))

    if attempt.kind == "sentence" do
      case sentence_for_attempt(attempt) do
        %Sentence{} = sentence -> attach_sentence_characters(payload, sentence, policy)
        _ -> Map.put(payload, :characters, [])
      end
    else
      payload
    end
  end

  @doc """
  Builds the baseline chart payload from an attempt's persisted syllable results
  (spans, citation/surface/heard tones). Mini-plan 06 extends chart rendering.
  """
  @spec chart_payload_for(Attempt.t(), map() | nil, keyword()) :: map()
  def chart_payload_for(%Attempt{} = attempt, policy \\ nil, opts \\ []) do
    syllables =
      case policy do
        %{syllables: syllables} when is_list(syllables) ->
          syllables

        _ ->
          attempt = ensure_syllables_loaded(attempt)
          Enum.map(attempt.syllable_results || [], &syllable_result_to_policy_like/1)
      end

    reference = reference_contour_for_attempt(attempt)
    ChartPayload.build(attempt, syllables, reference, opts)
  end

  defp reference_contour_for_attempt(%Attempt{kind: "word", dictionary_entry_id: id})
       when is_integer(id) do
    get_reference_contour("word", "dictionary_entry:#{id}")
  end

  defp reference_contour_for_attempt(%Attempt{kind: "sentence", sentence_id: id})
       when is_integer(id) do
    get_reference_contour("sentence", "sentence:#{id}")
  end

  defp reference_contour_for_attempt(_), do: nil

  defp assess_target(user, kind, target, audio, filename, content_type, opts) do
    user_id = user_id(user)
    idempotency_key = opts[:idempotency_key] || Ecto.UUID.generate()

    start_opts =
      [idempotency_key: idempotency_key] ++ Keyword.take(opts, [:is_test, :task, :provider])

    with {:ok, attempt} <- start_attempt(user_id, kind, target, start_opts) do
      adapter_opts =
        [
          idempotency_key: attempt.idempotency_key,
          task: attempt.task,
          filename: filename || "recording.webm",
          content_type: content_type || "audio/webm"
        ]
        |> maybe_put_pinyin(kind, attempt.pinyin, attempt.text)
        |> maybe_put_test_outcome(opts)
        |> Keyword.merge(
          Keyword.take(opts, [
            :adapter,
            :api_key,
            :req_options,
            :plug,
            :test_outcome,
            :retry_count,
            :retry_delay_ms,
            :base_url
          ])
        )

      started_ms = System.monotonic_time(:millisecond)

      result =
        case Concurrency.acquire() do
          :ok ->
            try do
              Assessment.assess(audio, attempt.text, adapter_opts)
            after
              Concurrency.release()
            end

          :busy ->
            {:error, :busy}
        end

      elapsed_ms = System.monotonic_time(:millisecond) - started_ms

      case result do
        {:ok, normalized} ->
          finalize_normalized(attempt, normalized, target, kind, opts, elapsed_ms)

        {:error, {:toneperfect, reason, details}}
        when reason in [:different_content, :incomplete_reading] ->
          normalized = unassessable_normalized(attempt, reason, details, elapsed_ms)
          finalize_normalized(attempt, normalized, target, kind, opts, elapsed_ms)

        {:error, {:toneperfect, reason, details} = error} ->
          log_assessment_failure(attempt, reason, details)
          emit_assess_failure_telemetry(attempt, elapsed_ms)
          {:error, error}

        {:error, reason} ->
          log_assessment_failure(attempt, reason, %{})
          emit_assess_failure_telemetry(attempt, elapsed_ms)
          {:error, reason}
      end
    end
  end

  defp finalize_normalized(attempt, normalized, target, kind, opts, elapsed_ms) do
    surface = surface_for_result(normalized, target, kind, opts)
    policy = Policy.evaluate(normalized, surface)

    meta =
      %{latency_ms: elapsed_ms}
      |> maybe_put_actual_contour(opts)

    with {:ok, finished} <- finish_attempt(attempt, normalized, policy, meta) do
      emit_assess_telemetry(finished, elapsed_ms)
      payload = build_payload(finished, policy)
      {:ok, attach_attempt_sentence_characters(payload, finished, target, policy)}
    end
  end

  defp unassessable_normalized(attempt, reason, details, elapsed_ms) do
    empty_scores =
      Map.new(
        [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity],
        &{&1, nil}
      )

    %{
      provider: attempt.provider,
      request_id:
        fetch(details, :request_id) || fetch(details, :id) || attempt.provider_request_id,
      model_version: nil,
      engine_route: nil,
      assessable?: false,
      reason: Atom.to_string(reason),
      warnings: [],
      duration_ms: nil,
      credits: 0,
      latency_ms: elapsed_ms,
      test?: attempt.is_test == true,
      scores: empty_scores,
      syllables: [],
      raw: %{}
    }
  end

  defp attach_attempt_sentence_characters(
         payload,
         %Attempt{kind: "sentence"} = attempt,
         target,
         policy
       ) do
    sentence = resolve_sentence_target(target) || sentence_for_attempt(attempt)

    case sentence do
      %Sentence{} = sentence -> attach_sentence_characters(payload, sentence, policy)
      _ -> Map.put(payload, :characters, [])
    end
  end

  defp attach_attempt_sentence_characters(payload, _attempt, _target, _policy), do: payload

  defp attach_sentence_characters(payload, %Sentence{} = sentence, policy) do
    result = %{syllables: policy.syllables}

    case sentence_character_map(sentence, result) do
      {:ok, characters} ->
        Map.put(payload, :characters, characters)

      {:error, {:mismatch, expected, got}} ->
        :telemetry.execute(
          [:language_app, :practice, :sentence_alignment_warning],
          %{count: 1},
          %{reason: :mismatch, expected: expected, got: got, attempt_id: payload[:attempt_id]}
        )

        payload
        |> Map.put(:characters, [])
        |> Map.put(:alignment_error, true)

      {:error, _reason} ->
        payload
        |> Map.put(:characters, [])
        |> Map.put(:alignment_error, true)
    end
  end

  defp sentence_for_attempt(%Attempt{sentence_id: id}) when is_integer(id),
    do: get_practice_sentence(id)

  defp sentence_for_attempt(_), do: nil

  defp maybe_put_test_outcome(adapter_opts, opts) do
    outcome =
      case Keyword.get(opts, :test_outcome) do
        value when is_binary(value) and value != "" ->
          value

        _ ->
          if dev_or_test?(), do: System.get_env("TONEPERFECT_TEST_OUTCOME"), else: nil
      end

    case blank_to_nil_value(outcome) do
      nil -> adapter_opts
      value -> Keyword.put_new(adapter_opts, :test_outcome, value)
    end
  end

  defp blank_to_nil_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil_value(_), do: nil

  defp dev_or_test? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
      Mix.env() in [:dev, :test]
  end

  defp log_assessment_failure(attempt, reason, details) do
    status = fetch(details, :status)
    code = fetch(details, :code)
    request_id = fetch(details, :request_id) || attempt.provider_request_id

    loggable? =
      (is_integer(status) and status in [402, 429]) or
        (is_integer(status) and status >= 500) or
        reason in [
          :insufficient_credits,
          :subscription_required,
          :subscription_past_due,
          :invalid_api_key,
          :rate_limit,
          :account_busy,
          :free_capacity,
          :engine_unavailable,
          :gateway_busy,
          :decoder_busy,
          :server_error,
          :invalid_response,
          :timeout,
          :network_error,
          :not_configured
        ]

    if loggable? do
      level =
        if (is_integer(status) and status >= 500) or
             reason in [
               :insufficient_credits,
               :subscription_required,
               :subscription_past_due,
               :invalid_api_key,
               :server_error,
               :invalid_response,
               :not_configured
             ],
           do: :error,
           else: :warning

      Logger.log(
        level,
        "practice assessment error provider=#{attempt.provider} kind=#{attempt.kind} " <>
          "reason=#{inspect(reason)} status=#{inspect(status)} code=#{inspect(code)} " <>
          "attempt_id=#{attempt.id} request_id=#{inspect(request_id)}"
      )
    end
  end

  defp emit_assess_failure_telemetry(attempt, elapsed_ms) do
    :telemetry.execute(
      [:language_app, :practice, :assess],
      %{duration_ms: elapsed_ms, credits: 0, status: "error", test?: attempt.is_test},
      %{
        provider: attempt.provider,
        kind: attempt.kind,
        engine_route: nil,
        attempt_id: attempt.id
      }
    )
  end

  defp maybe_put_actual_contour(meta, opts) do
    if Keyword.has_key?(opts, :actual_contour) do
      Map.put(meta, :actual_contour, Keyword.get(opts, :actual_contour))
    else
      meta
    end
  end

  defp maybe_put_pinyin(adapter_opts, "word", pinyin, text) do
    with value when is_binary(value) and value != "" <- pinyin,
         {:ok, numeric} <- Pinyin.to_numeric(value),
         true <- pinyin_matches_hanzi?(numeric, text) do
      Keyword.put(adapter_opts, :pinyin, numeric)
    else
      _ -> adapter_opts
    end
  end

  defp maybe_put_pinyin(adapter_opts, _kind, _pinyin, _text), do: adapter_opts

  # TonePerfect requires numbered pinyin with one syllable per Hanzi; erhua
  # entries such as 一点儿 ("yi1 dianr3", 2 syllables / 3 Hanzi) are invalid as
  # a pinyin override, so omit the optional pinyin parameter there and let the
  # provider derive readings from the Hanzi text (live validation 2026-12-18).
  defp pinyin_matches_hanzi?(numeric, text) when is_binary(text) do
    hanzi_count =
      text
      |> String.graphemes()
      |> Enum.count(&Regex.match?(~r/^\p{Han}$/u, &1))

    case Pinyin.split_syllables(numeric, format: :numeric) do
      {:ok, syllables} -> length(syllables) == hanzi_count and hanzi_count > 0
      _ -> false
    end
  end

  defp pinyin_matches_hanzi?(_numeric, _text), do: false

  defp surface_for_result(normalized, target, kind, opts) do
    result_syllables = normalized_result_syllables(normalized)
    optional_neutral = Keyword.get(opts, :optional_neutral, [])
    content_targets = content_target_syllables(kind, target)

    if result_syllables != [] do
      {hanzi, tones} =
        if length(content_targets) == length(result_syllables) do
          {
            Enum.map(content_targets, & &1.hanzi),
            Enum.map(content_targets, & &1.citation_tone)
          }
        else
          {
            Enum.map(result_syllables, &(fetch(&1, :hanzi) || "")),
            Enum.map(result_syllables, &citation_tone_from_result_syllable/1)
          }
        end

      sandhi_opts =
        [optional_neutral: optional_neutral] ++ phrase_segments_option(kind, target, hanzi)

      try do
        Sandhi.surface(hanzi, tones, sandhi_opts).syllables
      rescue
        _ -> []
      end
    else
      content_targets
    end
  end

  defp content_target_syllables(kind, target) do
    case ensure_target_syllables(kind, target) do
      {:ok, syllables} -> syllables
      _ -> []
    end
  end

  defp phrase_segments_option("sentence", target, hanzi) do
    text = fetch(target, :zh_text)

    if is_binary(text) do
      segments = Sandhi.phrase_segments(text)

      if segments != [] and
           length(hanzi) ==
             length(Enum.flat_map(segments, fn {s, e} -> Enum.to_list(s..(e - 1)) end)) do
        [segments: segments]
      else
        []
      end
    else
      []
    end
  end

  defp phrase_segments_option(_kind, _target, _hanzi), do: []

  defp normalized_result_syllables(normalized) do
    case fetch(normalized, :syllables) do
      list when is_list(list) -> Enum.filter(list, &is_map/1)
      _ -> []
    end
  end

  defp citation_tone_from_result_syllable(syllable) do
    tone = map_or_empty(fetch(syllable, :tone))
    expected = tone_value(fetch(tone, :expected)) || tone_from_pinyin(fetch(syllable, :pinyin))
    expected || 5
  end

  defp tone_from_pinyin(pinyin) when is_binary(pinyin) and pinyin != "" do
    try do
      Pinyin.tone_of(pinyin)
    rescue
      _ -> nil
    end
  end

  defp tone_from_pinyin(_), do: nil

  defp tone_value(value) when value in 1..5, do: value
  defp tone_value(value) when is_float(value), do: tone_value(round(value))

  defp tone_value(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed in 1..5 -> parsed
      _ -> nil
    end
  end

  defp tone_value(_), do: nil

  defp user_id(%{id: id}) when is_integer(id), do: id
  defp user_id(id) when is_integer(id), do: id
  defp user_id(_), do: nil

  defp build_payload(attempt, policy) do
    assessable? = attempt.assessable == true

    %{
      attempt_id: attempt.id,
      kind: attempt.kind,
      sentence_id: attempt.sentence_id,
      text: attempt.text,
      assessable: assessable?,
      assessable?: assessable?,
      reason: attempt.reason,
      message: if(assessable?, do: nil, else: Policy.unassessable_copy(attempt.reason)),
      scores: attempt.scores || %{},
      syllables: policy.syllables,
      sandhi_notes: policy.notes,
      notes: policy.notes,
      summary: policy.summary,
      provider: attempt.provider,
      engine_route: attempt.engine_route,
      model_version: attempt.model_version,
      duration_ms: attempt.duration_ms,
      credits: attempt.credits,
      latency_ms: attempt.latency_ms,
      test?: attempt.is_test,
      is_test: attempt.is_test
    }
  end

  defp emit_assess_telemetry(attempt, elapsed_ms) do
    status = if attempt.assessable == true, do: "assessable", else: "unassessable"

    :telemetry.execute(
      [:language_app, :practice, :assess],
      %{
        duration_ms: attempt.latency_ms || elapsed_ms,
        credits: attempt.credits || 0,
        status: status,
        test?: attempt.is_test
      },
      %{
        provider: attempt.provider,
        kind: attempt.kind,
        engine_route: attempt.engine_route,
        attempt_id: attempt.id
      }
    )
  end

  defp ensure_syllables_loaded(%Attempt{} = attempt) do
    case Map.get(attempt, :syllable_results) do
      %Ecto.Association.NotLoaded{} ->
        Repo.preload(attempt, syllable_results: from(s in SyllableResult, order_by: s.index))

      nil ->
        Repo.preload(attempt, syllable_results: from(s in SyllableResult, order_by: s.index))

      list when is_list(list) ->
        attempt
    end
  end

  defp normalized_from_attempt(attempt, syllable_results) do
    %{
      provider: attempt.provider,
      request_id: attempt.provider_request_id,
      model_version: attempt.model_version,
      engine_route: attempt.engine_route,
      assessable?: attempt.assessable == true,
      reason: attempt.reason,
      warnings: attempt.warnings || [],
      duration_ms: attempt.duration_ms,
      credits: attempt.credits,
      latency_ms: attempt.latency_ms,
      test?: attempt.is_test == true,
      scores: atomize_scores(attempt.scores),
      syllables: Enum.map(syllable_results, &syllable_result_to_normalized/1),
      raw: attempt.raw_result || %{}
    }
  end

  defp atomize_scores(scores) when is_map(scores) do
    Map.new(
      [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity],
      fn key -> {key, fetch(scores, key)} end
    )
  end

  defp atomize_scores(_), do: %{}

  defp syllable_result_to_normalized(syllable_result) do
    tone = %{
      expected: syllable_result.expected_tone,
      heard: syllable_result.heard_tone,
      score: syllable_result.tone_score,
      decision: syllable_result.tone_decision,
      confidence: syllable_result.tone_confidence,
      alternatives: syllable_result.alternatives || [],
      reason: nil,
      flagged: false,
      agrees_with_prompt: nil,
      advice: nil
    }

    initial = %{
      expected: syllable_result.initial_expected,
      heard: syllable_result.initial_heard,
      score: syllable_result.initial_score,
      decision: syllable_result.initial_decision,
      confidence: nil,
      alternatives: [],
      reason: nil,
      flagged: false,
      agrees_with_prompt: nil,
      advice: nil
    }

    final = %{
      expected: syllable_result.final_expected,
      heard: syllable_result.final_heard,
      score: syllable_result.final_score,
      decision: syllable_result.final_decision,
      confidence: nil,
      alternatives: [],
      reason: nil,
      flagged: false,
      agrees_with_prompt: nil,
      advice: nil
    }

    %{
      index: syllable_result.index,
      hanzi: syllable_result.hanzi,
      pinyin: syllable_result.citation_pinyin,
      score: nil,
      decision: syllable_result.tone_decision,
      start_ms: syllable_result.start_ms,
      end_ms: syllable_result.end_ms,
      initial: initial,
      final: final,
      tone: tone
    }
  end

  defp surface_from_attempt_syllables(syllable_results, attempt) do
    syllables =
      Enum.map(syllable_results, fn syllable_result ->
        citation_tone = syllable_result.expected_tone || 5

        surface_tone =
          tone_from_pinyin(syllable_result.surface_pinyin) || citation_tone

        %{
          index: syllable_result.index,
          hanzi: syllable_result.hanzi,
          citation_tone: citation_tone,
          surface_tone: surface_tone,
          accept_set: syllable_result.accept_set || [],
          accept_labels: [],
          rule_fired: syllable_result.rule_fired,
          sandhi_group: nil
        }
      end)

    assign_sandhi_groups(syllables, attempt)
  end

  defp assign_sandhi_groups([], _attempt), do: []

  defp assign_sandhi_groups(syllables, attempt) do
    count = length(syllables)

    segments =
      case attempt do
        %Attempt{kind: "sentence", text: text} when is_binary(text) ->
          segments = Sandhi.phrase_segments(text)

          if segments_total_count(segments) == count and count > 0 do
            segments
          else
            [{0, count}]
          end

        _ ->
          [{0, count}]
      end

    grouped_indexes =
      segments
      |> Enum.flat_map(fn {start_index, end_index} ->
        syllables
        |> Enum.filter(fn syllable ->
          syllable.index >= start_index and syllable.index < end_index
        end)
        |> Enum.sort_by(& &1.index)
        |> Enum.chunk_by(&(&1.citation_tone == 3))
        |> Enum.filter(fn chunk ->
          hd(chunk).citation_tone == 3 and length(chunk) >= 2
        end)
        |> Enum.flat_map(fn chunk ->
          first_index = hd(chunk).index
          Enum.map(chunk, &{&1.index, first_index})
        end)
      end)
      |> Map.new()

    Enum.map(syllables, fn syllable ->
      Map.put(syllable, :sandhi_group, Map.get(grouped_indexes, syllable.index))
    end)
  end

  defp segments_total_count(segments) do
    segments
    |> Enum.map(fn {start_index, end_index} -> max(end_index - start_index, 0) end)
    |> Enum.sum()
  end

  defp syllable_result_to_policy_like(syllable_result) do
    citation_tone = syllable_result.expected_tone || 5

    %{
      index: syllable_result.index,
      hanzi: syllable_result.hanzi,
      citation_tone: citation_tone,
      surface_tone: tone_from_pinyin(syllable_result.surface_pinyin) || citation_tone,
      expected_tone: syllable_result.expected_tone,
      heard_tone: syllable_result.heard_tone,
      policy_outcome: syllable_result.policy_outcome,
      start_ms: syllable_result.start_ms,
      end_ms: syllable_result.end_ms
    }
  end

  ## Internal: levels and limits

  defp filter_word_level(query, nil), do: query

  defp filter_word_level(query, level) do
    case parse_level(level) do
      nil -> where(query, [d], false)
      parsed -> where(query, [d], d.hsk_level == ^parsed)
    end
  end

  defp filter_sentence_level(query, nil), do: query

  defp filter_sentence_level(query, level) do
    case parse_level(level) do
      nil -> where(query, [s, c, st], false)
      parsed -> where(query, [s, c, st], st.hsk_level == ^parsed)
    end
  end

  defp filter_sentence_story_id(query, nil), do: query

  defp filter_sentence_story_id(query, story_id) do
    case parse_integer(story_id) do
      nil -> where(query, [s, c, st], false)
      parsed -> where(query, [s, c, st], st.id == ^parsed)
    end
  end

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_integer(_), do: nil

  defp parse_level(level) when is_integer(level), do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {value, ""} -> value
      _ -> nil
    end
  end

  defp parse_level(_), do: nil

  defp limit_from_opts(opts) do
    case opt(opts, :limit) do
      value when is_integer(value) and value > 0 ->
        min(value, @max_limit)

      value when is_binary(value) ->
        case Integer.parse(String.trim(value)) do
          {parsed, ""} when parsed > 0 -> min(parsed, @max_limit)
          _ -> @default_limit
        end

      _ ->
        @default_limit
    end
  end

  ## Internal: attempt target mapping

  defp attempt_target_attrs("word", %DictionaryEntry{} = entry) do
    word_attempt_attrs(
      entry.id,
      fetch(entry, :simplified),
      fetch(entry, :pinyin)
    )
  end

  defp attempt_target_attrs("word", %{} = target) do
    word_attempt_attrs(
      fetch(target, :id),
      fetch(target, :simplified),
      fetch(target, :pinyin)
    )
  end

  defp attempt_target_attrs("sentence", %Sentence{} = sentence) do
    sentence_attempt_attrs(
      sentence.id,
      fetch(sentence, :zh_text),
      fetch(sentence, :pinyin)
    )
  end

  defp attempt_target_attrs("sentence", %{} = target) do
    sentence_attempt_attrs(
      fetch(target, :id),
      fetch(target, :zh_text),
      fetch(target, :pinyin)
    )
  end

  defp attempt_target_attrs(_kind, _target), do: {:error, :invalid_target}

  defp word_attempt_attrs(id, text, pinyin)
       when is_integer(id) and is_binary(text) and text != "" do
    {:ok,
     %{
       dictionary_entry_id: id,
       sentence_id: nil,
       text: text,
       pinyin: pinyin,
       task: @word_task
     }}
  end

  defp word_attempt_attrs(_id, _text, _pinyin), do: {:error, :invalid_target}

  defp sentence_attempt_attrs(id, text, pinyin)
       when is_integer(id) and is_binary(text) and text != "" do
    {:ok,
     %{
       dictionary_entry_id: nil,
       sentence_id: id,
       text: text,
       pinyin: pinyin,
       task: @sentence_task
     }}
  end

  defp sentence_attempt_attrs(_id, _text, _pinyin), do: {:error, :invalid_target}

  ## Internal: target syllables

  defp target_key(kind, target) do
    case {kind, target_id(target)} do
      {"word", id} when is_integer(id) -> {:ok, "dictionary_entry:#{id}"}
      {"sentence", id} when is_integer(id) -> {:ok, "sentence:#{id}"}
      _ -> :error
    end
  end

  defp compute_target_syllables("word", target) do
    entry =
      case target do
        %DictionaryEntry{} = entry ->
          entry

        id when is_integer(id) ->
          Repo.get(DictionaryEntry, id)

        %{} = map ->
          %DictionaryEntry{
            id: fetch(map, :id),
            simplified: fetch(map, :simplified),
            pinyin: fetch(map, :pinyin)
          }

        _ ->
          nil
      end

    with %DictionaryEntry{simplified: text} = entry when is_binary(text) and text != "" <- entry,
         {:ok, entries} <-
           Pinyin.syllables_from_text_and_pinyin(text, entry.pinyin || "") do
      {:ok, build_target_syllables(entries, nil)}
    else
      nil -> {:error, :invalid_target}
      {:error, reason} -> {:error, reason}
    end
  end

  defp compute_target_syllables("sentence", target) do
    with %Sentence{} = sentence <- resolve_sentence_target(target),
         tokens <- sentence_tokens(sentence),
         {:ok, entries, spans} <- sentence_citation_entries(sentence, tokens) do
      {:ok, build_target_syllables(entries, spans)}
    else
      nil -> {:error, :invalid_target}
      {:error, reason} -> {:error, reason}
    end
  end

  defp compute_target_syllables(_, _), do: {:error, :invalid_target}

  defp sentence_citation_entries(sentence, tokens) do
    token_result =
      if tokens != [] do
        case Pinyin.citation_tones_from_tokens(tokens) do
          {:ok, entries} when entries != [] -> {:ok, entries, token_spans(tokens)}
          _ -> :error
        end
      else
        :error
      end

    case token_result do
      {:ok, entries, spans} ->
        if length(spans) == length(entries),
          do: {:ok, entries, spans},
          else: {:ok, entries, List.duplicate({nil, nil}, length(entries))}

      :error ->
        case Pinyin.syllables_from_text_and_pinyin(
               sentence.zh_text || "",
               sentence.pinyin || ""
             ) do
          {:ok, entries} when entries != [] ->
            {:ok, entries, List.duplicate({nil, nil}, length(entries))}

          {:ok, _empty} ->
            {:error, :empty_target}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp build_target_syllables([], _spans), do: []

  defp build_target_syllables(entries, spans) do
    hanzi_list = Enum.map(entries, & &1.hanzi)
    tones = Enum.map(entries, & &1.citation_tone)
    surface = Sandhi.surface(hanzi_list, tones)

    entries
    |> Enum.zip(surface.syllables)
    |> Enum.with_index()
    |> Enum.map(fn {{entry, surface_syllable}, index} ->
      {start_ms, end_ms} = span_at(spans, index)

      %{
        index: index,
        hanzi: entry.hanzi,
        citation_pinyin: entry.citation_pinyin,
        citation_tone: entry.citation_tone,
        surface_tone: surface_syllable.surface_tone,
        accept_set: surface_syllable.accept_set,
        rule_fired: surface_syllable.rule_fired,
        start_ms: start_ms,
        end_ms: end_ms
      }
    end)
  end

  defp span_at(nil, _index), do: {nil, nil}

  defp span_at(spans, index) when is_list(spans) do
    case Enum.at(spans, index) do
      {start_ms, end_ms} -> {start_ms, end_ms}
      _ -> {nil, nil}
    end
  end

  defp token_spans(tokens) do
    Enum.flat_map(tokens, fn token ->
      surface = fetch(token, :surface) || ""
      count = hanzi_count(surface)
      start_ms = fetch(token, :start_ms)
      end_ms = fetch(token, :end_ms)

      cond do
        count == 0 ->
          []

        is_integer(start_ms) and is_integer(end_ms) and end_ms >= start_ms ->
          duration = end_ms - start_ms

          for index <- 0..(count - 1) do
            char_start = start_ms + round(duration * index / count)
            char_end = start_ms + round(duration * (index + 1) / count)
            {char_start, char_end}
          end

        true ->
          List.duplicate({nil, nil}, count)
      end
    end)
  end

  defp hanzi_count(surface) do
    surface
    |> String.graphemes()
    |> Enum.count(&Regex.match?(~r/^\p{Han}$/u, &1))
  end

  defp sentence_tokens(%Sentence{} = sentence) do
    case Map.get(sentence, :tokens) do
      %Ecto.Association.NotLoaded{} ->
        load_sentence_tokens(sentence)

      nil ->
        load_sentence_tokens(sentence)

      tokens when is_list(tokens) ->
        sort_tokens(tokens)
    end
  end

  defp sentence_tokens(%{} = sentence) do
    case Map.get(sentence, :tokens) do
      tokens when is_list(tokens) ->
        sort_tokens(tokens)

      _ ->
        case fetch(sentence, :id) do
          id when is_integer(id) -> load_sentence_tokens(%Sentence{id: id})
          _ -> []
        end
    end
  end

  defp sentence_tokens(_), do: []

  defp sort_tokens(tokens) do
    Enum.sort_by(tokens, fn token ->
      {fetch(token, :position) || 0, fetch(token, :id) || 0}
    end)
  end

  defp result_syllable_list(result) when is_list(result), do: Enum.filter(result, &is_map/1)

  defp result_syllable_list(%{} = result) do
    case fetch(result, :syllables) do
      list when is_list(list) ->
        Enum.filter(list, &is_map/1)

      _ ->
        case fetch(result, :words) do
          list when is_list(list) -> Enum.filter(list, &is_map/1)
          _ -> []
        end
    end
  end

  defp result_syllable_list(_), do: []

  defp token_for_grapheme(tokens, grapheme_index) do
    Enum.find(tokens, fn token ->
      start_index = fetch(token, :char_start)
      end_index = fetch(token, :char_end)

      is_integer(start_index) and is_integer(end_index) and
        grapheme_index >= start_index and grapheme_index < end_index
    end)
  end

  defp load_sentence_tokens(%Sentence{id: id}) when is_integer(id) do
    Repo.all(
      from t in Token,
        where: t.sentence_id == ^id,
        order_by: [asc: t.position, asc: t.id]
    )
  end

  defp load_sentence_tokens(_), do: []

  defp normalize_contour_syllable(syllable) do
    %{
      index: fetch(syllable, :index),
      hanzi: fetch(syllable, :hanzi) || "",
      citation_pinyin: fetch(syllable, :citation_pinyin),
      citation_tone: fetch(syllable, :citation_tone),
      surface_tone: fetch(syllable, :surface_tone),
      accept_set: fetch(syllable, :accept_set) || [],
      rule_fired: fetch(syllable, :rule_fired),
      start_ms: fetch(syllable, :start_ms),
      end_ms: fetch(syllable, :end_ms)
    }
  end

  defp resolve_sentence_target(%Sentence{} = sentence), do: sentence
  defp resolve_sentence_target(id) when is_integer(id), do: get_practice_sentence(id)

  defp resolve_sentence_target(%{} = map) do
    if fetch(map, :audio_url) do
      %Sentence{
        id: fetch(map, :id),
        audio_url: fetch(map, :audio_url)
      }
    else
      nil
    end
  end

  defp resolve_sentence_target(_), do: nil

  defp target_id(%{id: id}) when is_integer(id), do: id
  defp target_id(%{"id" => id}) when is_integer(id), do: id
  defp target_id(id) when is_integer(id), do: id
  defp target_id(_), do: nil

  ## Internal: finish_attempt

  defp policy_syllables(%{syllables: syllables}) when is_list(syllables), do: syllables
  defp policy_syllables(%{"syllables" => syllables}) when is_list(syllables), do: syllables
  defp policy_syllables(syllables) when is_list(syllables), do: syllables
  defp policy_syllables(_), do: []

  defp syllable_result_attrs(syllable) do
    initial = map_or_empty(fetch(syllable, :initial))
    final = map_or_empty(fetch(syllable, :final))
    tone = map_or_empty(fetch(syllable, :tone))
    pinyin = fetch(syllable, :pinyin)
    citation_tone = fetch(syllable, :citation_tone)
    surface_tone = fetch(syllable, :surface_tone)

    %{
      index: fetch(syllable, :index) || 0,
      hanzi: fetch(syllable, :hanzi),
      citation_pinyin:
        fetch(syllable, :citation_pinyin) ||
          pinyin_with_tone(pinyin, citation_tone) ||
          pinyin,
      surface_pinyin:
        fetch(syllable, :surface_pinyin) ||
          pinyin_with_tone(pinyin, surface_tone) ||
          pinyin,
      expected_tone: fetch(syllable, :expected_tone) || citation_tone,
      heard_tone: fetch(syllable, :heard_tone),
      accept_set: fetch(syllable, :accept_set) || [],
      rule_fired: fetch(syllable, :rule_fired),
      tone_score: fetch(syllable, :tone_score),
      tone_decision: fetch(syllable, :tone_decision),
      tone_confidence: fetch(syllable, :tone_confidence) || fetch(tone, :confidence),
      alternatives: fetch(syllable, :alternatives) || fetch(tone, :alternatives) || [],
      initial_expected: string_or_nil(fetch(initial, :expected)),
      initial_heard: string_or_nil(fetch(initial, :heard)),
      initial_score: fetch(initial, :score),
      initial_decision: fetch(initial, :decision),
      final_expected: string_or_nil(fetch(final, :expected)),
      final_heard: string_or_nil(fetch(final, :heard)),
      final_score: fetch(final, :score),
      final_decision: fetch(final, :decision),
      policy_outcome:
        fetch(syllable, :policy_outcome) || outcome_to_string(fetch(syllable, :outcome)),
      start_ms: fetch(syllable, :start_ms),
      end_ms: fetch(syllable, :end_ms)
    }
  end

  defp outcome_to_string(nil), do: nil
  defp outcome_to_string(outcome) when is_atom(outcome), do: Atom.to_string(outcome)
  defp outcome_to_string(outcome) when is_binary(outcome), do: outcome
  defp outcome_to_string(_), do: nil

  defp pinyin_with_tone(pinyin, tone) do
    if is_binary(pinyin) and String.trim(pinyin) != "" and tone in 1..5 do
      try do
        Pinyin.apply_tone(pinyin, tone)
      rescue
        _ -> nil
      end
    end
  end

  defp string_or_nil(nil), do: nil
  defp string_or_nil(value) when is_binary(value), do: value
  defp string_or_nil(value) when is_integer(value) or is_float(value), do: to_string(value)
  defp string_or_nil(_), do: nil

  defp map_or_empty(%{} = map), do: map
  defp map_or_empty(_), do: %{}

  ## Internal: audio/misc

  defp signed_url(key) do
    Storage.signed_get_url(key)
  end

  defp existing_contour(kind, key) when is_binary(kind) and is_binary(key) and key != "" do
    Repo.get_by(ReferenceContour, target_kind: kind, target_key: key)
  end

  defp existing_contour(_, _), do: nil

  defp normalize_kind(kind) when kind in [:word, "word"], do: "word"
  defp normalize_kind(kind) when kind in [:sentence, "sentence"], do: "sentence"
  defp normalize_kind(_), do: nil

  defp normalize_attrs(attrs) when is_list(attrs) do
    if Keyword.keyword?(attrs), do: Map.new(attrs), else: %{}
  end

  defp normalize_attrs(%{} = attrs), do: attrs
  defp normalize_attrs(_), do: %{}

  defp opt(opts, key) do
    cond do
      is_list(opts) -> Keyword.get(opts, key)
      is_map(opts) -> fetch(opts, key)
      true -> nil
    end
  end

  defp fetch(map, key) when is_map(map) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp fetch(_, _), do: nil
end
