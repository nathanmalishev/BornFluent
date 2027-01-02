defmodule Mix.Tasks.Content.GenerateWordAudio do
  @shortdoc "Generate standalone pronunciation clips for dictionary words"
  @moduledoc """
  Backfills standalone word audio for dictionary entries.

      mix content.generate_word_audio
      mix content.generate_word_audio --all --prefix seed --concurrency 8
      mix content.generate_word_audio --manifest priv/repo/seed_data/stories.json

  By default this generates clips for dictionary entries referenced by story
  tokens (the words learners can actually encounter in stories). Pass `--all`
  to cover the entire dictionary. Entries that already have an `audio_url` are
  skipped unless `--force` is passed. Word clips are written under
  `<prefix>/audio/words/<hash>.mp3` (default prefix `seed`, matching the seed
  asset sync) and linked from `dictionary_entries.audio_url`.

  When a seed manifest exists and `--update-manifest` is not disabled, each
  story record's `"word_audio"` list is refreshed from the database so a later
  production boot can link existing dictionary entries to the new clips.

  Requires Azure Speech credentials (or a configured test adapter) and Python
  3, just like the story audio pipeline.
  """

  use Mix.Task

  import Ecto.Query

  alias LanguageApp.Content.{SeedManifest, WordAudio}
  alias LanguageApp.Languages
  alias LanguageApp.Library.Token
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @default_prefix "seed"
  @default_concurrency 4

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    run(args, [])
  end

  @doc false
  def run(args, runtime_opts) when is_list(runtime_opts) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          prefix: :string,
          all: :boolean,
          force: :boolean,
          limit: :integer,
          concurrency: :integer,
          manifest: :string,
          language: :string,
          update_manifest: :boolean
        ]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")
    if rest != [], do: Mix.raise("unexpected arguments: #{inspect(rest)}")

    language = opts[:language] || "zh"

    unless Languages.get(language) do
      Mix.raise("unsupported language: #{inspect(language)} (expected zh, ru, es, or fr)")
    end

    language = Languages.code(language)
    default_prefix = Languages.data(language)[:storage_prefix] || @default_prefix
    prefix = opts[:prefix] || default_prefix
    concurrency = max(1, opts[:concurrency] || @default_concurrency)
    all? = Keyword.get(opts, :all, false)
    force? = Keyword.get(opts, :force, false)
    limit = opts[:limit]
    manifest_path = opts[:manifest] || SeedManifest.default_path(language)
    update_manifest? = Keyword.get(opts, :update_manifest, true)
    speech_opts = Keyword.get(runtime_opts, :speech_opts, []) ++ [language: language]

    entries = candidate_entries(all?, limit, language)
    total = length(entries)

    Mix.shell().info(
      "Word audio: #{total} dictionary entr#{if total == 1, do: "y", else: "ies"} " <>
        "(scope=#{if all?, do: "all", else: "story-tokens"} prefix=#{prefix} " <>
        "concurrency=#{concurrency} force=#{force?})"
    )

    results =
      entries
      |> Task.async_stream(
        fn entry -> generate_for_entry(entry, prefix, speech_opts, force?) end,
        max_concurrency: concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    summary =
      entries
      |> Enum.zip(results)
      |> Enum.reduce(%{generated: 0, skipped: 0, failed: []}, fn {entry, outcome}, acc ->
        case outcome do
          {:ok, :generated} ->
            %{acc | generated: acc.generated + 1}

          {:ok, :skipped} ->
            %{acc | skipped: acc.skipped + 1}

          {:ok, {:failed, reason}} ->
            %{acc | failed: [{entry.simplified, reason} | acc.failed]}

          {:exit, reason} ->
            %{acc | failed: [{entry.simplified, {:task_exit, reason}} | acc.failed]}
        end
      end)

    manifest_updated? =
      if update_manifest? do
        update_manifest!(manifest_path, language)
      else
        false
      end

    Mix.shell().info("""
    Word audio summary:
      generated: #{summary.generated}
      skipped:   #{summary.skipped}
      failed:    #{length(summary.failed)}
      manifest:  #{if manifest_updated?, do: "updated #{manifest_path}", else: "unchanged"}
    """)

    if summary.failed != [] do
      details =
        summary.failed
        |> Enum.take(10)
        |> Enum.map_join("; ", fn {word, reason} -> "#{word}: #{inspect(reason)}" end)

      Mix.raise("#{length(summary.failed)} word audio generation(s) failed: #{details}")
    end

    :ok
  end

  defp candidate_entries(all?, limit, language) do
    entries =
      if all? do
        Repo.all(
          from d in DictionaryEntry,
            where: d.language_code == ^language,
            order_by: [asc: d.id]
        )
      else
        Repo.all(
          from d in DictionaryEntry,
            join: t in Token,
            on: t.dictionary_entry_id == d.id,
            where: d.language_code == ^language,
            distinct: true,
            order_by: [asc: d.id]
        )
      end

    if is_integer(limit) and limit >= 0, do: Enum.take(entries, limit), else: entries
  end

  defp generate_for_entry(%DictionaryEntry{} = entry, prefix, speech_opts, force?) do
    if not force? and present_string?(entry.audio_url) do
      :skipped
    else
      case WordAudio.ensure_entry_audio(entry,
             key_prefix: prefix,
             speech_opts: speech_opts,
             language: Map.get(entry, :language_code) || "zh",
             force: force?
           ) do
        {:ok, _updated} -> :generated
        {:error, reason} -> {:failed, reason}
      end
    end
  end

  defp update_manifest!(manifest_path, language) do
    case SeedManifest.load(manifest_path) do
      {:ok, manifest} ->
        words_by_key =
          Repo.all(
            from d in DictionaryEntry,
              where: d.language_code == ^language,
              where: not is_nil(d.audio_url) and d.audio_url != "",
              select: {d.simplified, d.pinyin, d.audio_url}
          )
          |> Map.new(fn {simplified, pinyin, audio_url} ->
            {{simplified, pinyin}, audio_url}
          end)

        stories = manifest["stories"] || []

        updated_stories =
          Enum.map(stories, fn story ->
            pairs = story_word_pairs(story)

            existing =
              (story["word_audio"] || [])
              |> Enum.reduce(%{}, fn
                %{"simplified" => simplified, "pinyin" => pinyin, "audio_url" => audio_url}, acc
                when is_binary(audio_url) and audio_url != "" ->
                  Map.put(acc, {simplified, to_string(pinyin || "")}, audio_url)

                _, acc ->
                  acc
              end)

            word_audio =
              pairs
              |> Enum.flat_map(fn {simplified, pinyin} = key ->
                case Map.get(words_by_key, key) || Map.get(existing, key) do
                  audio_url when is_binary(audio_url) and audio_url != "" ->
                    [
                      %{
                        "simplified" => simplified,
                        "pinyin" => pinyin,
                        "audio_url" => audio_url
                      }
                    ]

                  _ ->
                    []
                end
              end)
              |> Enum.sort_by(&{&1["simplified"], &1["pinyin"]})

            Map.put(story, "word_audio", word_audio)
          end)

        if updated_stories == stories do
          false
        else
          SeedManifest.save!(Map.put(manifest, "stories", updated_stories), manifest_path)
          true
        end

      {:error, _reason} ->
        false
    end
  end

  defp story_word_pairs(story) do
    (story["chapters"] || [])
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
    |> Enum.sort()
  end

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""
end
