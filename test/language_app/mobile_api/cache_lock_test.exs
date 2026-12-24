defmodule LanguageApp.MobileAPI.CacheLockTest do
  use ExUnit.Case, async: false

  alias LanguageApp.MobileAPI.CacheLock

  test "serializes concurrent build sections" do
    parent = self()

    first =
      Task.async(fn ->
        CacheLock.run(fn ->
          send(parent, {:entered, :first})

          receive do
            :release -> :ok
          end

          send(parent, {:exited, :first})
          :first
        end)
      end)

    assert_receive {:entered, :first}

    second =
      Task.async(fn ->
        CacheLock.run(fn ->
          send(parent, {:entered, :second})
          :second
        end)
      end)

    refute_receive {:entered, :second}, 50

    send(first.pid, :release)
    assert_receive {:exited, :first}
    assert_receive {:entered, :second}, 1_000

    assert Task.await(first) == :first
    assert Task.await(second) == :second
  end

  test "is reentrant within the same process" do
    assert CacheLock.run(fn ->
             CacheLock.run(fn -> :nested_ok end)
           end) == :nested_ok
  end
end
