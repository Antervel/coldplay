defmodule Cara.Audit.PendingWritesTest do
  use ExUnit.Case, async: true

  alias Cara.Audit.PendingWrites

  test "await returns immediately when nothing is pending" do
    assert PendingWrites.await("chat-empty", 100) == :ok
  end

  test "await blocks until tracked processes finish" do
    pid =
      spawn_link(fn ->
        Process.sleep(120)
        :ok
      end)

    PendingWrites.track("chat-slow", pid)

    {elapsed, result} = :timer.tc(fn -> PendingWrites.await("chat-slow", 2000) end)

    assert result == :ok
    assert elapsed >= 100_000
  end

  test "await does not hang on already-finished processes" do
    pid = spawn_link(fn -> :ok end)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 1000

    PendingWrites.track("chat-dead", pid)

    assert PendingWrites.await("chat-dead", 1000) == :ok
  end

  test "await returns after the timeout even if a process is stuck" do
    pid =
      spawn(fn ->
        Process.sleep(5_000)
        :ok
      end)

    PendingWrites.track("chat-stuck", pid)

    {elapsed, result} = :timer.tc(fn -> PendingWrites.await("chat-stuck", 100) end)

    assert result == :ok
    assert elapsed < 1_000_000

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 1000
  end

  test "await demonitors still-running processes after a timeout" do
    pid =
      spawn(fn ->
        Process.sleep(5_000)
        :ok
      end)

    PendingWrites.track("chat-demonitor", pid)

    assert PendingWrites.await("chat-demonitor", 50) == :ok

    {:monitors, monitors} = Process.info(self(), :monitors)
    refute {:process, pid} in monitors

    Process.exit(pid, :kill)
  end

  test "pending_pids lists in-flight pids and drops completed ones" do
    pid =
      spawn(fn ->
        Process.sleep(1_000)
        :ok
      end)

    PendingWrites.track("chat-list", pid)

    assert PendingWrites.pending_pids("chat-list") == [pid]

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 1000

    poll_until([], fn -> PendingWrites.pending_pids("chat-list") end)
  end

  test "chats are tracked independently" do
    slow =
      spawn_link(fn ->
        Process.sleep(150)
        :ok
      end)

    fast = spawn_link(fn -> :ok end)
    ref = Process.monitor(fast)
    assert_receive {:DOWN, ^ref, :process, ^fast, _}, 1000

    PendingWrites.track("chat-a", slow)
    PendingWrites.track("chat-b", fast)

    assert PendingWrites.pending_pids("chat-a") == [slow]
    assert PendingWrites.pending_pids("chat-b") == []
  end

  defp poll_until(expected, fun, attempts \\ 50) do
    if fun.() == expected or attempts == 0 do
      assert fun.() == expected
    else
      Process.sleep(10)
      poll_until(expected, fun, attempts - 1)
    end
  end
end
