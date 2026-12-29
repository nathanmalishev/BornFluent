defmodule LanguageApp.Vocabulary.StoryLinker do
  @moduledoc """
  Links saved vocabulary to a matching sentence from a published story.

  Scans `user_word_progress` rows that have no `reference_sentence_id` yet
  (skipping `"new"` rows) and sets it to the best matching published-story
  sentence where the word appears, either through the token's
  `dictionary_entry_id` or the token's `surface` matching the entry's
  `simplified` form.

  Among matching sentences, the easiest match is chosen: lowest HSK story
  level first. Within the same HSK level, sentences with available audio
  (sentence or chapter audio) are preferred so flashcards can offer the "From
  the story" sentence playback, then deterministic story/chapter/sentence/token
  order (the first match found when levels cannot be compared).

  Rows already linked elsewhere (for example when the learner marked the word
  inside the reader) are never overwritten. Work is done in keyset-paginated
  batches to keep memory and SQLite write transactions small.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, UserWordProgress}

  @default_batch_size 500
  @default_max_batches 20
  @max_batch_size 1000
  @max_batches_limit 100

  @type summary :: %{
          scanned: non_neg_integer(),
          linked: non_neg_integer(),
          batches: non_neg_integer()
        }

  @doc """
  Links a batch of unlinked vocabulary rows and returns scan/link counts.

  Options:

    * `:batch_size` - rows processed per batch (default 500, clamped 1..1000)
    * `:max_batches` - safety cap on batches per call (default 20, clamped 1..100)
  """
  @spec link_missing(keyword()) :: summary()
  def link_missing(opts \\ []) do
    batch_size =
      opts
      |> Keyword.get(:batch_size, @default_batch_size)
      |> clamp(1, @max_batch_size)

    max_batches =
      opts
      |> Keyword.get(:max_batches, @default_max_batches)
      |> clamp(1, @max_batches_limit)

    do_batches(0, batch_size, max_batches, %{scanned: 0, linked: 0, batches: 0})
  end

  defp do_batches(_last_id, _batch_size, max_batches, %{batches: batches} = summary)
       when batches >= max_batches,
       do: summary

  defp do_batches(last_id, batch_size, max_batches, summary) do
    progress =
      Repo.all(
        from p in UserWordProgress,
          where: p.id > ^last_id and is_nil(p.reference_sentence_id) and p.status != "new",
          order_by: [asc: p.id],
          limit: ^batch_size,
          select: %{id: p.id, dictionary_entry_id: p.dictionary_entry_id}
      )

    case progress do
      [] ->
        summary

      _ ->
        entry_ids = progress |> Enum.map(& &1.dictionary_entry_id) |> Enum.uniq()

        entries =
          Repo.all(
            from d in DictionaryEntry,
              where: d.id in ^entry_ids,
              select: %{id: d.id, simplified: d.simplified, language_code: d.language_code}
          )

        sentence_by_entry =
          entries
          |> Enum.group_by(& &1.language_code)
          |> Enum.reduce(%{}, fn {language, language_entries}, acc ->
            Map.merge(acc, best_sentences(language_entries, language))
          end)

        linked = link_progress(progress, sentence_by_entry)

        summary = %{
          scanned: summary.scanned + length(progress),
          linked: summary.linked + linked,
          batches: summary.batches + 1
        }

        do_batches(List.last(progress).id, batch_size, max_batches, summary)
    end
  end

  defp link_progress(progress, sentence_by_entry) do
    progress
    |> Enum.reduce(%{}, fn %{id: id, dictionary_entry_id: entry_id}, acc ->
      case Map.get(sentence_by_entry, entry_id) do
        nil -> acc
        sentence_id -> Map.update(acc, sentence_id, [id], &[id | &1])
      end
    end)
    |> Enum.reduce(0, fn {sentence_id, progress_ids}, acc ->
      {count, _} =
        Repo.update_all(
          from(p in UserWordProgress,
            where: p.id in ^progress_ids and is_nil(p.reference_sentence_id)
          ),
          set: [reference_sentence_id: sentence_id]
        )

      acc + count
    end)
  end

  defp best_sentences([], _language), do: %{}

  defp best_sentences(entries, language) do
    entry_ids = Enum.map(entries, & &1.id)

    surfaces =
      entries
      |> Enum.map(& &1.simplified)
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    base =
      from t in Token,
        join: s in Sentence,
        on: s.id == t.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        where: st.status == "published" and st.language_code == ^language,
        order_by: [
          asc: st.hsk_level,
          asc: st.id,
          asc: c.position,
          asc: s.position,
          asc: t.position,
          asc: t.id
        ],
        select: %{
          entry_id: t.dictionary_entry_id,
          surface: t.surface,
          sentence_id: s.id,
          story_hsk_level: st.hsk_level,
          story_id: st.id,
          chapter_position: c.position,
          sentence_position: s.position,
          token_position: t.position,
          token_id: t.id,
          sentence_audio_url: s.audio_url,
          chapter_audio_url: c.audio_url
        }

    query =
      if surfaces == [] do
        where(base, [t], t.dictionary_entry_id in ^entry_ids)
      else
        where(
          base,
          [t],
          t.dictionary_entry_id in ^entry_ids or t.surface in ^surfaces
        )
      end

    entry_by_id = Map.new(entries, &{&1.id, &1})

    entries_by_simplified =
      entries
      |> Enum.filter(&is_binary(&1.simplified))
      |> Enum.map(&{String.trim(&1.simplified), &1.id})
      |> Enum.reject(fn {surface, _id} -> surface == "" end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    query
    |> Repo.all()
    |> Enum.sort_by(fn row ->
      {
        row.story_hsk_level || 99,
        if(row_has_audio?(row), do: 0, else: 1),
        row.story_id,
        row.chapter_position,
        row.sentence_position,
        row.token_position,
        row.token_id
      }
    end)
    |> Enum.reduce(%{}, fn row, acc ->
      matched_ids =
        []
        |> maybe_add_entry_id(row.entry_id, entry_by_id)
        |> Kernel.++(Map.get(entries_by_simplified, row.surface, []))

      Enum.reduce(matched_ids, acc, fn entry_id, acc ->
        if Map.has_key?(acc, entry_id) do
          acc
        else
          Map.put(acc, entry_id, row.sentence_id)
        end
      end)
    end)
  end

  defp row_has_audio?(row) do
    present?(row.sentence_audio_url) or present?(row.chapter_audio_url)
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp maybe_add_entry_id(ids, entry_id, entry_by_id) do
    if Map.has_key?(entry_by_id, entry_id), do: [entry_id | ids], else: ids
  end

  defp clamp(value, min, max) when is_integer(value), do: value |> max(min) |> min(max)
  defp clamp(_value, min, _max), do: min
end
