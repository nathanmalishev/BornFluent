defmodule Mix.Tasks.Practice.PrepareWords do
  @shortdoc "Pre-generate cached word model audio (Azure TTS REST)"

  @moduledoc """
  Pre-generates cached model audio for practice words using
  `LanguageApp.Practice.ensure_word_audio/1` (Azure Speech REST; no Python at
  runtime).

      mix practice.prepare_words
      mix practice.prepare_words --levels 1,2,3
      mix practice.prepare_words --levels 1-3 --limit 50 --sync

  Options:

    * `--levels` - comma/range list of HSK levels (default `1,2,3`)
    * `--limit` - optional total cap for the run (default all matching entries)
    * `--sync` - generate synchronously instead of enqueuing `:audio` Oban
      jobs (`LanguageApp.Practice.Workers.PrepareWordAudio`)

  Requires `AZURE_SPEECH_KEY` and `AZURE_SPEECH_REGION` (directly or from the
  untracked `.env` loaded in dev by `config/runtime.exs`). Keys are never
  printed. Existing cached entries are skipped by the `WordAudio` cache.
  """

  use Mix.Task

  import Ecto.Query

  alias LanguageApp.Practice
  alias LanguageApp.Practice.Workers.PrepareWordAudio
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @default_levels [1, 2, 3]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    run(args, [])
  end

  @doc false
  def run(args, _runtime_opts) when is_list(args) do
    config = parse_args(args)
    entries = load_entries(config.levels, config.limit)

    if entries == [] do
      Mix.shell().info(
        "No dictionary entries found for HSK levels #{Enum.join(config.levels, ",")}."
      )
    else
      results = Enum.map(entries, &process_entry(&1, config.sync))
      ok = Enum.count(results, &(&1 == :ok))
      skipped = Enum.count(results, &(&1 == :skipped))
      failed = Enum.reject(results, &(&1 in [:ok, :skipped]))

      Mix.shell().info(
        "prepare_words: levels=#{Enum.join(config.levels, ",")} total=#{length(entries)} " <>
          "ok=#{ok} skipped=#{skipped} failed=#{length(failed)} mode=#{if config.sync, do: "sync", else: "enqueue"}"
      )

      if failed != [] do
        Mix.raise(
          "prepare_words failed for #{length(failed)} entries: #{inspect(Enum.take(failed, 5))}"
        )
      end
    end

    :ok
  end

  defp process_entry(entry, true) do
    case Practice.ensure_word_audio(entry) do
      {:ok, _audio} -> :ok
      {:error, :not_configured} -> :skipped
      {:error, reason} -> {:error, entry.id, reason}
    end
  end

  defp process_entry(entry, false) do
    contour = Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}")

    if contour && contour.audio_storage_key not in [nil, ""] do
      :skipped
    else
      case PrepareWordAudio.new(%{dictionary_entry_id: entry.id}) |> Oban.insert() do
        {:ok, _job} -> :ok
        {:error, reason} -> {:error, entry.id, reason}
      end
    end
  end

  defp load_entries(levels, limit) do
    query =
      from d in DictionaryEntry,
        where: d.hsk_level in ^levels,
        order_by: [asc: d.hsk_level, asc_nulls_last: d.frequency_rank, asc: d.id]

    query = if is_integer(limit) and limit > 0, do: limit(query, ^limit), else: query
    Repo.all(query)
  end

  defp parse_args(args) do
    {opts, _rest, _invalid} =
      OptionParser.parse(args,
        strict: [levels: :string, limit: :integer, sync: :boolean]
      )

    levels =
      case opts[:levels] do
        nil -> @default_levels
        value -> parse_levels(value)
      end

    if levels == [] do
      Mix.raise("Expected --levels such as 1,2,3 or 1-3")
    end

    %{levels: levels, limit: opts[:limit], sync: opts[:sync] == true}
  end

  defp parse_levels(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.flat_map(fn part ->
      part = String.trim(part)

      cond do
        Regex.match?(~r/^\d+$/, part) ->
          [String.to_integer(part)]

        Regex.match?(~r/^\d+\s*-\s*\d+$/, part) ->
          [start_str, end_str] = String.split(part, "-", parts: 2)
          start_level = String.to_integer(String.trim(start_str))
          end_level = String.to_integer(String.trim(end_str))

          if end_level >= start_level do
            Enum.to_list(start_level..end_level)
          else
            []
          end

        true ->
          []
      end
    end)
    |> Enum.filter(&(&1 in 1..9))
    |> Enum.uniq()
    |> Enum.sort()
  end
end
