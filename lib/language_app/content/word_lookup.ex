defmodule LanguageApp.Content.WordLookup do
  @moduledoc """
  Batched DeepSeek dictionary lookup for imported Chinese words that have no
  English definition yet.

  Imported words that are not found in the HSK/dictionary data are created with
  an empty pinyin and empty definitions. This module first resolves missing
  entries from the local full CC-CEDICT table (no API cost), then sends any
  remaining Chinese words to DeepSeek in one batch, validates the returned
  JSON, and fills only missing fields on each dictionary entry (definitions,
  and pinyin/HSK level when blank). Existing definitions and existing
  pinyin/HSK values are never overwritten. DeepSeek lookups are hard-capped per
  entry so unresolved words cannot consume tokens indefinitely.

  Updates are broadcast on `"word_definitions"` so open vocabulary screens can
  refresh automatically.
  """

  import Ecto.Query

  alias LanguageApp.Content.{Cedict, DeepSeek}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{DictionaryEntry, UserWordProgress}

  @pubsub LanguageApp.PubSub
  @topic "word_definitions"
  @lookup_status_topic "word_lookup_status"
  @max_lookup_attempts 5
  @pending_job_states ~w(available scheduled retryable executing)

  @doc "Maximum number of DeepSeek lookups attempted per dictionary entry."
  @spec max_lookup_attempts() :: pos_integer()
  def max_lookup_attempts, do: @max_lookup_attempts

  @type lookup_result :: %{
          pinyin: String.t() | nil,
          definitions: [String.t()],
          hsk_level: 1..9 | nil
        }

  @doc "Subscribes the caller to dictionary definition updates."
  @spec subscribe() :: :ok
  def subscribe do
    Phoenix.PubSub.subscribe(@pubsub, @topic)
  end

  @doc "Broadcasts that the given dictionary entries were updated."
  @spec broadcast_updated([integer()]) :: :ok
  def broadcast_updated(entry_ids) when is_list(entry_ids) do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:word_definitions_updated, entry_ids})
  end

  @doc """
  Subscribes the caller to definition lookup status events (e.g. job finished).
  Kept separate from definition updates so screens that only care about
  definitions (such as the reader) do not receive status messages.
  """
  @spec subscribe_lookup_status() :: :ok
  def subscribe_lookup_status do
    Phoenix.PubSub.subscribe(@pubsub, @lookup_status_topic)
  end

  @doc """
  Broadcasts that a definition lookup job finished, regardless of whether it
  produced definitions. Open vocabulary screens reload to re-check whether the
  entry is still pending (e.g. retryable) or has become unavailable.
  """
  @spec broadcast_lookup_finished([integer()]) :: :ok
  def broadcast_lookup_finished(entry_ids) when is_list(entry_ids) do
    Phoenix.PubSub.broadcast(
      @pubsub,
      @lookup_status_topic,
      {:word_lookup_finished, entry_ids}
    )
  end

  @doc """
  Returns the subset of `entry_ids` that currently have an in-flight
  `LookupWordDefinitionsWorker` job (available, scheduled, retryable, or
  executing).
  """
  @spec pending_entry_ids([integer()]) :: MapSet.t(integer())
  def pending_entry_ids(entry_ids) when is_list(entry_ids) do
    ids = entry_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      MapSet.new()
    else
      worker = inspect(LanguageApp.Content.Workers.LookupWordDefinitionsWorker)
      id_set = MapSet.new(ids)
      ids_json = "[" <> Enum.map_join(ids, ",", &Integer.to_string/1) <> "]"

      Repo.all(
        from j in Oban.Job,
          where:
            j.worker == ^worker and j.state in @pending_job_states and
              fragment(
                "EXISTS (SELECT 1 FROM json_each(?, '$.entry_ids') je WHERE CAST(je.value AS INTEGER) IN (SELECT CAST(value AS INTEGER) FROM json_each(?)))",
                j.args,
                ^ids_json
              ),
          select: j.args
      )
      |> Enum.reduce(MapSet.new(), fn args, acc ->
        args
        |> pending_entry_ids_from_args()
        |> Enum.reduce(acc, fn entry_id, inner_acc ->
          if MapSet.member?(id_set, entry_id),
            do: MapSet.put(inner_acc, entry_id),
            else: inner_acc
        end)
      end)
    end
  end

  defp pending_entry_ids_from_args(%{"entry_ids" => entry_ids}) when is_list(entry_ids) do
    entry_ids
    |> Enum.map(&parse_id/1)
    |> Enum.filter(&is_integer/1)
  end

  defp pending_entry_ids_from_args(_args), do: []

  @doc """
  Returns true when a dictionary entry has no usable English definition.
  """
  @spec missing_definition?(DictionaryEntry.t() | map()) :: boolean()
  def missing_definition?(%DictionaryEntry{definitions: definitions}),
    do: not definitions_present?(definitions)

  def missing_definition?(%{definitions: definitions}),
    do: not definitions_present?(definitions)

  def missing_definition?(_entry), do: true

  @doc """
  Returns true when the entry still lacks a definition and is below the
  definition-lookup attempt cap.
  """
  @spec lookup_eligible?(DictionaryEntry.t() | map()) :: boolean()
  def lookup_eligible?(entry) do
    missing_definition?(entry) and
      attempts_left?(Map.get(entry, :definition_lookup_attempts, 0))
  end

  @doc """
  Returns the missing-definition entries among `entry_ids` that still have
  lookup attempts remaining (below the hard cap).
  """
  @spec missing_entries([integer()]) :: [DictionaryEntry.t()]
  def missing_entries(entry_ids) when is_list(entry_ids) do
    ids = normalize_ids(entry_ids)

    if ids == [] do
      []
    else
      Repo.all(from d in DictionaryEntry, where: d.id in ^ids)
      |> Enum.filter(&lookup_eligible?/1)
    end
  end

  @doc """
  Enqueues a DeepSeek lookup job for a dictionary entry when it has no usable
  English definition. No-op for entries that already have one.
  """
  @spec enqueue_if_missing(DictionaryEntry.t() | integer() | nil) :: :ok
  def enqueue_if_missing(%DictionaryEntry{id: id}), do: enqueue_if_missing(id)

  def enqueue_if_missing(id) when is_integer(id) do
    enqueue_entries([id])
  end

  def enqueue_if_missing(_), do: :ok

  @doc """
  Enqueues DeepSeek lookup batches for a user's saved dictionary entries that
  have no English definition. Does nothing when nothing is missing.
  """
  @spec enqueue_for_user(integer()) :: :ok
  def enqueue_for_user(user_id) when is_integer(user_id) do
    entry_ids =
      Repo.all(
        from p in UserWordProgress,
          join: d in DictionaryEntry,
          on: d.id == p.dictionary_entry_id,
          where: p.user_id == ^user_id and p.status != "new",
          select: d
      )
      |> Enum.filter(&lookup_eligible?/1)
      |> Enum.map(& &1.id)
      |> Enum.uniq()

    enqueue_entries(entry_ids)
  end

  @doc """
  Filters `entry_ids` to entries that still lack definitions and enqueues one
  batched lookup job per chunk.
  """
  @spec enqueue_entries([integer()]) :: :ok
  def enqueue_entries(entry_ids) when is_list(entry_ids) do
    entry_ids
    |> missing_entries()
    |> Enum.group_by(&(&1.language_code || "zh"))
    |> Enum.each(fn {_language, entries} ->
      entries
      |> Enum.map(& &1.id)
      |> Enum.uniq()
      |> LanguageApp.Content.Workers.LookupWordDefinitionsWorker.enqueue()
    end)

    :ok
  end

  @doc """
  Looks up all missing words for `entry_ids`: first against local CC-CEDICT,
  then (for any still unresolved entries below the attempt cap) in one batched
  DeepSeek call, persisting returned definitions/pinyin/HSK values.

  Returns `{:ok, summary}` or `{:error, reason}` from the LLM adapter.
  """
  @spec fill_entries([integer()], keyword()) ::
          {:ok, map()} | {:error, term()}
  def fill_entries(entry_ids, opts \\ []) when is_list(entry_ids) and is_list(opts) do
    entries = missing_entries(entry_ids)

    if entries == [] do
      {:ok, %{requested: 0, updated: 0, updated_ids: [], unresolved_ids: []}}
    else
      requested = length(entries)
      {cedict_updated_ids, remaining} = fill_from_cedict(entries)

      if cedict_updated_ids != [] do
        publish_updates(cedict_updated_ids)
      end

      finish_fill(requested, cedict_updated_ids, remaining, opts)
    end
  end

  defp finish_fill(requested, updated_ids, [], _opts) do
    {:ok,
     %{
       requested: requested,
       updated: length(updated_ids),
       updated_ids: updated_ids,
       unresolved_ids: []
     }}
  end

  defp finish_fill(requested, cedict_updated_ids, remaining, opts) do
    reserved = reserve_lookup_attempts(remaining)
    reserved_ids = MapSet.new(reserved, & &1.id)

    not_reserved_ids =
      remaining
      |> Enum.reject(&MapSet.member?(reserved_ids, &1.id))
      |> Enum.map(& &1.id)

    if reserved == [] do
      {:ok,
       %{
         requested: requested,
         updated: length(cedict_updated_ids),
         updated_ids: cedict_updated_ids,
         unresolved_ids: not_reserved_ids
       }}
    else
      case lookup_deepseek(reserved, opts) do
        {:ok, {deepseek_updated_ids, deepseek_unresolved_ids}} ->
          if deepseek_updated_ids != [] do
            publish_updates(deepseek_updated_ids)
          end

          updated_ids = cedict_updated_ids ++ deepseek_updated_ids

          {:ok,
           %{
             requested: requested,
             updated: length(updated_ids),
             updated_ids: updated_ids,
             unresolved_ids: deepseek_unresolved_ids ++ not_reserved_ids
           }}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp lookup_words(entries) do
    entries
    |> Enum.map(& &1.simplified)
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp fill_from_cedict(entries) do
    {updated_ids, remaining} =
      Enum.reduce(entries, {[], []}, fn entry, {updated_acc, remaining_acc} ->
        result =
          if chinese_entry?(entry) do
            Cedict.lookup(entry.simplified, pinyin: entry.pinyin)
          else
            :not_found
          end

        case result do
          {:ok, cedict_result} ->
            attrs = update_attrs(entry, cedict_result)

            case Vocabulary.update_dictionary_entry(entry, attrs, invalidate_cache: false) do
              {:ok, updated} -> {[updated.id | updated_acc], remaining_acc}
              {:error, _changeset} -> {updated_acc, [entry | remaining_acc]}
            end

          :not_found ->
            {updated_acc, [entry | remaining_acc]}
        end
      end)

    {Enum.reverse(updated_ids), Enum.reverse(remaining)}
  end

  defp chinese_entry?(entry), do: (entry.language_code || "zh") == "zh"

  defp lookup_deepseek(entries, opts) do
    batches =
      entries
      |> Enum.group_by(&(&1.language_code || "zh"))
      |> Enum.map(fn {language, group_entries} ->
        {language, group_entries, lookup_words(group_entries)}
      end)

    results =
      Enum.reduce_while(batches, {:ok, []}, fn {language, group_entries, words}, {:ok, acc} ->
        case DeepSeek.lookup_words(words, Keyword.put(opts, :language, language)) do
          {:ok, response} ->
            {:cont, {:ok, [{group_entries, parse_response(response)} | acc]}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)

    case results do
      {:error, reason} ->
        {:error, reason}

      {:ok, batches} ->
        {updated_ids, unresolved_ids} =
          batches
          |> Enum.reverse()
          |> Enum.reduce({[], []}, fn {group_entries, parsed}, {updated_acc, unresolved_acc} ->
            {group_updated, group_unresolved} =
              Enum.reduce(group_entries, {[], []}, fn entry, {upd_acc, unres_acc} ->
                case Map.get(parsed, String.trim(to_string(entry.simplified))) do
                  %{definitions: [_ | _]} = result ->
                    attrs = update_attrs(entry, result)

                    case Vocabulary.update_dictionary_entry(entry, attrs, invalidate_cache: false) do
                      {:ok, updated} -> {[updated.id | upd_acc], unres_acc}
                      {:error, _changeset} -> {upd_acc, [entry.id | unres_acc]}
                    end

                  _ ->
                    {upd_acc, [entry.id | unres_acc]}
                end
              end)

            {updated_acc ++ Enum.reverse(group_updated),
             unresolved_acc ++ Enum.reverse(group_unresolved)}
          end)

        {:ok, {updated_ids, unresolved_ids}}
    end
  end

  defp publish_updates(updated_ids) do
    LanguageApp.MobileAPI.CatalogCache.reset_dictionary()
    broadcast_updated(updated_ids)
  end

  # Atomically increments the attempt counter only for entries still below the
  # cap. Concurrent jobs cannot push an entry past the cap because the UPDATE
  # filters on `definition_lookup_attempts < @max_lookup_attempts` and returns
  # only the rows it actually incremented.
  defp reserve_lookup_attempts([]), do: []

  defp reserve_lookup_attempts(entries) do
    ids = Enum.map(entries, & &1.id)

    query =
      from d in DictionaryEntry,
        where: d.id in ^ids and d.definition_lookup_attempts < @max_lookup_attempts,
        select: d.id

    {_count, reserved_ids} = Repo.update_all(query, inc: [definition_lookup_attempts: 1])
    reserved = MapSet.new(reserved_ids)

    Enum.filter(entries, &MapSet.member?(reserved, &1.id))
  end

  defp attempts_left?(attempts) when is_integer(attempts), do: attempts < @max_lookup_attempts
  defp attempts_left?(_attempts), do: true

  @doc false
  def normalize_ids(entry_ids) when is_list(entry_ids) do
    entry_ids
    |> Enum.map(&parse_id/1)
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp parse_id(value) when is_integer(value) and value > 0, do: value

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> nil
    end
  end

  defp parse_id(_value), do: nil

  defp parse_response(%{"words" => list}) when is_list(list), do: normalize_results(list)
  defp parse_response(%{words: list}) when is_list(list), do: normalize_results(list)
  defp parse_response(%{"results" => list}) when is_list(list), do: normalize_results(list)
  defp parse_response(%{results: list}) when is_list(list), do: normalize_results(list)
  defp parse_response(_response), do: %{}

  defp normalize_results(list) do
    Enum.reduce(list, %{}, fn item, acc ->
      simplified = item |> fetch("simplified") |> to_string() |> String.trim()
      definitions = item |> fetch("definitions") |> normalize_definitions()
      pinyin = item |> fetch("pinyin") |> normalize_optional_string()
      hsk_level = item |> fetch("hsk_level") |> parse_hsk_level()

      if simplified != "" and definitions != [] do
        Map.put(acc, simplified, %{
          pinyin: pinyin,
          definitions: definitions,
          hsk_level: hsk_level
        })
      else
        acc
      end
    end)
  end

  defp update_attrs(entry, result) do
    %{definitions: result.definitions}
    |> maybe_put(
      :pinyin,
      if(not present_string?(entry.pinyin), do: result.pinyin, else: nil)
    )
    |> maybe_put(
      :hsk_level,
      if(is_nil(entry.hsk_level), do: result.hsk_level, else: nil)
    )
  end

  defp normalize_definitions(list) when is_list(list) do
    list
    |> Enum.map(&normalize_optional_string/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.take(3)
  end

  defp normalize_definitions(value) when is_binary(value) do
    case normalize_optional_string(value) do
      nil -> []
      definition -> [definition]
    end
  end

  defp normalize_definitions(_value), do: []

  defp normalize_optional_string(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_optional_string(_value), do: nil

  defp parse_hsk_level(level) when is_integer(level) and level in 1..9, do: level

  defp parse_hsk_level(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {parsed, ""} when parsed in 1..9 -> parsed
      _ -> nil
    end
  end

  defp parse_hsk_level(_level), do: nil

  defp definitions_present?(definitions) when is_list(definitions) do
    Enum.any?(definitions, &definition_present?/1)
  end

  defp definitions_present?(%{} = definitions) do
    definitions_present?(Map.values(definitions))
  end

  defp definitions_present?(definition), do: definition_present?(definition)

  defp definition_present?(definition) when is_binary(definition),
    do: String.trim(definition) != ""

  defp definition_present?(definition) when is_map(definition) do
    definitions_present?(Map.values(definition))
  end

  defp definition_present?(_definition), do: false

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""

  @key_atoms %{
    "simplified" => :simplified,
    "definitions" => :definitions,
    "pinyin" => :pinyin,
    "hsk_level" => :hsk_level
  }

  defp fetch(map, key) when is_map(map) do
    cond do
      Map.has_key?(map, key) ->
        Map.get(map, key)

      atom = Map.get(@key_atoms, key) ->
        Map.get(map, atom)

      true ->
        nil
    end
  end

  defp fetch(_map, _key), do: nil

  defp maybe_put(map, _key, value) when value in [nil, ""], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
