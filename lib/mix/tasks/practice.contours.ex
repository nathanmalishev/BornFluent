defmodule Mix.Tasks.Practice.Contours do
  @shortdoc "Dev-only: precompute reference F0 contours from local model audio"

  @moduledoc """
  Dev-only offline task that extracts reference pitch contours from local model
  audio via `scripts/pitch_reference.py` (librosa.pyin) and caches them in
  `practice_reference_contours` (`contour` JSON + `syllables` targets).

      mix practice.contours --scope all --limit 20

  Options:

    * `--scope` - `all` (default), `sentences`, or `words`
    * `--limit` - optional cap per scope
    * `--python` - `python3` by default; point at a venv interpreter with
      `librosa`/`numpy` installed (`pip install librosa numpy`)
    * `--script` - override path to `scripts/pitch_reference.py`

  Not part of production boot or request path; raises in prod. Only local
  storage files are processed (R2 objects are skipped). Missing contours simply
  fall back to canonical `Practice.ToneTargets` chart bands.
  """

  use Mix.Task

  import Ecto.Query

  alias LanguageApp.Practice
  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local
  alias LanguageApp.Vocabulary.DictionaryEntry

  @impl Mix.Task
  def run(args) do
    if Mix.env() == :prod do
      Mix.raise(
        "mix practice.contours is a development-only task (Python/librosa is not in production)"
      )
    end

    Mix.Task.run("app.start")
    config = parse_args(args)
    script = config.script || default_script_path()

    unless File.exists?(script) do
      Mix.raise("pitch reference script not found: #{script}")
    end

    results =
      case config.scope do
        "words" -> process_words(script, config)
        "sentences" -> process_sentences(script, config)
        _ -> process_words(script, config) ++ process_sentences(script, config)
      end

    ok = Enum.count(results, &(&1 == :ok))
    skipped = Enum.count(results, &(&1 == :skipped))
    failed = Enum.reject(results, &(&1 in [:ok, :skipped]))

    Mix.shell().info(
      "practice.contours: scope=#{config.scope} ok=#{ok} skipped=#{skipped} failed=#{length(failed)}"
    )

    if failed != [] do
      Mix.shell().error("Failed items: #{inspect(Enum.take(failed, 5))}")
    end

    :ok
  end

  defp process_sentences(script, config) do
    sentences = Practice.list_practice_sentences(nil, limit: config.limit || 20)

    Enum.map(sentences, fn sentence ->
      key = sentence.audio_url

      with true <- is_binary(key) and key != "",
           audio_path when is_binary(audio_path) <- local_audio_path(key),
           {:ok, targets} <- Practice.sentence_target_syllables(sentence) do
        spans =
          Enum.filter(targets, fn target ->
            is_integer(Map.get(target, :start_ms)) and is_integer(Map.get(target, :end_ms)) and
              Map.get(target, :end_ms) > Map.get(target, :start_ms)
          end)
          |> Enum.map(fn target ->
            %{index: target.index, start_ms: target.start_ms, end_ms: target.end_ms}
          end)

        args =
          if spans == [] do
            ["--audio", audio_path, "--text", sentence.zh_text || ""]
          else
            ["--audio", audio_path, "--spans", Jason.encode!(spans)]
          end

        synthesize_contour(script, config, args, %{
          target_kind: "sentence",
          target_key: "sentence:#{sentence.id}",
          text: sentence.zh_text || "",
          pinyin_numeric: numeric_pinyin(sentence.pinyin),
          voice: nil,
          audio_storage_key: key,
          syllables: targets
        })
      else
        false -> :skipped
        nil -> :skipped
        _ -> :skipped
      end
    end)
  end

  defp process_words(script, config) do
    query =
      from d in DictionaryEntry,
        where: not is_nil(d.hsk_level),
        order_by: [asc: d.hsk_level, asc_nulls_last: d.frequency_rank, asc: d.id]

    query =
      if is_integer(config.limit) and config.limit > 0,
        do: limit(query, ^config.limit),
        else: query

    query
    |> Repo.all()
    |> Enum.map(fn entry ->
      contour = Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}")

      with %{} = contour <- contour,
           key when is_binary(key) and key != "" <- contour.audio_storage_key,
           audio_path when is_binary(audio_path) <- local_audio_path(key),
           {:ok, targets} <- Practice.ensure_target_syllables("word", entry) do
        synthesize_contour(script, config, ["--audio", audio_path, "--text", entry.simplified], %{
          target_kind: "word",
          target_key: "dictionary_entry:#{entry.id}",
          text: entry.simplified,
          pinyin_numeric: numeric_pinyin(entry.pinyin),
          voice: contour.voice,
          audio_storage_key: key,
          syllables: targets
        })
      else
        _ -> :skipped
      end
    end)
  end

  defp synthesize_contour(script, config, script_args, base_attrs) do
    tmp_path =
      Path.join(
        System.tmp_dir!(),
        "practice-contour-#{System.unique_integer([:positive])}.json"
      )

    try do
      args = [script, "--out", tmp_path | script_args]

      case System.cmd(config.python, args, stderr_to_stdout: true) do
        {_output, 0} ->
          with {:ok, body} <- File.read(tmp_path),
               {:ok, decoded} <- Jason.decode(body),
               {:ok, _contour} <-
                 Practice.upsert_reference_contour(
                   Map.merge(base_attrs, %{
                     duration_ms: decoded["duration_ms"],
                     contour: decoded
                   })
                 ) do
            :ok
          else
            error -> {:error, base_attrs.target_key, error}
          end

        {output, code} ->
          {:error, base_attrs.target_key, {:script_failed, code, String.slice(output, 0, 200)}}
      end
    after
      File.rm(tmp_path)
    end
  end

  defp local_audio_path(key) do
    if Storage.adapter() == Local do
      path = Local.path_for(key)
      if File.exists?(path), do: path, else: nil
    else
      nil
    end
  end

  defp numeric_pinyin(nil), do: nil

  defp numeric_pinyin(pinyin) when is_binary(pinyin) do
    if String.trim(pinyin) == "" do
      nil
    else
      case Practice.Pinyin.to_numeric(pinyin) do
        {:ok, numeric} -> numeric
        _ -> nil
      end
    end
  end

  defp default_script_path do
    cwd_path = Path.expand("scripts/pitch_reference.py")
    source_path = Path.expand("../../../scripts/pitch_reference.py", __DIR__)

    if File.exists?(cwd_path), do: cwd_path, else: source_path
  end

  defp parse_args(args) do
    {opts, _rest, _invalid} =
      OptionParser.parse(args,
        strict: [scope: :string, limit: :integer, python: :string, script: :string]
      )

    scope =
      case opts[:scope] do
        value when value in ["all", "sentences", "words"] -> value
        _ -> "all"
      end

    %{
      scope: scope,
      limit: opts[:limit],
      python: opts[:python] || "python3",
      script: opts[:script]
    }
  end
end
