defmodule Mix.Tasks.Practice.Validate do
  @shortdoc "Validate the live TonePerfect adapter against a recordings manifest"

  @moduledoc """
  Dev/ops validation harness for pronunciation assessment (no UI).

      mix practice.validate --manifest /tmp/practice_manifest.json \
        --out docs/PITCH_TRAINER_VALIDATION.md \
        --json-out .claude/plans/pitch-trainer/validation-results.json

  The manifest is JSON:

      {
        "entries": [
          {
            "id": "sentence_nihao",
            "kind": "sentence",
            "text": "你好，我们一起学习吧。",
            "pinyin": "Nǐ hǎo, wǒmen yīqǐ xuéxí ba.",
            "task": "connected_speech",
            "audio_path": "priv/static/uploads/seed/audio/...",
            "tags": ["correct_audio", "sandhi"],
            "send_pinyin": false,
            "tokens": [{"surface": "你好", "pinyin": "nǐ hǎo", "char_start": 0, "char_end": 2}]
          }
        ]
      }

  Each entry runs through the real `LanguageApp.Practice.Assessment.TonePerfect`
  adapter (unless `runtime_opts[:assess_fun]` injects a stub in tests), then
  through the same `Practice.Pinyin`/`Practice.Sandhi`/`Practice.Policy`
  normalization used by the app. Results include assessable/status/reason,
  model version/engine route, credits, latency, scores, per-syllable
  expected/heard/decision, policy outcomes/copy/notes, sentence character/token
  alignment, and error details (no keys or audio are written to the report).

  Tags used for summary flags:

    * `"correct_audio"` - flags false alarms when policy outcome is wrong or
      unassessable
    * `"wrong_tone_control"` - reports whether deliberately wrong-tone audio is
      flagged (`wrong`/`unclear`)
    * `"expected_error"` / `"expected_unassessable"` - informational

  Options:

    * `--manifest` - required path to manifest JSON
    * `--out` - markdown report path (default `docs/PITCH_TRAINER_VALIDATION.md`)
    * `--json-out` - JSON results path (default
      `.claude/plans/pitch-trainer/validation-results.json`)
    * `--limit` - optional max entries
    * `--tag` - only entries with this tag (or matching kind)

  The task refuses to run in prod. Keys are read from `TONEPERFECT_API_KEY`
  (configured at runtime) or `runtime_opts[:adapter_opts]`; key values are never
  included in reports or logs.
  """

  use Mix.Task

  alias LanguageApp.Practice.{Assessment, Pinyin, Policy, Sandhi}
  alias LanguageApp.Practice.Assessment.TonePerfect

  @default_out "docs/PITCH_TRAINER_VALIDATION.md"
  @default_json_out ".claude/plans/pitch-trainer/validation-results.json"

  @impl Mix.Task
  def run(args) do
    if Mix.env() == :prod do
      Mix.raise(
        "mix practice.validate is a dev/ops validation task and does not run in production"
      )
    end

    Mix.Task.run("app.start")
    run(args, [])
  end

  @doc false
  def run(args, runtime_opts) when is_list(args) and is_list(runtime_opts) do
    config = parse_args(args)
    manifest = load_manifest!(config.manifest)
    entries = filter_entries(manifest, config)

    if entries == [] do
      Mix.raise("No manifest entries selected from #{config.manifest}")
    end

    adapter_opts = Keyword.get(runtime_opts, :adapter_opts, [])
    assess_fun = Keyword.get(runtime_opts, :assess_fun, &TonePerfect.assess/3)
    api_key = resolve_api_key(adapter_opts)

    key_kind =
      cond do
        is_binary(api_key) and String.starts_with?(api_key, "tp_live_") -> "live"
        is_binary(api_key) and String.starts_with?(api_key, "tp_test_") -> "test"
        is_binary(api_key) -> "configured"
        true -> "missing"
      end

    if key_kind == "missing" and runtime_opts[:assess_fun] == nil do
      Mix.raise("TONEPERFECT_API_KEY is missing; set a live key in .env or environment")
    end

    results =
      entries
      |> Enum.with_index()
      |> Enum.map(fn {entry, index} ->
        Mix.shell().info(
          "validating #{index + 1}/#{length(entries)}: #{entry_id(entry, index)} (#{entry["kind"] || "sentence"})"
        )

        validate_entry(entry, index, assess_fun, adapter_opts, api_key)
      end)

    report = build_report(results, config, key_kind)
    json = Jason.encode!(report.json, pretty: true)

    write_file!(config.out, report.markdown)
    write_file!(config.json_out, json)
    print_summary(report.json.summary, config)
    :ok
  end

  defp parse_args(args) do
    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [
          manifest: :string,
          out: :string,
          json_out: :string,
          limit: :integer,
          tag: :string
        ]
      )

    if invalid != [] do
      Mix.raise("Invalid arguments: #{inspect(invalid)}")
    end

    manifest = opts[:manifest] || Mix.raise("--manifest is required")

    %{
      manifest: manifest,
      out: opts[:out] || @default_out,
      json_out: opts[:json_out] || @default_json_out,
      limit: opts[:limit],
      tag: opts[:tag]
    }
  end

  defp load_manifest!(path) do
    unless File.exists?(path) do
      Mix.raise("Manifest not found: #{path}")
    end

    case File.read!(path) |> Jason.decode() do
      {:ok, %{"entries" => entries}} when is_list(entries) ->
        %{"entries" => entries}

      {:ok, entries} when is_list(entries) ->
        %{"entries" => entries}

      _ ->
        Mix.raise("Manifest must be a JSON list of entries or {\"entries\": [...]} ")
    end
  end

  defp filter_entries(manifest, config) do
    entries = manifest["entries"] |> Enum.filter(&is_map/1)

    entries =
      if is_binary(config.tag) and config.tag != "" do
        Enum.filter(entries, fn entry ->
          tags = Map.get(entry, "tags", [])
          config.tag in tags or Map.get(entry, "kind") == config.tag
        end)
      else
        entries
      end

    if is_integer(config.limit) and config.limit > 0 do
      Enum.take(entries, config.limit)
    else
      entries
    end
  end

  defp validate_entry(entry, index, assess_fun, adapter_opts, api_key) do
    id = entry_id(entry, index)
    kind = entry["kind"] || "sentence"
    text = entry["text"] || ""
    pinyin = entry["pinyin"]
    task = entry["task"] || if(kind == "word", do: "isolated_word", else: "connected_speech")
    audio_path = entry["audio_path"]

    base = %{
      id: id,
      kind: kind,
      text: text,
      pinyin: pinyin,
      task: task,
      tags: List.wrap(entry["tags"]),
      audio_path: display_path(audio_path),
      content_type: entry["content_type"] || content_type_for(audio_path),
      filename: entry["filename"] || (is_binary(audio_path) && Path.basename(audio_path)),
      tokens: List.wrap(entry["tokens"]),
      optional_neutral: List.wrap(entry["optional_neutral"])
    }

    cond do
      not is_binary(audio_path) or audio_path == "" or not File.exists?(audio_path) ->
        Map.merge(base, %{
          ok: false,
          latency_ms: nil,
          credits: 0,
          error: %{reason: "missing_audio_file", path: inspect(audio_path)},
          policy: nil,
          result: nil,
          alignment: nil,
          flags: %{}
        })

      true ->
        audio = File.read!(audio_path)
        started = System.monotonic_time(:millisecond)

        result =
          call_assess(
            assess_fun,
            audio,
            text,
            build_request_opts(entry, base, adapter_opts, api_key)
          )

        elapsed = System.monotonic_time(:millisecond) - started
        build_entry_result(base, result, elapsed)
    end
  end

  defp call_assess(assess_fun, audio, text, opts) do
    try do
      assess_fun.(audio, text, opts)
    rescue
      exception -> {:error, {:exception, Exception.message(exception)}}
    catch
      kind, reason -> {:error, {:caught, kind, inspect(reason, limit: 5)}}
    end
  end

  defp build_request_opts(entry, base, adapter_opts, api_key) do
    opts =
      [
        idempotency_key: Ecto.UUID.generate(),
        task: base.task,
        filename: base.filename || "recording",
        content_type: base.content_type
      ]
      |> maybe_put_pinyin(entry, base)
      |> maybe_put_test_outcome(entry)
      |> Keyword.merge(adapter_opts)
      |> Keyword.put_new(:api_key, api_key)

    opts
  end

  defp maybe_put_pinyin(opts, entry, base) do
    send_pinyin = Map.get(entry, "send_pinyin")

    value =
      cond do
        is_binary(send_pinyin) and String.trim(send_pinyin) != "" ->
          String.trim(send_pinyin)

        send_pinyin == true ->
          numeric_or_raw_pinyin(base.pinyin)

        send_pinyin == false ->
          nil

        base.kind == "word" ->
          numeric_or_raw_pinyin(base.pinyin)
          |> then(fn
            value when is_binary(value) ->
              if pinyin_matches_hanzi?(value, base.text), do: value, else: nil

            other ->
              other
          end)

        true ->
          nil
      end

    if is_binary(value) and value != "" do
      Keyword.put(opts, :pinyin, value)
    else
      opts
    end
  end

  defp maybe_put_test_outcome(opts, entry) do
    case Map.get(entry, "test_outcome") do
      value when is_binary(value) and value != "" -> Keyword.put(opts, :test_outcome, value)
      _ -> opts
    end
  end

  defp numeric_or_raw_pinyin(pinyin) when is_binary(pinyin) and pinyin != "" do
    case Pinyin.to_numeric(pinyin) do
      {:ok, numeric} -> numeric
      _ -> pinyin
    end
  end

  defp numeric_or_raw_pinyin(_), do: nil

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

  defp build_entry_result(base, result, elapsed_ms) do
    case result do
      {:ok, normalized} ->
        surface = surface_for_result(normalized, base)

        policy =
          try do
            Policy.evaluate(normalized, surface)
          rescue
            exception ->
              %{syllables: [], notes: [], summary: %{}, error: Exception.message(exception)}
          end

        alignment = alignment_for(base, policy, normalized)
        outcome_list = Enum.map(policy.syllables, &Atom.to_string(&1.outcome))

        flags = %{
          correct_audio_false_alarm?:
            "correct_audio" in base.tags and
              (normalized[:assessable?] == false or "wrong" in outcome_list),
          wrong_tone_control_flagged?:
            "wrong_tone_control" in base.tags and
              Enum.any?(outcome_list, &(&1 in ["wrong", "unclear"])),
          wrong_tone_control_marked_wrong?:
            "wrong_tone_control" in base.tags and "wrong" in outcome_list,
          expected_error?:
            "expected_error" in base.tags and
              (normalized[:assessable?] == false or normalized[:reason] not in [nil, ""]),
          expected_unassessable?:
            "expected_unassessable" in base.tags and normalized[:assessable?] == false
        }

        Map.merge(base, %{
          ok: true,
          latency_ms: elapsed_ms,
          credits: normalized[:credits] || 0,
          error: nil,
          result: normalize_result_for_report(normalized),
          policy: normalize_policy_for_report(policy, outcome_list),
          alignment: alignment,
          flags: flags
        })

      {:error, error} ->
        Map.merge(base, %{
          ok: false,
          latency_ms: elapsed_ms,
          credits: 0,
          error: normalize_error_for_report(error),
          result: nil,
          policy: nil,
          alignment: nil,
          flags: %{}
        })

      other ->
        Map.merge(base, %{
          ok: false,
          latency_ms: elapsed_ms,
          credits: 0,
          error: %{reason: "unexpected_adapter_return", detail: inspect(other, limit: 5)},
          result: nil,
          policy: nil,
          alignment: nil,
          flags: %{}
        })
    end
  end

  defp surface_for_result(normalized, base) do
    syllables = normalized[:syllables] || []
    content_entries = content_citation_entries(base)

    if syllables != [] do
      {hanzi, tones} =
        if length(content_entries) == length(syllables) do
          {Enum.map(content_entries, & &1.hanzi), Enum.map(content_entries, & &1.citation_tone)}
        else
          {Enum.map(syllables, &(&1[:hanzi] || "")), Enum.map(syllables, &citation_tone(&1))}
        end

      opts =
        [optional_neutral: List.wrap(base[:optional_neutral])] ++
          phrase_segments_option(base, hanzi)

      Sandhi.surface(hanzi, tones, opts).syllables
    else
      content_surface(base)
    end
  rescue
    _ -> []
  end

  defp content_surface(base) do
    case content_citation_entries(base) do
      [] ->
        []

      entries ->
        hanzi = Enum.map(entries, & &1.hanzi)
        tones = Enum.map(entries, & &1.citation_tone)

        Sandhi.surface(hanzi, tones, phrase_segments_option(base, hanzi)).syllables
    end
  end

  defp content_citation_entries(base) do
    cond do
      base.kind == "sentence" and base[:tokens] != [] ->
        case Pinyin.citation_tones_from_tokens(base.tokens) do
          {:ok, entries} -> entries
          _ -> pinyin_entries(base)
        end

      true ->
        pinyin_entries(base)
    end
  rescue
    _ -> []
  end

  defp pinyin_entries(base) do
    case Pinyin.syllables_from_text_and_pinyin(base.text, base.pinyin || "") do
      {:ok, entries} -> entries
      _ -> []
    end
  end

  defp phrase_segments_option(base, hanzi) do
    if base.kind == "sentence" do
      segments = Sandhi.phrase_segments(base.text)

      if segments != [] and
           length(hanzi) ==
             length(
               Enum.flat_map(segments, fn {start_index, end_index} ->
                 Enum.to_list(start_index..(end_index - 1))
               end)
             ) do
        [segments: segments]
      else
        []
      end
    else
      []
    end
  end

  defp citation_tone(syllable) do
    tone = syllable[:tone] || %{}
    expected = tone[:expected] || tone["expected"]
    expected || Pinyin.tone_of(syllable[:pinyin] || "") || 5
  end

  defp alignment_for(base, policy, normalized) do
    result_syllables = normalized[:syllables] || []
    hanzi = hanzi_graphemes(base.text)
    count_aligned? = length(hanzi) == length(result_syllables)

    token_alignment =
      if base.kind == "sentence" and base.tokens != [] do
        case LanguageApp.Practice.sentence_character_map(
               %{zh_text: base.text, tokens: base.tokens},
               %{syllables: policy.syllables || []}
             ) do
          {:ok, characters} ->
            token_mapped =
              Enum.count(characters, fn
                %{token_surface: surface} when is_binary(surface) and surface != "" -> true
                _ -> false
              end)

            %{
              ok?: true,
              mapped_characters: length(characters),
              token_mapped: token_mapped,
              tokens_by_position: characters |> Enum.map(& &1.token_position) |> Enum.uniq()
            }

          {:error, reason} ->
            %{ok?: false, error: inspect(reason)}
        end
      else
        %{ok?: nil, token_mapped: nil}
      end

    %{
      expected_hanzi: length(hanzi),
      result_syllables: length(result_syllables),
      count_aligned?: count_aligned?,
      token_alignment: token_alignment
    }
  end

  defp hanzi_graphemes(text) do
    text
    |> String.graphemes()
    |> Enum.filter(&Regex.match?(~r/^\p{Han}$/u, &1))
  end

  defp normalize_result_for_report(normalized) do
    %{
      provider: normalized[:provider],
      request_id: normalized[:request_id],
      model_version: normalized[:model_version],
      engine_route: normalized[:engine_route],
      assessable?: normalized[:assessable?],
      reason: normalized[:reason],
      warnings: normalized[:warnings],
      duration_ms: normalized[:duration_ms],
      credits: normalized[:credits],
      test?: normalized[:test?],
      scores: normalized[:scores],
      syllables:
        Enum.map(normalized[:syllables] || [], fn syllable ->
          tone = syllable[:tone] || %{}

          %{
            index: syllable[:index],
            hanzi: syllable[:hanzi],
            pinyin: syllable[:pinyin],
            start_ms: syllable[:start_ms],
            end_ms: syllable[:end_ms],
            tone: %{
              expected: tone[:expected],
              heard: tone[:heard],
              score: tone[:score],
              decision: tone[:decision],
              confidence: tone[:confidence],
              alternatives: tone[:alternatives] || []
            }
          }
        end)
    }
  end

  defp normalize_policy_for_report(policy, outcome_list) do
    %{
      outcomes: outcome_list,
      notes: policy.notes || [],
      counts: (policy.summary || %{})[:outcome_counts] || %{},
      worst_dimension: (policy.summary || %{})[:worst_dimension],
      worst_tip: (policy.summary || %{})[:worst_tip],
      summary: policy.summary,
      syllables:
        Enum.map(policy.syllables || [], fn syllable ->
          %{
            index: syllable.index,
            hanzi: syllable.hanzi,
            pinyin: syllable.pinyin,
            citation_tone: syllable.citation_tone,
            surface_tone: syllable.surface_tone,
            heard_tone: syllable.heard_tone,
            accept_set: syllable.accept_set,
            rule_fired: syllable.rule_fired,
            outcome: Atom.to_string(syllable.outcome),
            policy_outcome: syllable.policy_outcome,
            color_class: syllable.color_class,
            tone_decision: syllable.tone_decision,
            label: syllable.label,
            copy: syllable.copy,
            style_note: syllable.style_note,
            coach_hint: syllable.coach_hint
          }
        end)
    }
  end

  defp normalize_error_for_report({:toneperfect, reason, details}) do
    %{
      reason: inspect(reason),
      status: details[:status],
      code: details[:code]
    }
  end

  defp normalize_error_for_report({:toneperfect, reason}), do: %{reason: inspect(reason)}
  defp normalize_error_for_report(reason), do: %{reason: inspect(reason, limit: 5)}

  defp entry_id(entry, index) do
    value = entry["id"]
    if is_binary(value) and value != "", do: value, else: "entry-#{index + 1}"
  end

  defp display_path(path) when is_binary(path) do
    cwd = File.cwd!()
    expanded = Path.expand(path)

    if String.starts_with?(expanded, cwd <> "/") do
      Path.relative_to(expanded, cwd)
    else
      path
    end
  end

  defp display_path(_), do: nil

  defp content_type_for(path) when is_binary(path) do
    case Path.extname(path) |> String.downcase() do
      ".wav" -> "audio/wav"
      ".mp3" -> "audio/mpeg"
      ".ogg" -> "audio/ogg"
      ".webm" -> "audio/webm"
      ".m4a" -> "audio/m4a"
      ".mp4" -> "audio/mp4"
      _ -> "application/octet-stream"
    end
  end

  defp content_type_for(_), do: "audio/webm"

  ## Report building

  defp build_report(results, config, key_kind) do
    latencies =
      results
      |> Enum.filter(&(&1.ok and is_integer(&1.latency_ms)))
      |> Enum.map(& &1.latency_ms)
      |> Enum.sort()

    credits = results |> Enum.map(&(&1.credits || 0)) |> Enum.sum()
    ok_count = Enum.count(results, & &1.ok)
    error_count = length(results) - ok_count
    unassessable = Enum.count(results, &(&1.ok and &1.result[:assessable?] == false))
    correct_entries = Enum.filter(results, &("correct_audio" in &1.tags))
    false_alarms = Enum.count(correct_entries, &(&1.flags[:correct_audio_false_alarm?] == true))
    wrong_controls = Enum.filter(results, &("wrong_tone_control" in &1.tags))
    caught = Enum.count(wrong_controls, &(&1.flags[:wrong_tone_control_flagged?] == true))

    marked_wrong =
      Enum.count(wrong_controls, &(&1.flags[:wrong_tone_control_marked_wrong?] == true))

    model_versions =
      results
      |> Enum.filter(& &1.ok)
      |> Enum.map(& &1.result[:model_version])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    engine_routes =
      results
      |> Enum.filter(& &1.ok)
      |> Enum.map(& &1.result[:engine_route])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    summary = %{
      generated_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      manifest: config.manifest,
      key_kind: key_kind,
      entries: length(results),
      ok: ok_count,
      errors: error_count,
      unassessable: unassessable,
      credits: credits,
      latency_ms: %{
        p50: percentile(latencies, 0.50),
        p95: percentile(latencies, 0.95),
        min: List.first(latencies),
        max: List.last(latencies)
      },
      correct_audio: %{count: length(correct_entries), false_alarms: false_alarms},
      wrong_tone_controls: %{
        count: length(wrong_controls),
        flagged_wrong_or_unclear: caught,
        marked_wrong: marked_wrong
      },
      model_versions: model_versions,
      engine_routes: engine_routes
    }

    json = %{summary: summary, entries: results}
    markdown = render_markdown(summary, results)
    %{json: json, markdown: markdown}
  end

  defp render_markdown(summary, results) do
    header = """
    # Pitch Trainer — Live TonePerfect Validation Report

    Generated: #{summary.generated_at}  
    Manifest: `#{summary.manifest}`  
    Key type: **#{summary.key_kind}** (key value is never recorded)  
    Entries: #{summary.entries} (ok: #{summary.ok}, errors: #{summary.errors}, unassessable: #{summary.unassessable})  
    Credits used (vendor-reported): **#{summary.credits}**  
    Wall latency ms: p50 **#{format_num(summary.latency_ms.p50)}**, p95 **#{format_num(summary.latency_ms.p95)}** (min #{format_num(summary.latency_ms.min)}, max #{format_num(summary.latency_ms.max)})  
    Correct-audio entries: #{summary.correct_audio.count}; false alarms: **#{summary.correct_audio.false_alarms}**  
    Wrong-tone controls: #{summary.wrong_tone_controls.count}; flagged wrong/unclear: **#{summary.wrong_tone_controls.flagged_wrong_or_unclear}** (marked wrong: #{summary.wrong_tone_controls.marked_wrong})  
    Model versions observed: #{inspect(summary.model_versions)}  
    Engine routes observed: #{inspect(summary.engine_routes)}  

    > This report was generated by `mix practice.validate`. Audio files are referenced by local path only; no audio or API keys are stored in this report. Test-key responses are fixed fixtures and are not real scoring evidence.
    """

    overview =
      results
      |> Enum.map(fn r ->
        result = r.result || %{}
        scores = result[:scores] || %{}

        {assessable, reason, overall, tone, fluency, outcomes, credits, latency} =
          {result[:assessable?], result[:reason], scores[:overall], scores[:tone],
           scores[:fluency], (r.policy && r.policy[:outcomes]) || [], r.credits, r.latency_ms}

        "| #{esc(r.id)} | #{esc(r.kind)} | #{esc(r.task)} | #{esc(r.text)} | #{assessable} | #{esc(reason)} | #{fmt(overall)} | #{fmt(tone)} | #{fmt(fluency)} | #{esc(Enum.join(outcomes, ","))} | #{credits} | #{latency} |"
      end)
      |> Enum.join("\n")

    overview_section = """
    ## Entries overview

    | id | kind | task | text | assessable | reason | overall | tone | fluency | policy outcomes | credits | latency_ms |
    |---|---|---|---|---|---|---|---|---|---|---|---|
    #{overview}
    """

    details =
      results
      |> Enum.map(&render_entry_detail/1)
      |> Enum.join("\n")

    header <> "\n" <> overview_section <> "\n## Entry details\n\n" <> details
  end

  defp render_entry_detail(r) do
    result = r.result
    policy = r.policy

    base = """
    ### #{r.id} — #{r.kind} / #{r.task}

    - text: `#{esc(r.text)}` #{if r.pinyin, do: "(pinyin: `#{esc(r.pinyin)}`)", else: ""}
    - tags: #{inspect(r.tags)}
    - audio: `#{esc(r.audio_path)}` (#{r.content_type})
    - ok: #{r.ok}, latency_ms: #{inspect(r.latency_ms)}, credits: #{r.credits}
    """

    base =
      if r.error do
        base <> "- error: #{inspect(r.error)}\n"
      else
        base <>
          """
          - assessable: #{inspect(result[:assessable?])}, reason: #{inspect(result[:reason])}, model_version: #{inspect(result[:model_version])}, engine_route: #{inspect(result[:engine_route])}
          - request_id: #{inspect(result[:request_id])}, duration_ms: #{inspect(result[:duration_ms])}, test?: #{inspect(result[:test?])}
          - warnings: #{inspect(result[:warnings])}
          - scores: #{inspect(result[:scores])}
          """
      end

    result_syllables =
      (result && result[:syllables]) ||
        []

    syllables_section =
      if result_syllables == [] do
        "        - result syllables: none\n"
      else
        rows =
          result_syllables
          |> Enum.map(fn s ->
            t = s.tone

            "| #{s.index} | #{esc(s.hanzi)} | #{esc(s.pinyin)} | #{inspect(t.expected)} | #{inspect(t.heard)} | #{fmt(t.score)} | #{esc(t.decision)} | #{inspect(s.start_ms)}–#{inspect(s.end_ms)} |"
          end)
          |> Enum.join("\n")

        """
        - result syllables:

        | idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
        |---|---|---|---|---|---|---|---|
        #{rows}
        """
      end

    policy_section =
      if policy do
        rows =
          (policy[:syllables] || [])
          |> Enum.map(fn s ->
            "| #{s.index} | #{esc(s.hanzi)} | #{s.citation_tone}→#{s.surface_tone} | #{inspect(s.heard_tone)} | #{esc(s.outcome)} | #{esc(s.rule_fired)} | #{esc(s.label)} | #{esc(s.copy)} |"
          end)
          |> Enum.join("\n")

        notes =
          if (policy[:notes] || []) != [] do
            "        - policy notes: #{inspect(policy[:notes])}\n"
          else
            ""
          end

        """
        - policy outcomes: `#{Enum.join(policy[:outcomes] || [], ", ")}`; counts: #{inspect(policy[:counts])}

        | idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
        |---|---|---|---|---|---|---|---|
        #{rows}
        #{notes}
        """
      else
        ""
      end

    alignment_section =
      if r.alignment do
        "        - alignment: #{inspect(r.alignment)}\n"
      else
        ""
      end

    flags_section =
      if map_size(r.flags || %{}) > 0 do
        "        - flags: #{inspect(r.flags)}\n"
      else
        ""
      end

    "\n" <> base <> syllables_section <> policy_section <> alignment_section <> flags_section
  end

  defp print_summary(summary, config) do
    Mix.shell().info(
      "validation entries=#{summary.entries} ok=#{summary.ok} errors=#{summary.errors} unassessable=#{summary.unassessable}"
    )

    Mix.shell().info(
      "credits=#{summary.credits} latency_p50=#{format_num(summary.latency_ms.p50)}ms latency_p95=#{format_num(summary.latency_ms.p95)}ms"
    )

    Mix.shell().info(
      "correct_audio_false_alarms=#{summary.correct_audio.false_alarms}/#{summary.correct_audio.count} wrong_tone_controls_flagged=#{summary.wrong_tone_controls.flagged_wrong_or_unclear}/#{summary.wrong_tone_controls.count}"
    )

    Mix.shell().info("report: #{config.out} / json: #{config.json_out}")
  end

  defp resolve_api_key(adapter_opts) do
    cond do
      Keyword.has_key?(adapter_opts, :api_key) -> blank_to_nil(adapter_opts[:api_key])
      true -> Assessment.config()[:api_key] || System.get_env("TONEPERFECT_API_KEY")
    end
    |> case do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end

      _ ->
        nil
    end
  end

  defp blank_to_nil(value) when is_binary(value), do: value
  defp blank_to_nil(_), do: nil

  defp percentile([], _p), do: nil

  defp percentile(values, p) do
    sorted = Enum.sort(values)
    index = max(0, min(length(sorted) - 1, ceil(length(sorted) * p) - 1))
    Enum.at(sorted, index)
  end

  defp fmt(nil), do: "—"
  defp fmt(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 1)
  defp fmt(value), do: to_string(value)

  defp format_num(nil), do: "—"
  defp format_num(value), do: value |> to_string()

  defp esc(value) when is_binary(value) do
    value
    |> String.replace("|", "\\|")
    |> String.replace("\n", " ")
  end

  defp esc(nil), do: ""
  defp esc(other), do: other |> to_string() |> esc()

  defp write_file!(path, content) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end
end
