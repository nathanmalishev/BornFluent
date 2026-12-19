defmodule LanguageApp.Practice.Concurrency do
  @moduledoc """
  Small global in-flight concurrency gate for practice assessment calls.

  TonePerfect allows two concurrent assessments per account. `acquire/1`
  fast-fails with `:busy` when `max_concurrency` slots (default 2) are in use;
  `release/1` frees the caller's slot. The server monitors callers so slots are
  automatically released if a process crashes. Tests can inject `:name`/`:max`
  options or use `reset/1`.
  """

  use GenServer

  @default_max 2

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Acquires one slot for the calling process, or returns `:busy`."
  @spec acquire(keyword()) :: :ok | :busy
  def acquire(opts \\ []), do: GenServer.call(server(opts), :acquire)

  @doc "Releases one slot held by the calling process (idempotent)."
  @spec release(keyword()) :: :ok
  def release(opts \\ []), do: GenServer.call(server(opts), :release)

  @doc "Returns the number of currently active slots."
  @spec active_count(keyword()) :: non_neg_integer()
  def active_count(opts \\ []), do: GenServer.call(server(opts), :active_count)

  @doc "Returns the configured maximum number of slots."
  @spec max(keyword()) :: pos_integer()
  def max(opts \\ []), do: GenServer.call(server(opts), :max)

  @doc "Clears all active slots and monitors (used in tests)."
  @spec reset(keyword()) :: :ok
  def reset(opts \\ []), do: GenServer.call(server(opts), :reset)

  @impl true
  def init(opts) do
    max = Keyword.get(opts, :max) || configured_max()
    {:ok, %{max: max, count: 0, monitors: %{}, pid_counts: %{}}}
  end

  @impl true
  def handle_call(:acquire, {pid, _tag}, state) do
    if state.count < state.max do
      ref = Process.monitor(pid)
      monitors = Map.put(state.monitors, ref, pid)
      pid_counts = Map.update(state.pid_counts, pid, 1, &(&1 + 1))
      {:reply, :ok, %{state | count: state.count + 1, monitors: monitors, pid_counts: pid_counts}}
    else
      {:reply, :busy, state}
    end
  end

  def handle_call(:release, {pid, _tag}, state) do
    case find_monitor_for_pid(state.monitors, pid) do
      nil ->
        {:reply, :ok, state}

      ref ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, remove_monitor(state, ref, pid)}
    end
  end

  def handle_call(:active_count, _from, state), do: {:reply, state.count, state}
  def handle_call(:max, _from, state), do: {:reply, state.max, state}

  def handle_call(:reset, _from, state) do
    Enum.each(Map.keys(state.monitors), &Process.demonitor(&1, [:flush]))
    {:reply, :ok, %{state | count: 0, monitors: %{}, pid_counts: %{}}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.get(state.monitors, ref) do
      nil -> {:noreply, state}
      pid -> {:noreply, remove_monitor(state, ref, pid)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp remove_monitor(state, ref, pid) do
    monitors = Map.delete(state.monitors, ref)

    pid_counts =
      case Map.get(state.pid_counts, pid) do
        nil ->
          state.pid_counts

        1 ->
          Map.delete(state.pid_counts, pid)

        count ->
          Map.put(state.pid_counts, pid, count - 1)
      end

    %{state | count: max(state.count - 1, 0), monitors: monitors, pid_counts: pid_counts}
  end

  defp find_monitor_for_pid(monitors, pid) do
    Enum.find_value(monitors, fn {ref, monitor_pid} -> if monitor_pid == pid, do: ref end)
  end

  defp configured_max do
    config =
      Application.get_env(:language_app, __MODULE__, []) ++
        Application.get_env(:language_app, LanguageApp.Practice, [])

    Keyword.get(config, :max) || Keyword.get(config, :max_concurrency) || @default_max
  end

  defp server(opts) do
    Keyword.get(opts, :server) || Keyword.get(opts, :name) || __MODULE__
  end
end
