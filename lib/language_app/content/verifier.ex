defmodule LanguageApp.Content.Verifier do
  @moduledoc """
  Runs the independent AI verifier pass and normalizes its response.

  `verify/3` calls `LanguageApp.Content.DeepSeek.verify_story/3` (a separate
  provider call — by default on `deepseek-v4-pro` with an independent reviewer
  prompt) and returns:

      {:ok, %{
        passed: boolean(),
        reported_passed: boolean(),
        score: number(),
        issues: [%{category: String.t(), severity: String.t(), sentence: String.t(), description: String.t()}],
        blocking_issues: [issue()],
        summary: String.t()
      }}

  Safety override: the verifier's `passed` flag is honoured only when the
  response matches the expected JSON shape, `score >= min_score` (default 70)
  and there are no `major`/`critical` issues. Invalid verifier JSON returns
  `{:error, {:invalid_verifier_response, raw}}` so the pipeline retries.
  """

  alias LanguageApp.Content.DeepSeek

  @default_min_score 70
  @allowed_severities ~w(minor major critical)
  @allowed_categories ~w(grammar naturalness pinyin reading translation level schema gender safety style other)
  @default_severity "major"
  @soft_level_score_floor 50

  @type issue :: %{
          category: String.t(),
          severity: String.t(),
          sentence: String.t(),
          description: String.t()
        }

  @doc """
  Verifies `story` (map with string keys) against `level` (1..9).

  Options are forwarded to `DeepSeek.verify_story/3`; additionally:

    * `:stats` - deterministic validator stats included in the prompt
    * `:target_words` - optional target vocabulary
    * `:required_words` - optional required vocabulary (coverage-targeted generation)
    * `:verifier_min_score` - minimum passing score (default 70)
  """
  @spec verify(map(), 1..9, keyword()) :: {:ok, map()} | {:error, term()}
  def verify(story, level, opts \\ []) when is_map(story) and level in 1..9 do
    prompt_opts =
      Keyword.take(opts, [
        :language,
        :stats,
        :target_words,
        :target_word_mode,
        :soft_level,
        :required_words,
        :chapter_count,
        :min_sentences_per_chapter,
        :max_sentences_per_chapter,
        :min_tokens_total,
        :max_tokens_total,
        :authored
      ])

    call_opts = Keyword.drop(opts, [:verifier_min_score])

    case DeepSeek.verify_story(story, level, call_opts ++ prompt_opts) do
      {:ok, raw} when is_map(raw) -> normalize(raw, opts)
      {:ok, other} -> {:error, {:invalid_verifier_response, other}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Normalizes a raw verifier response map. Returns `{:ok, normalized}` or
  `{:error, {:invalid_verifier_response, raw}}`.
  """
  @spec normalize(map(), keyword()) :: {:ok, map()} | {:error, term()}
  def normalize(raw, opts \\ []) when is_map(raw) do
    passed = fetch(raw, "passed")
    score = fetch(raw, "score")
    raw_issues = fetch(raw, "issues")

    cond do
      not is_boolean(passed) ->
        {:error, {:invalid_verifier_response, raw}}

      not (is_number(score) and score >= 0 and score <= 100) ->
        {:error, {:invalid_verifier_response, raw}}

      not (is_nil(raw_issues) or is_list(raw_issues)) ->
        {:error, {:invalid_verifier_response, raw}}

      true ->
        issues =
          raw_issues
          |> List.wrap()
          |> Enum.map(&normalize_issue/1)
          |> Enum.reject(&is_nil/1)

        min_score = Keyword.get(opts, :verifier_min_score, @default_min_score)

        soft_level? =
          Keyword.get(opts, :soft_level, false) or
            Keyword.get(opts, :target_word_mode) == :primary

        blocking_before_soft =
          Enum.filter(issues, &(&1.severity in ["major", "critical"]))

        blocking =
          if soft_level? do
            Enum.reject(blocking_before_soft, &(&1.category == "level"))
          else
            blocking_before_soft
          end

        level_issues? = Enum.any?(issues, &(&1.category == "level"))

        other_blocking? =
          Enum.any?(
            blocking_before_soft,
            &(&1.category != "level")
          )

        level_only_override =
          soft_level? and level_issues? and not other_blocking?

        final_passed =
          (passed or level_only_override) and
            (score >= min_score or
               (level_only_override and score >= @soft_level_score_floor)) and
            blocking == []

        summary =
          case fetch(raw, "summary") do
            summary when is_binary(summary) -> summary
            _ -> ""
          end

        {:ok,
         %{
           passed: final_passed,
           reported_passed: passed,
           score: score,
           issues: issues,
           blocking_issues: blocking,
           summary: summary
         }}
    end
  end

  @doc """
  Formats a normalized verification result into a compact notes string for
  `stories.verification_notes`.
  """
  @spec notes(map()) :: String.t()
  def notes(%{passed: passed, score: score, summary: summary, issues: issues}) do
    status = if passed, do: "AI verifier passed", else: "AI verifier failed"

    issue_text =
      case issues do
        [] ->
          "No issues reported."

        _ ->
          "Issues: " <>
            Enum.map_join(Enum.take(issues, 8), "; ", fn issue ->
              "#{issue.severity}/#{issue.category}: #{issue.description}"
            end) <>
            if(length(issues) > 8, do: "; …", else: "")
      end

    [status, "(score #{score}).", String.trim(summary), issue_text]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
    |> String.slice(0, 2000)
  end

  @doc "Converts the normalized verification into plain JSON-friendly map."
  @spec to_map(map()) :: map()
  def to_map(verification) when is_map(verification) do
    %{
      "passed" => verification.passed,
      "reported_passed" => verification.reported_passed,
      "score" => verification.score,
      "summary" => verification.summary,
      "issues" => Enum.map(verification.issues, &Map.new/1)
    }
  end

  ## Internal

  defp normalize_issue(issue) when is_map(issue) do
    description =
      case fetch(issue, "description") do
        value when is_binary(value) and value != "" -> value
        _ -> nil
      end

    if is_nil(description) do
      nil
    else
      severity =
        case fetch(issue, "severity") do
          value when value in @allowed_severities -> value
          _ -> @default_severity
        end

      category =
        case fetch(issue, "category") do
          value when value in @allowed_categories -> value
          _ -> "other"
        end

      sentence =
        case fetch(issue, "sentence") do
          value when is_binary(value) -> value
          _ -> ""
        end

      %{
        category: category,
        severity: severity,
        sentence: sentence,
        description: description
      }
    end
  end

  defp normalize_issue(other) when is_binary(other) do
    %{category: "other", severity: @default_severity, sentence: "", description: other}
  end

  defp normalize_issue(_), do: nil

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp safe_atom("passed"), do: :passed
  defp safe_atom("score"), do: :score
  defp safe_atom("issues"), do: :issues
  defp safe_atom("summary"), do: :summary
  defp safe_atom("category"), do: :category
  defp safe_atom("severity"), do: :severity
  defp safe_atom("sentence"), do: :sentence
  defp safe_atom("description"), do: :description
  defp safe_atom(_), do: nil
end
