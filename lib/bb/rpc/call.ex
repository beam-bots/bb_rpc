# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Call do
  @moduledoc """
  Client-side handle for one outgoing call, modelled on `BB.Command`.

  `BB.RPC.Connection.call/4` returns one of these (a process pid) rather than
  blocking. The call process owns the `{connection, :out, id}` registration,
  receives the correlated responses from the connection, and re-emits them to a
  subscriber — by default the process that started the call:

  - `{call, {:partial, seq, value}}` — a streamed item (`seq` carried through, so
    gaps and reordering are visible);
  - `{call, {:closed, {:ok, result}}}` / `{call, {:closed, {:error, error}}}` —
    the terminal; the call process then stops.

  Because the terminal is delivered as a message, it outlives the call process,
  so `await/2` is a plain `receive` over the handle — no result cache needed. A
  unary call is just the degenerate case with no partials:

      {:ok, call} = BB.RPC.Connection.call(conn, "param.get", [path])
      {:ok, value} = BB.RPC.Call.await(call)

  Your subscribe-stream-cancel scenario uses the same handle:

      {:ok, sub} = BB.RPC.Connection.call(conn, "pubsub.subscribe", [path])
      receive do {^sub, {:partial, 0, _ack}} -> :subscribed end
      # … consume {^sub, {:partial, seq, msg}} for a while …
      :ok = BB.RPC.Call.cancel(sub)
      receive do {^sub, {:closed, {:ok, _}}} -> :done end

  `await/2` (and `yield/2`) must run in the subscriber process, since they read
  the pushed messages from its mailbox.
  """

  use GenServer, restart: :temporary

  defstruct [:connection, :id, :subscriber, :monitor]

  @default_timeout 5_000

  @doc false
  @spec start(keyword()) :: DynamicSupervisor.on_start_child()
  def start(opts), do: DynamicSupervisor.start_child(BB.RPC.CallSupervisor, {__MODULE__, opts})

  @doc false
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc """
  Block until the call's terminal response (or `timeout`).

  Returns `{:ok, result}` / `{:error, error}` from the peer, or
  `{:error, :timeout}`. Leaves any `partial` messages in the mailbox. Must be
  called from the subscriber process.
  """
  @spec await(pid(), timeout()) :: {:ok, term()} | {:error, term()}
  def await(call, timeout \\ @default_timeout) do
    receive do
      {^call, {:closed, result}} -> result
    after
      timeout -> {:error, :timeout}
    end
  end

  @doc "Non-blocking poll for the terminal; `nil` if it hasn't arrived."
  @spec yield(pid(), timeout()) :: {:ok, term()} | {:error, term()} | nil
  def yield(call, timeout \\ 0) do
    receive do
      {^call, {:closed, result}} -> result
    after
      timeout -> nil
    end
  end

  @doc "Cancel the call: sends the `cancel` frame; the peer's terminal then closes it."
  @spec cancel(pid()) :: :ok
  def cancel(call), do: GenServer.cast(call, :cancel)

  @impl GenServer
  def init(opts) do
    %{connection: connection, method: method, params: params, subscriber: subscriber} =
      Map.new(opts)

    id = :gen_statem.call(connection, :allocate_id)
    {:ok, _} = Registry.register(BB.RPC.Registry, {connection, :out, id}, nil)
    monitor = Process.monitor(subscriber)
    send(connection, {:bb_rpc_send, {:call, id, method, params}})

    {:ok, %__MODULE__{connection: connection, id: id, subscriber: subscriber, monitor: monitor}}
  end

  @impl GenServer
  def handle_info({:bb_rpc_response, {:partial, id, seq, value}}, %{id: id} = state) do
    send(state.subscriber, {self(), {:partial, seq, value}})
    {:noreply, state}
  end

  def handle_info({:bb_rpc_response, {:ok, id, result}}, %{id: id} = state) do
    send(state.subscriber, {self(), {:closed, {:ok, result}}})
    {:stop, :normal, state}
  end

  def handle_info({:bb_rpc_response, {:error, id, error}}, %{id: id} = state) do
    send(state.subscriber, {self(), {:closed, {:error, error}}})
    {:stop, :normal, state}
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, %{monitor: monitor} = state) do
    send(state.connection, {:bb_rpc_send, {:cancel, state.id}})
    {:stop, :normal, state}
  end

  @impl GenServer
  def handle_cast(:cancel, state) do
    send(state.connection, {:bb_rpc_send, {:cancel, state.id}})
    {:noreply, state}
  end
end
