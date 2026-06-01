# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Acceptor do
  @moduledoc """
  Listens on a TCP port and serves each inbound connection with a
  `BB.RPC.Connection`.

  Per accepted socket it starts a connection (over `BB.RPC.Transport.Tcp`
  adopting that socket), transfers socket ownership to it, then arms it with
  `BB.RPC.Connection.activate/1`. The socket is `active: false` between accept
  and activation, so no bytes are lost in the gap.

  Connections run under a `DynamicSupervisor` owned by the acceptor and serve the
  `:handlers` given here — so a remote peer (e.g. the Rust client) gets the full
  `Connection` + `BB.RPC.Call.Server` stack, not a bespoke handler loop.

  ## Options

  - `:port` — TCP port to listen on. `0` (default) picks a free port; read it
    back with `port/1`.
  - `:handlers` — `BB.RPC.Call.Handler` modules to serve.
  - `:name` — optional registered name.
  """

  use GenServer

  alias BB.RPC.{Connection, Transport}

  @listen_opts [:binary, packet: :raw, active: false, reuseaddr: true]

  @doc "Start the acceptor."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @doc "The port the acceptor is listening on."
  @spec port(GenServer.server()) :: {:ok, :inet.port_number()} | {:error, term()}
  def port(acceptor), do: GenServer.call(acceptor, :port)

  @impl GenServer
  def init(opts) do
    port = Keyword.get(opts, :port, 0)
    handlers = Keyword.get(opts, :handlers, [])

    with {:ok, listen} <- :gen_tcp.listen(port, @listen_opts),
         {:ok, supervisor} <- DynamicSupervisor.start_link(strategy: :one_for_one) do
      # Blocking accept runs in its own process so the GenServer stays
      # responsive (e.g. to `port/1`).
      loop = spawn_link(fn -> accept_loop(listen, handlers, supervisor) end)
      {:ok, %{listen: listen, supervisor: supervisor, loop: loop}}
    end
  end

  @impl GenServer
  def handle_call(:port, _from, state), do: {:reply, :inet.port(state.listen), state}

  defp accept_loop(listen, handlers, supervisor) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        serve(socket, handlers, supervisor)
        accept_loop(listen, handlers, supervisor)

      {:error, _reason} ->
        :ok
    end
  end

  defp serve(socket, handlers, supervisor) do
    spec = %{
      id: Connection,
      start:
        {Connection, :start_link,
         [[transport: {Transport.Tcp, socket: socket}, handlers: handlers]]},
      restart: :temporary
    }

    {:ok, connection} = DynamicSupervisor.start_child(supervisor, spec)
    :ok = :gen_tcp.controlling_process(socket, connection)
    :ok = Connection.activate(connection)
  end
end
