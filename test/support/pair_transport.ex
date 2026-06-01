# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule PairTransport do
  @moduledoc """
  In-memory `BB.RPC.Transport` that wires two connections together for tests.

  A `PairTransport.Link` brokers bytes between side `:a` and side `:b`, so two
  real `BB.RPC.Connection`s can talk without a socket. Bytes written by one side
  arrive at the other as `{:pair_bytes, bytes}` messages, which `handle_message/2`
  normalises like any transport.
  """

  @behaviour BB.RPC.Transport

  defstruct [:link, :side]

  @impl BB.RPC.Transport
  def framing, do: BB.RPC.Framing.LengthPrefix

  @impl BB.RPC.Transport
  def activate(%__MODULE__{}), do: :ok

  @impl BB.RPC.Transport
  def connect(opts) do
    link = Keyword.fetch!(opts, :link)
    side = Keyword.fetch!(opts, :side)
    :ok = PairTransport.Link.register(link, side, self())
    {:ok, %__MODULE__{link: link, side: side}}
  end

  @impl BB.RPC.Transport
  def write(%__MODULE__{link: link, side: side}, iodata) do
    PairTransport.Link.transmit(link, side, IO.iodata_to_binary(iodata))
  end

  @impl BB.RPC.Transport
  def close(_state), do: :ok

  @impl BB.RPC.Transport
  def handle_message(%__MODULE__{}, {:pair_bytes, bytes}), do: {:bytes, bytes}
  def handle_message(%__MODULE__{}, _message), do: :ignore

  defmodule Link do
    @moduledoc false
    use GenServer

    def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, %{})
    def register(link, side, pid), do: GenServer.call(link, {:register, side, pid})
    def transmit(link, side, bytes), do: GenServer.cast(link, {:transmit, side, bytes})

    @impl GenServer
    def init(state), do: {:ok, state}

    @impl GenServer
    def handle_call({:register, side, pid}, _from, state) do
      {:reply, :ok, Map.put(state, side, pid)}
    end

    @impl GenServer
    def handle_cast({:transmit, side, bytes}, state) do
      other = if side == :a, do: :b, else: :a

      case Map.get(state, other) do
        nil -> :ok
        pid -> send(pid, {:pair_bytes, bytes})
      end

      {:noreply, state}
    end
  end
end
