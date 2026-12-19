defmodule LanguageApp.Practice.ConcurrencyTest do
  use ExUnit.Case, async: false

  alias LanguageApp.Practice.Concurrency

  test "limits concurrent slots, releases slots, and is idempotent on extra release" do
    server =
      start_supervised!(%{
        id: __MODULE__.Gate,
        start: {Concurrency, :start_link, [[name: __MODULE__.Gate, max: 2]]}
      })

    opts = [server: server]

    assert Concurrency.max(opts) == 2
    assert Concurrency.active_count(opts) == 0

    assert :ok = Concurrency.acquire(opts)
    assert Concurrency.active_count(opts) == 1

    assert :ok = Concurrency.acquire(opts)
    assert Concurrency.active_count(opts) == 2

    assert :busy = Concurrency.acquire(opts)
    assert Concurrency.active_count(opts) == 2

    assert :ok = Concurrency.release(opts)
    assert Concurrency.active_count(opts) == 1

    assert :ok = Concurrency.release(opts)
    assert :ok = Concurrency.release(opts)
    assert Concurrency.active_count(opts) == 0

    assert :ok = Concurrency.acquire(opts)
    assert :ok = Concurrency.reset(opts)
    assert Concurrency.active_count(opts) == 0
  end

  test "automatically releases a slot when the holder process exits" do
    server =
      start_supervised!(%{
        id: __MODULE__.GateExit,
        start: {Concurrency, :start_link, [[name: __MODULE__.GateExit, max: 1]]}
      })

    opts = [server: server]
    parent = self()

    pid =
      spawn(fn ->
        :ok = Concurrency.acquire(opts)
        send(parent, :acquired)

        receive do
          :exit -> :ok
        end
      end)

    ref = Process.monitor(pid)
    assert_receive :acquired
    assert Concurrency.active_count(opts) == 1
    assert :busy = Concurrency.acquire(opts)

    send(pid, :exit)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

    # Synchronize with the GenServer after processing the DOWN message.
    _ = :sys.get_state(server)
    assert Concurrency.active_count(opts) == 0
    assert :ok = Concurrency.acquire(opts)
    assert :ok = Concurrency.release(opts)

    # Same process can hold multiple slots up to max.
    server2 =
      start_supervised!(%{
        id: __MODULE__.GateMulti,
        start: {Concurrency, :start_link, [[name: __MODULE__.GateMulti, max: 2]]}
      })

    opts2 = [server: server2]
    assert :ok = Concurrency.acquire(opts2)
    assert :ok = Concurrency.acquire(opts2)
    assert :busy = Concurrency.acquire(opts2)
    assert :ok = Concurrency.release(opts2)
    assert :ok = Concurrency.release(opts2)
    assert Concurrency.active_count(opts2) == 0
  end
end
