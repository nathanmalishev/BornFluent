defmodule LanguageApp.Practice.Assessment.Fake do
  @moduledoc """
  Deterministic in-memory assessment adapter for tests and UI development
  (never calls TonePerfect).

  When no scripted responses are configured (or no Agent is running), `assess/3`
  returns a realistic fixture based on the reference text:

    * text `"你好"` → `fixture(:nihao)` (T3+T3 accepted: 你 expected 3, heard 2,
      score 93, `no_correction`)
    * text `"不是"` → `fixture(:bushi)` (不 before T4 accepted: expected 4,
      heard 2, `no_correction`)
    * text `"你好，世界！"` or `"你好世界。"` → `fixture(:sentence_nihao)` (four
      Hanzi sentence fixture with fluency score)
    * any other text → a deterministic generic result with one syllable per Han
      character (`no_correction`, score 80)

  Additional fixtures (see `fixtures/0`/`fixture/1`):

    * `:uncertain` - decision band 65–79 (`uncertain`)
    * `:review` - decision band 0–64 (`review`)
    * `:unassessable` - `assessable?: false`, reason `"no_speech"`, nil scores

  Scripted responses via `set/1`:

      start_supervised!(LanguageApp.Practice.Assessment.Fake)
      Fake.set(assess: [Fake.fixture(:bushi), Fake.error_fixture(:rate_limit)])

  `:assess` may be a list consumed in order, a 3-arity function
  `fn audio, text, opts -> result end`, a 2-arity function
  `fn text, opts -> result end`, or a single result/error. Calls are recorded
  and available via `calls/0`. `reset/0` clears scripts and calls.
  """

  @behaviour LanguageApp.Practice.Assessment

  @score_keys [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity]

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    Agent.start_link(fn -> %{assess: nil, calls: []} end, name: name)
  end

  @doc "Child spec for `start_supervised!(LanguageApp.Practice.Assessment.Fake)`."
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]}
    }
  end

  @doc "Configures scripted responses and clears recorded calls."
  def set(config) when is_list(config) or is_map(config) do
    ensure_started!()
    config = Map.new(config)

    Agent.update(__MODULE__, fn state ->
      %{state | assess: Map.get(config, :assess, state.assess), calls: []}
    end)
  end

  @doc "Resets scripted responses and recorded calls."
  def reset do
    if Process.whereis(__MODULE__) do
      Agent.update(__MODULE__, fn _ -> %{assess: nil, calls: []} end)
    end

    :ok
  end

  @doc "Recorded assess calls (oldest first)."
  def calls do
    if Process.whereis(__MODULE__) do
      Agent.get(__MODULE__, &Enum.reverse(&1.calls))
    else
      []
    end
  end

  @impl true
  def assess(audio, text, opts \\ []) when is_binary(audio) and is_binary(text) do
    if Process.whereis(__MODULE__) do
      Agent.get_and_update(__MODULE__, fn state ->
        {result, next_script} = resolve(state.assess, audio, text, opts)
        call = %{audio: audio, text: text, opts: opts}
        {result, %{state | assess: next_script, calls: [call | state.calls]}}
      end)
    else
      default_result(text, opts)
    end
  end

  @doc "Deterministic fixture result for `text` when no script is configured."
  @spec default_result(String.t(), keyword()) :: {:ok, map()}
  def default_result(text, _opts \\ []) when is_binary(text) do
    case String.trim(text) do
      "你好" -> {:ok, fixture(:nihao)}
      "不是" -> {:ok, fixture(:bushi)}
      "你好，世界！" -> {:ok, fixture(:sentence_nihao)}
      "你好世界。" -> {:ok, fixture(:sentence_nihao)}
      _ -> {:ok, generic_result(text)}
    end
  end

  @doc "All named fixtures."
  @spec fixtures() :: %{atom() => map()}
  def fixtures do
    %{
      nihao: nihao_fixture(),
      bushi: bushi_fixture(),
      sentence_nihao: sentence_nihao_fixture(),
      uncertain: uncertain_fixture(),
      review: review_fixture(),
      unassessable: unassessable_fixture()
    }
  end

  @doc "Returns a named fixture map, raising on unknown names."
  @spec fixture(atom()) :: map()
  def fixture(name) do
    case Map.fetch(fixtures(), name) do
      {:ok, fixture} -> fixture
      :error -> raise ArgumentError, "unknown assessment fixture: #{inspect(name)}"
    end
  end

  @doc "Returns a tagged error tuple fixture for scripted failures."
  @spec error_fixture(atom()) :: {:error, term()}
  def error_fixture(:insufficient_credits) do
    {:error,
     {:toneperfect, :insufficient_credits,
      %{status: 402, code: "insufficient_credits", message: "Insufficient credits"}}}
  end

  def error_fixture(:rate_limit) do
    {:error,
     {:toneperfect, :rate_limit,
      %{status: 429, code: "rate_limit", message: "Rate limit exceeded"}}}
  end

  def error_fixture(:engine_unavailable) do
    {:error,
     {:toneperfect, :engine_unavailable,
      %{status: 503, code: "engine_unavailable", message: "Engine unavailable"}}}
  end

  def error_fixture(:invalid_audio) do
    {:error,
     {:toneperfect, :invalid_audio,
      %{status: 422, code: "invalid_audio", message: "Invalid audio"}}}
  end

  def error_fixture(:not_configured) do
    {:error, {:toneperfect, :not_configured}}
  end

  def error_fixture(other) do
    raise ArgumentError, "unknown assessment error fixture: #{inspect(other)}"
  end

  ## Resolution

  defp resolve(nil, _audio, text, opts), do: {default_result(text, opts), nil}

  defp resolve(fun, audio, text, opts) when is_function(fun, 3) do
    {normalize_response(fun.(audio, text, opts)), fun}
  end

  defp resolve(fun, _audio, text, opts) when is_function(fun, 2) do
    {normalize_response(fun.(text, opts)), fun}
  end

  defp resolve([], _audio, _text, _opts), do: {{:error, :fake_exhausted}, []}

  defp resolve([head | tail], _audio, _text, _opts) do
    {normalize_response(head), tail}
  end

  defp resolve(other, _audio, _text, _opts), do: {normalize_response(other), other}

  defp normalize_response({:ok, %{} = map}), do: {:ok, normalize_result(map)}
  defp normalize_response({:error, reason}), do: {:error, reason}
  defp normalize_response(%{} = map), do: {:ok, normalize_result(map)}
  defp normalize_response(other), do: {:error, {:invalid_fake_response, other}}

  defp normalize_result(map) do
    defaults = defaults()
    scores = Map.merge(defaults.scores, Map.get(map, :scores) || %{})

    defaults
    |> Map.merge(map)
    |> Map.put(:scores, scores)
  end

  defp defaults do
    %{
      provider: "fake",
      request_id: "fake-request",
      model_version: "fake-v1",
      engine_route: "fake",
      assessable?: true,
      reason: nil,
      warnings: [],
      duration_ms: 0,
      credits: 0,
      latency_ms: 0,
      test?: true,
      scores: Map.new(@score_keys, &{&1, nil}),
      syllables: [],
      raw: %{}
    }
  end

  ## Fixtures

  defp nihao_fixture do
    syllables = [
      syllable(
        index: 0,
        hanzi: "你",
        pinyin: "ni3",
        start_ms: 200,
        end_ms: 480,
        score: 88,
        initial: component(expected: "n", heard: "n", score: 92, confidence: "high"),
        final: component(expected: "i", heard: "i", score: 90, confidence: "high"),
        tone: %{
          component(expected: 3, heard: 2, score: 93, confidence: "high")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 2, probability: 0.68},
              %{label: 3, probability: 0.27},
              %{label: 1, probability: 0.03},
              %{label: 4, probability: 0.02},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 1,
        hanzi: "好",
        pinyin: "hao3",
        start_ms: 500,
        end_ms: 780,
        score: 86,
        initial: component(expected: "h", heard: "h", score: 90, confidence: "high"),
        final: component(expected: "ao", heard: "ao", score: 88, confidence: "high"),
        tone: %{
          component(expected: 3, heard: 3, score: 90, confidence: "high")
          | alternatives: [
              %{label: 3, probability: 0.71},
              %{label: 2, probability: 0.19},
              %{label: 1, probability: 0.06},
              %{label: 4, probability: 0.04},
              %{label: 5, probability: 0.0}
            ]
        }
      )
    ]

    result("nihao", "fake-nihao", syllables,
      scores: %{
        overall: 86,
        pronunciation: 86,
        initial: 91,
        final: 89,
        tone: 88,
        fluency: 90,
        integrity: 96
      },
      duration_ms: 1000,
      credits: 1
    )
  end

  defp bushi_fixture do
    syllables = [
      syllable(
        index: 0,
        hanzi: "不",
        pinyin: "bu4",
        start_ms: 220,
        end_ms: 460,
        score: 88,
        initial: component(expected: "b", heard: "b", score: 89, confidence: "high"),
        final: component(expected: "u", heard: "u", score: 87, confidence: "high"),
        tone: %{
          component(expected: 4, heard: 2, score: 92, confidence: "high")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 2, probability: 0.71},
              %{label: 4, probability: 0.22},
              %{label: 1, probability: 0.04},
              %{label: 3, probability: 0.03},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 1,
        hanzi: "是",
        pinyin: "shi4",
        start_ms: 480,
        end_ms: 760,
        score: 86,
        initial: component(expected: "sh", heard: "sh", score: 88, confidence: "high"),
        final: component(expected: "i", heard: "i", score: 89, confidence: "high"),
        tone: %{
          component(expected: 4, heard: 4, score: 89, confidence: "high")
          | alternatives: [
              %{label: 4, probability: 0.76},
              %{label: 2, probability: 0.15},
              %{label: 1, probability: 0.05},
              %{label: 3, probability: 0.04},
              %{label: 5, probability: 0.0}
            ]
        }
      )
    ]

    result("bushi", "fake-bushi", syllables,
      scores: %{
        overall: 84,
        pronunciation: 84,
        initial: 89,
        final: 88,
        tone: 86,
        fluency: 88,
        integrity: 95
      },
      duration_ms: 980,
      credits: 1
    )
  end

  defp sentence_nihao_fixture do
    syllables = [
      syllable(
        index: 0,
        hanzi: "你",
        pinyin: "ni3",
        start_ms: 200,
        end_ms: 480,
        score: 88,
        initial: component(expected: "n", heard: "n", score: 92, confidence: "high"),
        final: component(expected: "i", heard: "i", score: 90, confidence: "high"),
        tone: %{
          component(expected: 3, heard: 2, score: 93, confidence: "high")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 2, probability: 0.68},
              %{label: 3, probability: 0.27},
              %{label: 1, probability: 0.03},
              %{label: 4, probability: 0.02},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 1,
        hanzi: "好",
        pinyin: "hao3",
        start_ms: 500,
        end_ms: 780,
        score: 86,
        initial: component(expected: "h", heard: "h", score: 90, confidence: "high"),
        final: component(expected: "ao", heard: "ao", score: 88, confidence: "high"),
        tone: %{
          component(expected: 3, heard: 3, score: 90, confidence: "high")
          | alternatives: [
              %{label: 3, probability: 0.71},
              %{label: 2, probability: 0.19},
              %{label: 1, probability: 0.06},
              %{label: 4, probability: 0.04},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 2,
        hanzi: "世",
        pinyin: "shi4",
        start_ms: 850,
        end_ms: 1050,
        score: 85,
        initial: component(expected: "sh", heard: "sh", score: 88, confidence: "high"),
        final: component(expected: "i", heard: "i", score: 86, confidence: "high"),
        tone: %{
          component(expected: 4, heard: 4, score: 87, confidence: "high")
          | alternatives: [
              %{label: 4, probability: 0.74},
              %{label: 2, probability: 0.16},
              %{label: 1, probability: 0.05},
              %{label: 3, probability: 0.05},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 3,
        hanzi: "界",
        pinyin: "jie4",
        start_ms: 1080,
        end_ms: 1300,
        score: 84,
        initial: component(expected: "j", heard: "j", score: 87, confidence: "high"),
        final: component(expected: "ie", heard: "ie", score: 85, confidence: "high"),
        tone: %{
          component(expected: 4, heard: 4, score: 86, confidence: "high")
          | alternatives: [
              %{label: 4, probability: 0.76},
              %{label: 2, probability: 0.14},
              %{label: 1, probability: 0.05},
              %{label: 3, probability: 0.05},
              %{label: 5, probability: 0.0}
            ]
        }
      )
    ]

    result("sentence_nihao", "fake-sentence-nihao", syllables,
      scores: %{
        overall: 84,
        pronunciation: 84,
        initial: 88,
        final: 86,
        tone: 86,
        fluency: 89,
        integrity: 96
      },
      duration_ms: 1500,
      credits: 1
    )
  end

  defp uncertain_fixture do
    syllables = [
      syllable(
        index: 0,
        hanzi: "你",
        pinyin: "ni3",
        start_ms: 200,
        end_ms: 480,
        score: 80,
        initial: component(expected: "n", heard: "n", score: 88, confidence: "medium"),
        final: component(expected: "i", heard: "i", score: 86, confidence: "medium"),
        tone: %{
          component(expected: 3, heard: 2, score: 79, confidence: "low", decision: "uncertain")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 2, probability: 0.46},
              %{label: 3, probability: 0.41},
              %{label: 1, probability: 0.08},
              %{label: 4, probability: 0.05},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 1,
        hanzi: "好",
        pinyin: "hao3",
        start_ms: 500,
        end_ms: 780,
        score: 74,
        initial: component(expected: "h", heard: "h", score: 84, confidence: "medium"),
        final: component(expected: "ao", heard: "ao", score: 82, confidence: "medium"),
        tone: %{
          component(expected: 3, heard: 1, score: 72, confidence: "low", decision: "uncertain")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 1, probability: 0.48},
              %{label: 3, probability: 0.36},
              %{label: 2, probability: 0.10},
              %{label: 4, probability: 0.06},
              %{label: 5, probability: 0.0}
            ]
        }
      )
    ]

    result("uncertain", "fake-uncertain", syllables,
      scores: %{
        overall: 74,
        pronunciation: 74,
        initial: 86,
        final: 84,
        tone: 72,
        fluency: 80,
        integrity: 92
      },
      duration_ms: 1000,
      credits: 1
    )
  end

  defp review_fixture do
    syllables = [
      syllable(
        index: 0,
        hanzi: "你",
        pinyin: "ni3",
        start_ms: 200,
        end_ms: 480,
        score: 62,
        initial: component(expected: "n", heard: "l", score: 58, decision: "review"),
        final: component(expected: "i", heard: "i", score: 76, decision: "uncertain"),
        tone: %{
          component(expected: 3, heard: 1, score: 48, decision: "review")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 1, probability: 0.55},
              %{label: 3, probability: 0.28},
              %{label: 2, probability: 0.10},
              %{label: 4, probability: 0.07},
              %{label: 5, probability: 0.0}
            ]
        }
      ),
      syllable(
        index: 1,
        hanzi: "好",
        pinyin: "hao3",
        start_ms: 500,
        end_ms: 780,
        score: 60,
        initial: component(expected: "h", heard: "h", score: 78, decision: "uncertain"),
        final: component(expected: "ao", heard: "ou", score: 55, decision: "review"),
        tone: %{
          component(expected: 3, heard: 4, score: 52, decision: "review")
          | agrees_with_prompt: false,
            alternatives: [
              %{label: 4, probability: 0.52},
              %{label: 3, probability: 0.29},
              %{label: 1, probability: 0.10},
              %{label: 2, probability: 0.09},
              %{label: 5, probability: 0.0}
            ]
        }
      )
    ]

    result("review", "fake-review", syllables,
      scores: %{
        overall: 61,
        pronunciation: 61,
        initial: 68,
        final: 65,
        tone: 50,
        fluency: 70,
        integrity: 90
      },
      duration_ms: 1000,
      credits: 1
    )
  end

  defp unassessable_fixture do
    nil_scores = Map.new(@score_keys, &{&1, nil})

    result("unassessable", "fake-unassessable", [], %{
      assessable?: false,
      reason: "no_speech",
      duration_ms: 300,
      credits: 0,
      scores: nil_scores
    })
  end

  defp generic_result(text) do
    syllables =
      text
      |> String.graphemes()
      |> Enum.filter(&Regex.match?(~r/^\p{Han}$/u, &1))
      |> Enum.with_index()
      |> Enum.map(fn {hanzi, idx} ->
        start_ms = 200 + idx * 250

        syllable(
          index: idx,
          hanzi: hanzi,
          pinyin: nil,
          start_ms: start_ms,
          end_ms: start_ms + 240,
          score: 80,
          initial: component(score: 80),
          final: component(score: 80),
          tone: component(score: 80)
        )
      end)

    duration_ms =
      case List.last(syllables) do
        %{end_ms: end_ms} -> end_ms
        _ -> 0
      end

    result(text, "fake-generic", syllables,
      raw: %{"fake" => true, "fixture" => "generic"},
      duration_ms: duration_ms,
      credits: 1
    )
  end

  defp result(name, request_id, syllables, overrides) do
    %{
      provider: "toneperfect",
      request_id: request_id,
      model_version: "fake-2026-01",
      engine_route: "primary",
      assessable?: true,
      reason: nil,
      warnings: [],
      duration_ms: 1000,
      credits: 1,
      latency_ms: 0,
      test?: true,
      scores: %{
        overall: 80,
        pronunciation: 80,
        initial: 80,
        final: 80,
        tone: 80,
        fluency: 80,
        integrity: 95
      },
      syllables: syllables,
      raw: %{"fake" => true, "fixture" => name},
      status: "ok"
    }
    |> Map.merge(Map.new(overrides))
    |> Map.put(:syllables, syllables)
    |> Map.put(:request_id, request_id)
  end

  defp syllable(attrs) do
    %{
      index: 0,
      hanzi: "",
      pinyin: nil,
      start_ms: nil,
      end_ms: nil,
      initial: component(),
      final: component(),
      tone: component(),
      score: nil,
      decision: "no_correction",
      omitted: false,
      omission_suspected: false,
      raw: %{"fake" => true}
    }
    |> Map.merge(Map.new(attrs))
  end

  defp component(attrs \\ []) do
    %{
      expected: nil,
      heard: nil,
      score: nil,
      decision: "no_correction",
      confidence: nil,
      alternatives: [],
      reason: nil,
      flagged: false,
      agrees_with_prompt: true,
      advice: nil
    }
    |> Map.merge(Map.new(attrs))
  end

  defp ensure_started! do
    if Process.whereis(__MODULE__) == nil do
      raise "LanguageApp.Practice.Assessment.Fake is not running; " <>
              "call start_supervised!(LanguageApp.Practice.Assessment.Fake)"
    end
  end
end
