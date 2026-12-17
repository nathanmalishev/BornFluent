defmodule LanguageApp.RateLimiter do
  @moduledoc """
  Small single-node fixed-window rate limiter backed by ETS and a GenServer.

  Used to throttle authentication endpoints (login and registration) by IP
  address and username without adding an external dependency. Entries are
  pruned periodically and expired entries are replaced lazily on access.

  The clock is injectable for deterministic tests (`opts[:clock]` on
  `start_link/1`, or `set_clock/2`). The default clock is monotonic
  milliseconds.

  ## Example

      case LanguageApp.RateLimiter.hit({:login_ip, "127.0.0.1"}, 10, 300_000) do
        :ok -> :allowed
        {:limited, retry_after_ms} -> {:limited, retry_after_ms}
      end
  """

  use GenServer

  @default_cleanup_interval_ms 60_000

  @type key :: term()
  @type hit_result :: :ok | {:limited, non_neg_integer()}

  @doc "Returns the default monotonic clock in milliseconds."
  @spec default_clock() :: integer()
  def default_clock, do: System.monotonic_time(:millisecond)

  @doc "Starts the rate limiter GenServer."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Records an attempt for `key` and returns `:ok` when the attempt is within
  `limit` attempts per `window_ms`, or `{:limited, retry_after_ms}` once the
  limit is reached.

  Options: `:server` (default `#{inspect(__MODULE__)}`).
  """
  @spec hit(key(), pos_integer(), pos_integer(), keyword()) :: hit_result()
  def hit(key, limit, window_ms, opts \\ [])
      when is_integer(limit) and limit > 0 and is_integer(window_ms) and window_ms > 0 do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:hit, key, limit, window_ms})
  end

  @doc "Clears all rate-limit entries."
  @spec reset(keyword()) :: :ok
  def reset(opts \\ []) do
    GenServer.call(Keyword.get(opts, :server, __MODULE__), :reset)
  end

  @doc "Replaces the clock function used by the limiter (mainly for tests)."
  @spec set_clock((-> integer()), keyword()) :: :ok
  def set_clock(clock, opts \\ []) when is_function(clock, 0) do
    GenServer.call(Keyword.get(opts, :server, __MODULE__), {:set_clock, clock})
  end

  @doc "Restores the default monotonic clock."
  @spec reset_clock(keyword()) :: :ok
  def reset_clock(opts \\ []) do
    set_clock(&__MODULE__.default_clock/0, opts)
  end

  @doc false
  @spec entry_count(keyword()) :: non_neg_integer()
  def entry_count(opts \\ []) do
    GenServer.call(Keyword.get(opts, :server, __MODULE__), :entry_count)
  end

  @doc false
  def prune(server \\ __MODULE__) do
    send(server, :prune)
    _ = :sys.get_state(server)
    :ok
  end

  ## GenServer callbacks

  @impl GenServer
  def init(opts) do
    table = Keyword.get(opts, :table, __MODULE__)
    :ets.new(table, [:named_table, :set, :private])

    state = %{
      table: table,
      clock: Keyword.get(opts, :clock, &__MODULE__.default_clock/0),
      cleanup_interval_ms: Keyword.get(opts, :cleanup_interval_ms, @default_cleanup_interval_ms)
    }

    schedule_cleanup(state.cleanup_interval_ms)
    {:ok, state}
  end

  @impl GenServer
  def handle_call({:hit, key, limit, window_ms}, _from, state) do
    now = state.clock.()

    reply =
      case :ets.lookup(state.table, key) do
        [{^key, count, reset_at}] when reset_at > now ->
          if count >= limit do
            {:limited, reset_at - now}
          else
            :ets.insert(state.table, {key, count + 1, reset_at})
            :ok
          end

        _expired_or_missing ->
          :ets.insert(state.table, {key, 1, now + window_ms})
          :ok
      end

    {:reply, reply, state}
  end

  def handle_call(:reset, _from, state) do
    :ets.delete_all_objects(state.table)
    {:reply, :ok, state}
  end

  def handle_call({:set_clock, clock}, _from, state) do
    {:reply, :ok, %{state | clock: clock}}
  end

  def handle_call(:entry_count, _from, state) do
    {:reply, :ets.info(state.table, :size), state}
  end

  @impl GenServer
  def handle_info(:prune, state) do
    now = state.clock.()

    entries = :ets.select(state.table, [{{:"$1", :"$2", :"$3"}, [{:"=<", :"$3", now}], [:"$1"]}])
    Enum.each(entries, &:ets.delete(state.table, &1))

    schedule_cleanup(state.cleanup_interval_ms)
    {:noreply, state}
  end

  defp schedule_cleanup(interval_ms) when is_integer(interval_ms) and interval_ms > 0 do
    Process.send_after(self(), :prune, interval_ms)
  end
end
