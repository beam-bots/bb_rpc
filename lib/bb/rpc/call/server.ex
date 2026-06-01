# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Call.Server do
  @moduledoc """
  Per-inbound-call wrapper process for a `BB.RPC.Call.Handler`.

  One of these runs per call the peer asks us to serve. It validates the
  arguments, runs the handler's callbacks, owns the per-stream `seq` counter and
  the handler's state, and frames each response back to the connection. It is
  the natural home for a long-running call's state (e.g. a PubSub subscription).

  The process registers itself under `{connection, :in, id}` in `BB.RPC.Registry`
  so the connection can route an inbound `cancel` to it. Responses are sent to
  the owning connection as `{:bb_rpc_send, message}` messages, where `message` is
  a `BB.RPC.Codec` tuple; the connection encodes and writes them.

  Children are `:temporary` — a finished call simply exits.
  """

  use GenServer, restart: :temporary

  alias BB.RPC.Call.Handler

  defstruct [:connection, :id, :module, :seq, :handler_state]

  @doc """
  Start a call process.

  Options: `:connection` (pid to send responses to), `:id` (call id), `:module`
  (the `BB.RPC.Call.Handler`), `:command` (method string), `:params` (positional
  params from the wire).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, Map.new(opts))

  @doc "Tell a running call process the peer cancelled it."
  @spec cancel(pid()) :: :ok
  def cancel(pid), do: send(pid, :__bb_rpc_cancel__) && :ok

  @impl GenServer
  def init(%{connection: connection, id: id, module: module, command: command, params: params}) do
    case Handler.validate_args(module, params) do
      {:ok, args} ->
        Registry.register(BB.RPC.Registry, {connection, :in, id}, nil)
        state = %__MODULE__{connection: connection, id: id, module: module, seq: 0}
        start(module.init(command, args), state)

      {:error, rpc_error} ->
        respond(connection, {:error, id, rpc_error})
        :ignore
    end
  end

  @impl GenServer
  def handle_continue(:__bb_rpc_stop__, state), do: {:stop, :normal, state}

  @impl GenServer
  def handle_info(:__bb_rpc_cancel__, state) do
    respond(state.connection, {:ok, state.id, nil})
    {:stop, :normal, state}
  end

  def handle_info({:__bb_rpc_options__, new_opts}, state) do
    apply_reply(state.module.handle_options(new_opts, state.handler_state), state)
  end

  def handle_info(message, state) do
    apply_reply(state.module.handle_info(message, state.handler_state), state)
  end

  @impl GenServer
  def handle_cast(request, state) do
    apply_reply(state.module.handle_cast(request, state.handler_state), state)
  end

  @impl GenServer
  def terminate(reason, state), do: state.module.terminate(reason, state.handler_state)

  defp start({:reply, responses, handler_state}, state) do
    {state, terminated?} = emit(responses, %{state | handler_state: handler_state})
    if terminated?, do: {:ok, state, {:continue, :__bb_rpc_stop__}}, else: {:ok, state}
  end

  defp start({:noreply, handler_state}, state), do: {:ok, %{state | handler_state: handler_state}}

  defp start({:stop, reason}, state) do
    respond(state.connection, {:error, state.id, {-32_603, "internal error", nil}})
    {:stop, reason}
  end

  defp apply_reply({:reply, responses, handler_state}, state) do
    {state, terminated?} = emit(responses, %{state | handler_state: handler_state})
    if terminated?, do: {:stop, :normal, state}, else: {:noreply, state}
  end

  defp apply_reply({:noreply, handler_state}, state) do
    {:noreply, %{state | handler_state: handler_state}}
  end

  defp apply_reply({:stop, reason, handler_state}, state) do
    {:stop, reason, %{state | handler_state: handler_state}}
  end

  defp emit(responses, state) do
    Enum.reduce(responses, {state, false}, &emit_one/2)
  end

  defp emit_one(_response, {state, true}), do: {state, true}

  defp emit_one({:partial, value}, {state, false}) do
    respond(state.connection, {:partial, state.id, state.seq, value})
    {%{state | seq: rem(state.seq + 1, 256)}, false}
  end

  defp emit_one({:ok, result}, {state, false}) do
    respond(state.connection, {:ok, state.id, result})
    {state, true}
  end

  defp emit_one({:error, error}, {state, false}) do
    respond(state.connection, {:error, state.id, error})
    {state, true}
  end

  defp respond(connection, message), do: send(connection, {:bb_rpc_send, message})
end
