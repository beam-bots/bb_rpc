# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Connection do
  @moduledoc """
  A symmetric RPC connection over one transport.

  The connection is a `:gen_statem` that owns the transport, the inbound framer
  buffer, the map of served methods, and the outgoing-id counter. It holds **no**
  per-call state: every call — inbound or outbound — is its own process, found
  via `BB.RPC.Registry`.

  - Outbound: `call/4` starts a `BB.RPC.Call` process (registered `{conn, :out, id}`)
    and returns its handle; the connection routes `ok`/`error`/`partial` to it.
  - Inbound: a `call` whose method is served starts a `BB.RPC.Call.Server` process
    (registered `{conn, :in, id}`); `cancel` is routed to it. An unserved method
    is answered `error -32601`.

  Both ends may issue and serve calls over the same connection (per-originator id
  space via the two registry namespaces), so a peer that passes no `:handlers`
  is call-only and `-32601`s everything inbound.

  The reserved `$.hello` method is always served — it answers with this end's
  `BB.RPC.Capabilities`, regardless of `:handlers` — so either side can run the
  handshake via `hello/2`.

  Frames to write arrive as `{:bb_rpc_send, message}` messages (from the call
  processes); the connection is the sole writer.
  """

  @behaviour :gen_statem

  alias BB.RPC.{Call, Capabilities, Codec}

  @method_not_found -32_601
  @hello_method "$.hello"
  @default_max_frame 65_536

  @doc """
  Start a connection.

  Options: `:transport` — `{module, transport_opts}`; `:handlers` — list of
  `BB.RPC.Call.Handler` modules to serve; `:payloads` — extra
  `BB.RPC.Payload` modules to decode received typed payloads (the `bb_rpc` core
  types are always included); `:max_frame` — largest frame this end accepts,
  advertised in the `$.hello` handshake (default #{@default_max_frame}); `:name` —
  optional registered name.
  """
  @spec start_link(keyword()) :: :gen_statem.start_ret()
  def start_link(opts) do
    case Keyword.pop(opts, :name) do
      {nil, opts} -> :gen_statem.start_link(__MODULE__, opts, [])
      {name, opts} -> :gen_statem.start_link({:local, name}, __MODULE__, opts, [])
    end
  end

  @doc """
  Issue a call to the peer and return a `BB.RPC.Call` handle.

  Does not block. `:into` sets the subscriber for partials and the terminal
  (default: the calling process). Use `BB.RPC.Call.await/2` for a unary result.
  """
  @spec call(:gen_statem.server_ref(), String.t(), [term()], keyword()) ::
          DynamicSupervisor.on_start_child()
  def call(conn, method, params, opts \\ []) when is_binary(method) and is_list(params) do
    Call.start(
      connection: GenServer.whereis(conn),
      method: method,
      params: params,
      subscriber: Keyword.get(opts, :into, self())
    )
  end

  @doc """
  Run the `$.hello` handshake: send our capabilities, return the negotiated set.

  Blocks (it issues a `$.hello` call and awaits the peer's `ok`). Returns
  `{:ok, %BB.RPC.Capabilities{}}` reduced to the common ground (see
  `BB.RPC.Capabilities.negotiate/2`), or `{:error, reason}` if the peer never
  answers. Optional — a fixed point-to-point link can skip it.
  """
  @spec hello(:gen_statem.server_ref(), keyword()) ::
          {:ok, Capabilities.t()} | {:error, term()}
  def hello(conn, opts \\ []) do
    local = :gen_statem.call(conn, :capabilities)
    {:ok, call} = call(conn, @hello_method, [Capabilities.to_map(local)])

    case Call.await(call, Keyword.get(opts, :timeout, 5_000)) do
      {:ok, remote} -> {:ok, Capabilities.negotiate(local, Capabilities.from_map(remote))}
      other -> other
    end
  end

  @doc """
  Arm the transport to start receiving.

  Used by `BB.RPC.Acceptor` after it transfers ownership of an accepted socket
  to this connection. Outbound connections arm themselves on connect.
  """
  @spec activate(:gen_statem.server_ref()) :: :ok
  def activate(conn), do: :gen_statem.cast(conn, :activate)

  @doc """
  Allocate the next outgoing call id for `conn`.

  Reads a per-connection atomic counter (registered by the connection), so a
  caller never has to call back into the connection process — which would
  deadlock when the connection is itself busy serving an inbound call.
  """
  @spec next_id(:gen_statem.server_ref()) :: non_neg_integer()
  def next_id(conn) do
    [{_pid, counter}] = Registry.lookup(BB.RPC.Registry, {conn, :ids})
    :atomics.add_get(counter, 1, 1) - 1
  end

  @impl :gen_statem
  def callback_mode, do: :handle_event_function

  @impl :gen_statem
  def init(opts) do
    {transport_mod, transport_opts} = Keyword.fetch!(opts, :transport)
    handlers = Map.new(Keyword.get(opts, :handlers, []), &{&1.method(), &1})
    payloads = BB.RPC.Payload.Registry.build(Keyword.get(opts, :payloads, []))
    max_frame = Keyword.get(opts, :max_frame, @default_max_frame)
    capabilities = Capabilities.local(Map.keys(payloads), max_frame)

    case transport_mod.connect(transport_opts) do
      {:ok, transport} ->
        {:ok, _} = Registry.register(BB.RPC.Registry, {self(), :ids}, :atomics.new(1, []))

        {:ok, :connected,
         %{
           transport_mod: transport_mod,
           transport: transport,
           framing: transport_mod.framing(),
           buffer: <<>>,
           handlers: handlers,
           payloads: payloads,
           capabilities: capabilities
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl :gen_statem
  def handle_event({:call, from}, :capabilities, :connected, data) do
    {:keep_state_and_data, {:reply, from, data.capabilities}}
  end

  def handle_event(:cast, :activate, :connected, data) do
    data.transport_mod.activate(data.transport)
    :keep_state_and_data
  end

  def handle_event(:info, {:bb_rpc_send, message}, :connected, data) do
    data.transport_mod.write(data.transport, data.framing.encode(Codec.encode(message)))
    :keep_state_and_data
  end

  def handle_event(:info, message, :connected, data) do
    case data.transport_mod.handle_message(data.transport, message) do
      {:bytes, bytes} -> {:keep_state, ingest(bytes, data)}
      {:closed, :closed} -> {:stop, :normal, data}
      {:closed, reason} -> {:stop, {:shutdown, reason}, data}
      :ignore -> :keep_state_and_data
    end
  end

  @impl :gen_statem
  def terminate(_reason, _state, data), do: data.transport_mod.close(data.transport)

  defp ingest(bytes, data) do
    {frames, rest} = data.framing.decode(data.buffer <> bytes)
    Enum.each(frames, &dispatch(&1, data))
    %{data | buffer: rest}
  end

  defp dispatch(frame, data) do
    case Codec.decode(frame, data.payloads) do
      {:ok, message, _rest} -> route(message, data)
      {:error, _reason} -> :ok
    end
  end

  defp route({:call, id, @hello_method, _params}, data) do
    send(self(), {:bb_rpc_send, {:ok, id, Capabilities.to_map(data.capabilities)}})
  end

  defp route({:call, id, method, params}, data) do
    case Map.fetch(data.handlers, method) do
      {:ok, module} ->
        DynamicSupervisor.start_child(
          BB.RPC.CallSupervisor,
          {Call.Server,
           connection: self(), id: id, module: module, command: method, params: params}
        )

      :error ->
        send(self(), {:bb_rpc_send, {:error, id, {@method_not_found, "method not found", nil}}})
    end
  end

  defp route({:cancel, id}, _data) do
    case Registry.lookup(BB.RPC.Registry, {self(), :in, id}) do
      [{pid, _}] -> Call.Server.cancel(pid)
      [] -> :ok
    end
  end

  defp route({:notification, _method, _params}, _data), do: :ok

  defp route(response, _data) when elem(response, 0) in [:ok, :error, :partial] do
    id = elem(response, 1)

    case Registry.lookup(BB.RPC.Registry, {self(), :out, id}) do
      [{pid, _}] -> send(pid, {:bb_rpc_response, response})
      [] -> :ok
    end
  end
end
