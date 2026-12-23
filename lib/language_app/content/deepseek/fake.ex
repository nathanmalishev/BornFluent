defmodule LanguageApp.Content.DeepSeek.Fake do
  @moduledoc """
  Scriptable in-memory DeepSeek adapter for tests (never calls the network).

  Start it under the test supervisor (one per test process, registered under
  the module name):

      start_supervised!(LanguageApp.Content.DeepSeek.Fake)
      DeepSeek.Fake.set(story: [bad_story, good_story], verify: [%{"passed" => true, ...}])
      Application.put_env(:language_app, LanguageApp.Content.DeepSeek,
        adapter: LanguageApp.Content.DeepSeek.Fake)

  `story` / `verify` / `lookup` / `grade` may be:

    * a list of responses consumed in order (each item is a map/JSON response,
      `{:ok, map}`, `{:error, reason}`, or a handler function);
    * a handler function: for `story`, `fn level, opts -> response end`; for
      `verify`, `fn story, level, opts -> response end` (or arity 2
      `fn story, opts -> response end`); for `lookup`,
      `fn words, opts -> response end` (or arity 1 `fn words -> response end`);
      for `grade`, `fn sentence, answer, opts -> response end` (or arity 2
      `fn sentence, answer -> response end`);
    * a single map / `{:ok, map}` / `{:error, reason}` returned every time.

  Calls are recorded and can be inspected with `calls/0` (oldest first).
  """

  @behaviour LanguageApp.Content.DeepSeek

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)

    Agent.start_link(fn -> %{story: nil, verify: nil, lookup: nil, grade: nil, calls: []} end,
      name: name
    )
  end

  @doc "Child spec so `start_supervised!(LanguageApp.Content.DeepSeek.Fake)` works."
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]}
    }
  end

  @doc "Configures scripted responses and clears recorded calls."
  def set(config) when is_list(config) or is_map(config) do
    config = Map.new(config)
    ensure_started!()

    Agent.update(__MODULE__, fn state ->
      %{
        state
        | story: Map.get(config, :story, state.story),
          verify: Map.get(config, :verify, state.verify),
          lookup: Map.get(config, :lookup, state.lookup),
          grade: Map.get(config, :grade, state.grade),
          calls: []
      }
    end)
  end

  @doc "Resets all scripted responses and clears recorded calls."
  def reset do
    if Process.whereis(__MODULE__) do
      Agent.update(__MODULE__, fn _ ->
        %{story: nil, verify: nil, lookup: nil, grade: nil, calls: []}
      end)
    end

    :ok
  end

  @doc "Returns recorded calls oldest first."
  def calls do
    if Process.whereis(__MODULE__) do
      Agent.get(__MODULE__, &Enum.reverse(&1.calls))
    else
      []
    end
  end

  @impl true
  def generate_story(level, opts \\ []) do
    respond(:story, level, opts)
  end

  @impl true
  def verify_story(story, level, opts \\ []) do
    respond(:verify, {story, level}, opts)
  end

  @impl true
  def lookup_words(words, opts \\ []) do
    respond(:lookup, words, opts)
  end

  @impl true
  def grade_answer(sentence, answer, opts \\ []) do
    respond(:grade, {sentence, answer}, opts)
  end

  ## Internal

  defp respond(kind, input, opts) do
    ensure_started!()

    Agent.get_and_update(__MODULE__, fn state ->
      handler = Map.get(state, kind)

      {result, next_handler} =
        case handler do
          list when is_list(list) ->
            case list do
              [] ->
                {{:error, :fake_exhausted}, list}

              [head | tail] ->
                {resolve(head, kind, input, opts), tail}
            end

          other ->
            {resolve(other, kind, input, opts), other}
        end

      call = %{
        type: kind,
        input: input,
        level:
          case kind do
            :story -> input
            :verify -> elem(input, 1)
            _ -> nil
          end,
        opts: opts,
        feedback: opt(opts, :feedback),
        target_words: opt(opts, :target_words)
      }

      next_state =
        state
        |> Map.put(kind, next_handler)
        |> Map.put(:calls, [call | state.calls])

      {result, next_state}
    end)
  end

  defp resolve(nil, _kind, _input, _opts), do: {:error, :fake_not_configured}

  defp resolve(fun, kind, input, opts) when is_function(fun) do
    arity = fun |> :erlang.fun_info(:arity) |> elem(1)

    response =
      case {kind, arity} do
        {:verify, 3} ->
          {story, level} = input
          fun.(story, level, opts)

        {:verify, 2} ->
          {story, _level} = input
          fun.(story, opts)

        {:story, 2} ->
          fun.(input, opts)

        {:lookup, 2} ->
          fun.(input, opts)

        {:lookup, 1} ->
          fun.(input)

        {:grade, 3} ->
          {sentence, answer} = input
          fun.(sentence, answer, opts)

        {:grade, 2} ->
          {sentence, answer} = input
          fun.(sentence, answer)

        _ ->
          raise ArgumentError, "unsupported fake handler arity #{arity} for #{kind}"
      end

    normalize_response(response)
  end

  defp resolve({:ok, map}, _kind, _input, _opts) when is_map(map), do: {:ok, map}
  defp resolve({:error, reason}, _kind, _input, _opts), do: {:error, reason}
  defp resolve(%{} = map, _kind, _input, _opts), do: {:ok, map}
  defp resolve(other, _kind, _input, _opts), do: {:error, {:invalid_fake_response, other}}

  defp normalize_response({:ok, map}) when is_map(map), do: {:ok, map}
  defp normalize_response({:error, reason}), do: {:error, reason}
  defp normalize_response(%{} = map), do: {:ok, map}
  defp normalize_response(other), do: {:error, {:invalid_fake_response, other}}

  defp opt(opts, key) when is_list(opts), do: Keyword.get(opts, key)
  defp opt(opts, key) when is_map(opts), do: Map.get(opts, key)
  defp opt(_, _), do: nil

  defp ensure_started! do
    if Process.whereis(__MODULE__) == nil do
      raise "LanguageApp.Content.DeepSeek.Fake is not running; call start_supervised!(LanguageApp.Content.DeepSeek.Fake)"
    end
  end
end
