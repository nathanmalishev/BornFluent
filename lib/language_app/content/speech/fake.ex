defmodule LanguageApp.Content.Speech.Fake do
  @moduledoc """
  Deterministic in-memory Speech adapter for tests (never calls Azure).

  When no scripted responses are configured (or no Agent is running), it
  returns a deterministic result for any text:

    * audio is `"FAKE_MP3:" <> text` (raw bytes; concatenation still works);
    * every Han character is a 100 ms boundary starting at 50 ms;
    * `audio_duration_ms` is `50 + 100 * han_count + 200` (minimum 500 ms).

  Scripted responses (optional) via `set/1`:

      start_supervised!(LanguageApp.Content.Speech.Fake)
      Speech.Fake.set(speech: [%{audio: "...", audio_duration_ms: 1000, words: [...]}, {:error, :boom}])

  `speech` may be a list consumed in order, a 2-arity function
  `fn text, opts -> result end`, or a single result/error. Calls are recorded
  and available via `calls/0`.
  """

  @behaviour LanguageApp.Content.Speech

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    Agent.start_link(fn -> %{speech: nil, calls: []} end, name: name)
  end

  @doc "Child spec for `start_supervised!(LanguageApp.Content.Speech.Fake)`."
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
      %{state | speech: Map.get(config, :speech, state.speech), calls: []}
    end)
  end

  @doc "Resets scripted responses and recorded calls."
  def reset do
    if Process.whereis(__MODULE__) do
      Agent.update(__MODULE__, fn _ -> %{speech: nil, calls: []} end)
    end

    :ok
  end

  @doc "Recorded synthesize calls (oldest first)."
  def calls do
    if Process.whereis(__MODULE__) do
      Agent.get(__MODULE__, &Enum.reverse(&1.calls))
    else
      []
    end
  end

  @impl true
  def synthesize(text, opts \\ []) when is_binary(text) do
    if Process.whereis(__MODULE__) do
      Agent.get_and_update(__MODULE__, fn state ->
        {result, next_handler} =
          case state.speech do
            fun when is_function(fun, 2) ->
              {normalize_response(fun.(text, opts)), state.speech}

            list when is_list(list) ->
              case list do
                [] ->
                  {{:error, :fake_exhausted}, list}

                [head | tail] ->
                  {normalize_response(head), tail}
              end

            nil ->
              {default_result(text), nil}

            other ->
              {normalize_response(other), other}
          end

        call = %{text: text, opts: opts}
        {result, %{state | speech: next_handler, calls: [call | state.calls]}}
      end)
    else
      default_result(text)
    end
  end

  @doc "Deterministic default result used when no script is configured."
  @spec default_result(String.t()) :: {:ok, map()}
  def default_result(text) when is_binary(text) do
    graphemes = String.graphemes(text)

    {han_count, words} =
      graphemes
      |> Enum.with_index()
      |> Enum.reduce({0, []}, fn {grapheme, idx}, {count, acc} ->
        if Regex.match?(~r/^\p{Han}$/u, grapheme) do
          start_ms = 50 + count * 100
          end_ms = start_ms + 100

          word = %{
            text: grapheme,
            char_start: idx,
            char_end: idx + 1,
            start_ms: start_ms,
            end_ms: end_ms
          }

          {count + 1, [word | acc]}
        else
          {count, acc}
        end
      end)

    duration_ms = max(500, 50 + han_count * 100 + 200)

    {:ok,
     %{
       audio: "FAKE_MP3:" <> text,
       audio_duration_ms: duration_ms,
       words: Enum.reverse(words),
       voice: "fake-voice",
       audio_format: "audio/mpeg",
       text: text
     }}
  end

  ## Internal

  defp normalize_response({:ok, %{} = map}), do: {:ok, normalize_result_map(map)}
  defp normalize_response({:error, reason}), do: {:error, reason}
  defp normalize_response(%{} = map), do: {:ok, normalize_result_map(map)}
  defp normalize_response(other), do: {:error, {:invalid_fake_response, other}}

  defp normalize_result_map(map) do
    Map.merge(
      %{
        audio: "FAKE_MP3:",
        audio_duration_ms: 500,
        words: [],
        voice: "fake-voice",
        audio_format: "audio/mpeg",
        text: ""
      },
      map
    )
  end

  defp ensure_started! do
    if Process.whereis(__MODULE__) == nil do
      raise "LanguageApp.Content.Speech.Fake is not running; call start_supervised!(LanguageApp.Content.Speech.Fake)"
    end
  end
end
