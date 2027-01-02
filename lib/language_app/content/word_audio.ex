defmodule LanguageApp.Content.WordAudio do
  @moduledoc """
  Generates and stores standalone pronunciation clips for dictionary words.

  Flashcards used to play a slice of the sentence clip (`stories` token
  offsets), which could sound clipped or bleed into neighbouring words. Word
  audio is now synthesized directly for the word surface (`simplified`) and
  stored once per dictionary entry on `dictionary_entries.audio_url`, with a
  deterministic storage key so the same word is reused across stories and
  imports.

  ## Key format

  `<prefix>/audio/words/<sha256-prefix>.mp3` when a prefix is supplied (seed
  content uses `"seed"`, `"ru/seed"`, `"es/seed"`, or `"fr/seed"` so
  `LanguageApp.Content.SeedAssets` syncs it). Lazy/user-generated clips use
  `audio/words/<sha256-prefix>.mp3` for Chinese and `<language>/audio/words/...`
  for non-Chinese languages so identical surface forms cannot collide across
  languages.

  Existing entries that already have an `audio_url` are reused instead of
  calling the speech provider again. `Pipeline.attach_audio/2` calls
  `ensure_entries_for_record/2` after sentence synthesis; imported/marked words
  can be filled in asynchronously by
  `LanguageApp.Content.Workers.GenerateWordAudioWorker`.

  All standalone word clips are always synthesized with the language's pinned
  default female voice (`LanguageApp.Content.Speech.default_voice/1`), regardless
  of any per-story narrator/character voice or caller `:voice` option. This
  keeps vocabulary and tone-guesser audio consistent across the app. Seed clips
  for non-Chinese languages live under their language prefix (for example
  `fr/seed/audio/words/<hash>.mp3`).
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Content.{SeedAssets, Speech}
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker
  alias LanguageApp.Vocabulary.DictionaryEntry

  @pubsub LanguageApp.PubSub
  @topic "word_audio"
  @default_concurrency 4
  @seed_prefix "seed"
  @pending_job_states ~w(available scheduled retryable executing)

  @type word_audio :: %{
          String.t() => String.t()
        }

  @doc """
  Deterministic storage key for a word pronunciation clip.

  `prefix` is optional; when nil/blank the key lives under `audio/words/`.
  """
  @spec key(String.t(), String.t() | nil, String.t() | nil) :: String.t()
  def key(simplified, pinyin, prefix \\ nil)

  def key(simplified, pinyin, prefix) when is_binary(simplified) do
    digest =
      :crypto.hash(:sha256, simplified <> <<0>> <> to_string(pinyin || ""))
      |> Base.encode16(case: :lower)
      |> binary_part(0, 24)

    case normalize_prefix(prefix) do
      nil -> "audio/words/#{digest}.mp3"
      prefix -> "#{prefix}/audio/words/#{digest}.mp3"
    end
  end

  def key(_simplified, _pinyin, _prefix), do: nil

  @doc """
  Synthesizes and stores standalone audio for `simplified`/`pinyin`.

  Options:

    * `:key_prefix` - storage prefix (nil/blank => `audio/words/...` for
      Chinese, `<language>/audio/words/...` for other languages)
    * `:speech_opts` - options passed to `LanguageApp.Content.Speech.synthesize/2`
      (including the adapter override in tests); any `:voice`/`:main_voice` is
      ignored because word clips always use the default female voice
    * `:voice` - ignored; word clips always use the default female voice
  """
  @spec synthesize_word(String.t(), String.t() | nil, keyword()) ::
          {:ok, %{simplified: String.t(), pinyin: String.t(), audio_url: String.t()}}
          | {:error, term()}
  def synthesize_word(simplified, pinyin, opts \\ [])

  def synthesize_word(simplified, pinyin, opts) when is_binary(simplified) do
    pinyin = to_string(pinyin || "")

    language =
      Keyword.get(opts, :language) ||
        Keyword.get(Keyword.get(opts, :speech_opts, []), :language, "zh")

    key_prefix = Keyword.get(opts, :key_prefix) || default_key_prefix(language)
    key = key(simplified, pinyin, key_prefix)
    speech_opts = build_speech_opts(opts, language)

    case Speech.synthesize(simplified, speech_opts) do
      {:ok, %{audio: audio}} when is_binary(audio) and audio != "" ->
        case Storage.put(key, audio, "audio/mpeg") do
          {:ok, _key} ->
            {:ok, %{simplified: simplified, pinyin: pinyin, audio_url: key}}

          {:error, reason} ->
            {:error, {:storage_put_failed, key, reason}}
        end

      {:ok, _result} ->
        {:error, :empty_audio}

      {:error, reason} ->
        {:error, {:speech_failed, simplified, reason}}
    end
  end

  def synthesize_word(_simplified, _pinyin, _opts), do: {:error, :invalid_word}

  @doc """
  Ensures a dictionary entry has standalone word audio stored and linked.

  Returns `{:ok, updated_entry}` or `{:error, reason}`. Existing
  `audio_url` values are preserved unless `force: true` is passed.
  """
  @spec ensure_entry_audio(DictionaryEntry.t(), keyword()) ::
          {:ok, DictionaryEntry.t()} | {:error, term()}
  def ensure_entry_audio(%DictionaryEntry{} = entry, opts \\ []) do
    opts = Keyword.put_new(opts, :language, Map.get(entry, :language_code) || "zh")
    force? = Keyword.get(opts, :force, false)
    current = entry.audio_url

    if not force? and present_string?(current) do
      {:ok, entry}
    else
      case synthesize_word(entry.simplified, entry.pinyin, opts) do
        {:ok, %{audio_url: audio_url}} ->
          update_entry_audio(entry, audio_url)

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Ensures standalone audio exists for every distinct dictionary token in a
  story manifest record.

  Returns `{:ok, word_audio}` where `word_audio` is a sorted list of
  `%{"simplified" => _, "pinyin" => _, "audio_url" => _}` maps suitable for
  storing in the manifest/record, or `{:error, reason}`.
  """
  @spec ensure_entries_for_record(map(), keyword()) :: {:ok, [word_audio()]} | {:error, term()}
  def ensure_entries_for_record(record, opts \\ []) when is_map(record) do
    opts =
      opts
      |> Keyword.put_new(:language, record["language"] || "zh")
      |> Keyword.update!(:language, &normalize_language_scope/1)

    pairs = collect_record_words(record)
    existing = existing_record_audio(record)
    concurrency = max(1, Keyword.get(opts, :tts_concurrency, @default_concurrency))

    results =
      pairs
      |> Task.async_stream(
        fn {simplified, pinyin} ->
          case Map.get(existing, {simplified, pinyin}) do
            key when is_binary(key) and key != "" ->
              ensure_existing_key(simplified, pinyin, key, opts)

            _ ->
              ensure_word(simplified, pinyin, opts)
          end
        end,
        max_concurrency: concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    Enum.reduce_while(results, {:ok, []}, fn
      {:ok, {:ok, word}}, {:ok, acc} ->
        {:cont, {:ok, [word | acc]}}

      {:ok, {:error, reason}}, _acc ->
        {:halt, {:error, reason}}

      {:exit, reason}, _acc ->
        {:halt, {:error, {:word_audio_task_exited, reason}}}
    end)
    |> case do
      {:ok, words} -> {:ok, Enum.sort_by(words, &{&1["simplified"], &1["pinyin"]})}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Updates the database `audio_url` for the matching `(simplified, pinyin)`
  dictionary entry, creating no rows.

  Returns `:ok`, `:missing`, or `{:error, reason}`. Used by manifest/pipeline
  persistence; generation itself goes through `ensure_entry_audio/2`. An
  optional `language` scopes the lookup so identical surface forms in two
  languages cannot update each other.
  """
  @spec put_audio_url(String.t(), String.t() | nil, String.t(), String.t() | nil) ::
          :ok | :missing | {:error, term()}
  def put_audio_url(simplified, pinyin, audio_url, language \\ nil)
      when is_binary(simplified) and is_binary(audio_url) do
    pinyin = to_string(pinyin || "")

    case find_entry(simplified, pinyin, language) do
      nil ->
        :missing

      %DictionaryEntry{audio_url: current} when current == audio_url ->
        :ok

      %DictionaryEntry{} = entry ->
        case update_entry_audio(entry, audio_url) do
          {:ok, _entry} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc """
  Links dictionary entries that have no `audio_url` to pregenerated seed clips.

  Seed clips use the deterministic `key/3` naming under `<prefix>/audio/words/`
  (default prefix `#{@seed_prefix}`). An entry is linked only when its clip file
  exists under the seed asset root, so missing clips are left alone and the
  browser fallback still applies. Existing `audio_url` values are preserved.

  Options:

    * `:root` - seed asset root directory (default `SeedAssets.default_root/0`)
    * `:prefix` - storage key prefix (default `#{@seed_prefix}`)

  Returns the number of dictionary entries actually linked. Entries whose
  `audio_url` becomes non-blank concurrently are skipped by the update condition
  and are not counted.
  """
  @spec link_seed_audio!(keyword()) :: non_neg_integer()
  def link_seed_audio!(opts \\ []) do
    root = Keyword.get_lazy(opts, :root, &SeedAssets.default_root/0)
    prefix = normalize_prefix(Keyword.get(opts, :prefix, @seed_prefix))
    language = normalize_language_scope(Keyword.get(opts, :language))

    base = from d in DictionaryEntry, where: is_nil(d.audio_url) or d.audio_url == ""

    query =
      case language do
        nil -> base
        lang -> from d in base, where: d.language_code == ^lang
      end

    entries =
      Repo.all(from d in query, select: {d.simplified, d.pinyin})

    rows =
      entries
      |> Enum.flat_map(fn {simplified, pinyin} ->
        key = key(simplified, pinyin, prefix)

        if seed_clip_exists?(root, key, prefix) do
          [%{simplified: simplified, pinyin: to_string(pinyin || ""), audio_url: key}]
        else
          []
        end
      end)

    {:ok, linked} =
      Repo.transaction(fn ->
        Enum.reduce(rows, 0, fn row, acc ->
          update_query =
            from(d in DictionaryEntry,
              where:
                d.simplified == ^row.simplified and d.pinyin == ^row.pinyin and
                  (is_nil(d.audio_url) or d.audio_url == "")
            )

          update_query =
            case language do
              nil -> update_query
              lang -> from d in update_query, where: d.language_code == ^lang
            end

          {count, _} =
            Repo.update_all(update_query, set: [audio_url: row.audio_url])

          acc + count
        end)
      end)

    linked
  end

  defp seed_clip_exists?(root, key, prefix) when is_binary(key) and is_binary(prefix) do
    relative =
      case String.replace_prefix(key, prefix <> "/", "") do
        ^key -> key
        relative -> relative
      end

    File.regular?(Path.join(root, relative))
  end

  defp seed_clip_exists?(_root, _key, _prefix), do: false

  @doc """
  Finds a dictionary entry by exact simplified form and pinyin, optionally
  scoped to a language, or nil.
  """
  @spec find_entry(String.t(), String.t() | nil, String.t() | nil) ::
          DictionaryEntry.t() | nil
  def find_entry(simplified, pinyin, language \\ nil)

  def find_entry(simplified, pinyin, language) when is_binary(simplified) do
    pinyin = to_string(pinyin || "")
    language = normalize_language_scope(language)

    query =
      from d in DictionaryEntry,
        where: d.simplified == ^simplified and d.pinyin == ^pinyin,
        limit: 1

    query =
      case language do
        nil -> query
        lang -> from d in query, where: d.language_code == ^lang
      end

    Repo.one(query)
  end

  def find_entry(_simplified, _pinyin, _language), do: nil

  ## Internal

  defp ensure_word(simplified, pinyin, opts) do
    language = Keyword.get(opts, :language)

    result =
      case find_entry(simplified, pinyin, language) do
        %DictionaryEntry{} = entry ->
          ensure_entry_audio(entry, opts)

        nil ->
          synthesize_word(simplified, pinyin, opts)
      end

    case result do
      {:ok, %DictionaryEntry{audio_url: audio_url}} ->
        {:ok, manifest_word(simplified, pinyin, audio_url)}

      {:ok, %{audio_url: audio_url}} ->
        {:ok, manifest_word(simplified, pinyin, audio_url)}

      {:error, reason} ->
        {:error, {:word_audio_failed, simplified, reason}}
    end
  end

  defp ensure_existing_key(simplified, pinyin, key, opts) do
    _ = put_audio_url(simplified, pinyin, key, Keyword.get(opts, :language))
    {:ok, manifest_word(simplified, pinyin, key)}
  end

  defp manifest_word(simplified, pinyin, audio_url) do
    %{
      "simplified" => simplified,
      "pinyin" => to_string(pinyin || ""),
      "audio_url" => audio_url
    }
  end

  @doc "Subscribes the caller to word-audio pending-status changes."
  @spec subscribe() :: :ok
  def subscribe do
    Phoenix.PubSub.subscribe(@pubsub, @topic)
  end

  @doc """
  Broadcasts that word-audio job pending status changed (for example a skipped
  job completed) so open vocabulary screens can re-check pending state.
  """
  @spec broadcast_pending_changed([integer()]) :: :ok
  def broadcast_pending_changed(entry_ids) when is_list(entry_ids) do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:word_audio_pending_changed, entry_ids})
  end

  @doc """
  Returns the subset of `entry_ids` that currently have an in-flight
  `GenerateWordAudioWorker` job (available, scheduled, retryable, or executing).
  """
  @spec pending_entry_ids([integer()]) :: MapSet.t(integer())
  def pending_entry_ids(entry_ids) when is_list(entry_ids) do
    ids = entry_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      MapSet.new()
    else
      worker = inspect(GenerateWordAudioWorker)

      Repo.all(
        from j in Oban.Job,
          where:
            j.worker == ^worker and j.state in @pending_job_states and
              fragment(
                "CAST(json_extract(?, '$.dictionary_entry_id') AS INTEGER)",
                j.args
              ) in ^ids,
          select: j.args
      )
      |> Enum.reduce(MapSet.new(), fn args, acc ->
        case pending_entry_id(args) do
          nil -> acc
          entry_id -> if entry_id in ids, do: MapSet.put(acc, entry_id), else: acc
        end
      end)
    end
  end

  defp pending_entry_id(%{"dictionary_entry_id" => entry_id}) when is_integer(entry_id),
    do: entry_id

  defp pending_entry_id(%{"dictionary_entry_id" => entry_id}) when is_binary(entry_id) do
    case Integer.parse(entry_id) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp pending_entry_id(_args), do: nil

  defp update_entry_audio(%DictionaryEntry{} = entry, audio_url) do
    entry
    |> DictionaryEntry.changeset(%{audio_url: audio_url})
    |> Repo.update()
  end

  defp collect_record_words(record) do
    (record["chapters"] || [])
    |> Enum.flat_map(fn chapter -> chapter["sentences"] || [] end)
    |> Enum.flat_map(fn sentence -> sentence["tokens"] || [] end)
    |> Enum.flat_map(fn token ->
      simplified = token["dictionary_simplified"]
      pinyin = token["dictionary_pinyin"]

      if is_binary(simplified) and simplified != "" and is_binary(pinyin) do
        [{simplified, pinyin}]
      else
        []
      end
    end)
    |> Enum.uniq()
  end

  defp existing_record_audio(record) do
    (record["word_audio"] || [])
    |> Enum.reduce(%{}, fn
      %{"simplified" => simplified, "pinyin" => pinyin, "audio_url" => audio_url}, acc
      when is_binary(simplified) and is_binary(audio_url) and audio_url != "" ->
        Map.put(acc, {simplified, to_string(pinyin || "")}, audio_url)

      _, acc ->
        acc
    end)
  end

  defp build_speech_opts(opts, language) do
    base = Keyword.get(opts, :speech_opts, [])

    base
    |> Keyword.delete(:main_voice)
    |> Keyword.put(:voice, Speech.default_voice(language))
    |> Keyword.put(:language, language)
  end

  defp default_key_prefix(language) do
    case normalize_language_code(language) do
      "zh" -> nil
      code when is_binary(code) -> code
      _ -> nil
    end
  end

  defp normalize_language_code(language) do
    case LanguageApp.Languages.normalize(to_string(language || "zh")) do
      nil -> nil
      code -> code
    end
  end

  defp normalize_language_scope(nil), do: nil

  defp normalize_language_scope(language) do
    case normalize_language_code(language) do
      nil -> raise ArgumentError, "unsupported language: #{inspect(language)}"
      code -> code
    end
  end

  defp normalize_prefix(nil), do: nil

  defp normalize_prefix(prefix) when is_binary(prefix) do
    case String.trim(prefix, "/") do
      "" -> nil
      cleaned -> cleaned
    end
  end

  defp normalize_prefix(_), do: nil

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""
end
