defmodule LanguageApp.RateLimiterTest do
  use ExUnit.Case, async: false

  alias LanguageApp.RateLimiter

  setup do
    server = :"rate_limiter_test_#{System.unique_integer([:positive])}"
    table = :"rate_limiter_table_#{System.unique_integer([:positive])}"

    {:ok, clock} = Agent.start_link(fn -> 1_000_000 end)
    clock_fun = fn -> Agent.get(clock, & &1) end

    start_supervised!(
      {RateLimiter, name: server, table: table, clock: clock_fun, cleanup_interval_ms: 60_000}
    )

    on_exit(fn -> if Process.alive?(clock), do: Agent.stop(clock) end)

    %{server: server, clock: clock}
  end

  test "allows attempts up to the limit, then returns retry_after_ms", %{server: server} do
    for _ <- 1..3 do
      assert RateLimiter.hit(:ip, 3, 10_000, server: server) == :ok
    end

    assert {:limited, 10_000} = RateLimiter.hit(:ip, 3, 10_000, server: server)
    assert {:limited, retry_after_ms} = RateLimiter.hit(:ip, 3, 10_000, server: server)
    assert retry_after_ms == 10_000
  end

  test "window expiry allows attempts again", %{server: server, clock: clock} do
    for _ <- 1..2 do
      assert RateLimiter.hit(:ip, 2, 10_000, server: server) == :ok
    end

    assert {:limited, 10_000} = RateLimiter.hit(:ip, 2, 10_000, server: server)

    Agent.update(clock, &(&1 + 10_001))
    assert RateLimiter.hit(:ip, 2, 10_000, server: server) == :ok
  end

  test "reset clears all entries", %{server: server} do
    assert RateLimiter.hit(:ip, 1, 10_000, server: server) == :ok
    assert {:limited, _} = RateLimiter.hit(:ip, 1, 10_000, server: server)

    assert :ok = RateLimiter.reset(server: server)
    assert RateLimiter.hit(:ip, 1, 10_000, server: server) == :ok
  end

  test "keys are isolated from each other", %{server: server} do
    assert RateLimiter.hit({:user, "alice"}, 1, 10_000, server: server) == :ok
    assert {:limited, _} = RateLimiter.hit({:user, "alice"}, 1, 10_000, server: server)
    assert RateLimiter.hit({:user, "bob"}, 1, 10_000, server: server) == :ok
  end

  test "prune removes expired entries and keeps active ones", %{server: server, clock: clock} do
    assert RateLimiter.hit(:short, 5, 1_000, server: server) == :ok
    assert RateLimiter.hit(:long, 5, 100_000, server: server) == :ok
    assert RateLimiter.entry_count(server: server) == 2

    Agent.update(clock, &(&1 + 5_000))
    assert RateLimiter.prune(server) == :ok
    assert RateLimiter.entry_count(server: server) == 1
  end

  test "injected clock can be replaced with set_clock", %{server: server} do
    RateLimiter.set_clock(fn -> 50_000 end, server: server)
    assert RateLimiter.hit(:k, 1, 5_000, server: server) == :ok
    assert {:limited, 5_000} = RateLimiter.hit(:k, 1, 5_000, server: server)

    RateLimiter.set_clock(fn -> 55_001 end, server: server)
    assert RateLimiter.hit(:k, 1, 5_000, server: server) == :ok
  end
end
