defmodule Cara.Audit.PendingWrites do
  @moduledoc """
  Tracks in-flight fire-and-forget audit inserts per `chat_id`.

  In production, audit inserts are spawned on the `Cara.TaskSupervisor` and
  return immediately, so a message that was just sent may not have landed in
  the database yet. When a returning session mounts and reconstructs its
  state from persisted messages, this module lets the mount await any
  pending inserts for the chat before listing the persisted rows.

  Tracking is purely best-effort: if this server is not running, `track/2`
  and `await/2` degrade to no-ops.
  """

  use GenServer

  defstruct refs: %{}

  @type t :: %__MODULE__{refs: %{String.t() => MapSet.t(pid())}}

  @doc """
  Starts the pending writes tracker.
  """
  def start_link(opts \\ []) do
    # credo:disable-for-next-line Credo.Check.Extra.NoUnsupervisedProcesses
    GenServer.start_link(__MODULE__, :ok, Keyword.merge([name: __MODULE__], opts))
  end

  @doc """
  Registers an in-flight insert task for a chat.

  The server monitors the given process and removes it once it finishes,
  whether the insert succeeded or the task crashed.
  """
  @spec track(String.t(), pid()) :: :ok
  def track(chat_id, pid) when is_binary(chat_id) and is_pid(pid) do
    case Process.whereis(__MODULE__) do
      nil ->
        :ok

      server ->
        try do
          GenServer.call(server, {:track, chat_id, pid})
        catch
          :exit, _ -> :ok
        end
    end

    :ok
  end

  @doc """
  Returns the pids of tasks still in-flight for a chat.
  """
  @spec pending_pids(String.t()) :: [pid()]
  def pending_pids(chat_id) when is_binary(chat_id) do
    case Process.whereis(__MODULE__) do
      nil -> []
      _ -> GenServer.call(__MODULE__, {:pending, chat_id})
    end
  end

  @doc """
  Blocks until all in-flight insert tasks for a chat have finished.

  New tasks registered while draining are also awaited, up to the overall
  timeout. Returns `:ok` whether or not the deadline was reached.
  """
  @spec await(String.t(), pos_integer()) :: :ok
  def await(chat_id, timeout \\ 5000) when is_binary(chat_id) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(chat_id, deadline, %{})
  end

  defp do_await(chat_id, deadline, waited) do
    if System.monotonic_time(:millisecond) > deadline do
      :ok
    else
      pids = pending_pids(chat_id)
      new_pids = Enum.reject(pids, &Map.has_key?(waited, &1))

      if new_pids == [] do
        :ok
      else
        wait_for_down(new_pids, deadline)

        do_await(
          chat_id,
          deadline,
          Map.merge(waited, Map.new(new_pids, &{&1, true}))
        )
      end
    end
  end

  defp wait_for_down(pids, deadline) do
    refs = Map.new(pids, fn pid -> {Process.monitor(pid), pid} end)
    receive_all(refs, deadline)
  end

  defp receive_all(refs, deadline) do
    if map_size(refs) == 0 do
      :ok
    else
      remaining = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:DOWN, ref, :process, _pid, _reason} ->
          receive_all(Map.delete(refs, ref), deadline)
      after
        remaining ->
          Enum.each(Map.keys(refs), &Process.demonitor(&1, [:flush]))
          :ok
      end
    end
  end

  @impl true
  def init(_opts) do
    {:ok, %__MODULE__{}}
  end

  @impl true
  def handle_call({:track, chat_id, pid}, _from, state) do
    pids = Map.get(state.refs, chat_id, MapSet.new())

    unless MapSet.member?(pids, pid) do
      Process.monitor(pid)
    end

    updated = Map.put(state.refs, chat_id, MapSet.put(pids, pid))
    {:reply, :ok, %{state | refs: updated}}
  end

  @impl true
  def handle_call({:pending, chat_id}, _from, state) do
    pids = MapSet.to_list(Map.get(state.refs, chat_id, MapSet.new()))
    {:reply, pids, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    refs =
      Enum.reduce(state.refs, %{}, fn {chat_id, pids}, acc ->
        case MapSet.delete(pids, pid) do
          empty when map_size(empty) == 0 -> acc
          remaining -> Map.put(acc, chat_id, remaining)
        end
      end)

    {:noreply, %{state | refs: refs}}
  end
end
