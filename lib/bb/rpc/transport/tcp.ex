# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Transport.Tcp do
  @moduledoc """
  TCP byte-stream transport over `:gen_tcp`.

  Frames with `BB.RPC.Framing.LengthPrefix` — TCP is reliable and in-order, so a
  length prefix is enough and no CRC is carried.

  The socket is opened in `active: :once` mode owned by the calling connection,
  so inbound data arrives as `{:tcp, socket, data}` messages; `handle_message/2`
  hands back the bytes and re-arms the next message.

  ## Options

  - `:socket` — adopt an already-connected/accepted socket (used by
    `BB.RPC.Acceptor`). Mutually exclusive with `:host`/`:port`; the socket is
    not armed until `activate/1` (so an acceptor can transfer ownership first).
  - `:host` — hostname (string or charlist) or IP tuple. Required for dialling.
  - `:port` — TCP port. Required for dialling.
  - `:timeout` — connect timeout in milliseconds. Defaults to `5000`.
  """

  @behaviour BB.RPC.Transport

  defstruct [:socket]

  @type t :: %__MODULE__{socket: :gen_tcp.socket()}

  @default_timeout 5_000
  @socket_opts [:binary, packet: :raw, nodelay: true]

  @impl BB.RPC.Transport
  def framing, do: BB.RPC.Framing.LengthPrefix

  @impl BB.RPC.Transport
  def connect(opts) do
    case Keyword.fetch(opts, :socket) do
      {:ok, socket} -> {:ok, %__MODULE__{socket: socket}}
      :error -> dial(opts)
    end
  end

  @impl BB.RPC.Transport
  def activate(%__MODULE__{socket: socket}), do: :inet.setopts(socket, active: :once)

  defp dial(opts) do
    host = opts |> Keyword.fetch!(:host) |> host()
    port = Keyword.fetch!(opts, :port)
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    case :gen_tcp.connect(host, port, [active: :once] ++ @socket_opts, timeout) do
      {:ok, socket} -> {:ok, %__MODULE__{socket: socket}}
      {:error, _reason} = error -> error
    end
  end

  @impl BB.RPC.Transport
  def write(%__MODULE__{socket: socket}, iodata), do: :gen_tcp.send(socket, iodata)

  @impl BB.RPC.Transport
  def close(%__MODULE__{socket: socket}), do: :gen_tcp.close(socket)

  @impl BB.RPC.Transport
  def handle_message(%__MODULE__{socket: socket}, {:tcp, socket, data}) do
    :inet.setopts(socket, active: :once)
    {:bytes, data}
  end

  def handle_message(%__MODULE__{socket: socket}, {:tcp_closed, socket}), do: {:closed, :closed}

  def handle_message(%__MODULE__{socket: socket}, {:tcp_error, socket, reason}) do
    {:closed, {:error, reason}}
  end

  def handle_message(%__MODULE__{}, _message), do: :ignore

  defp host(host) when is_binary(host), do: String.to_charlist(host)
  defp host(host), do: host
end
