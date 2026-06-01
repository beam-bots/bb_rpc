# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Transport do
  @moduledoc """
  Behaviour for a byte-stream transport — the pipe beneath the framing.

  A transport is a thin byte pipe: it connects, writes raw bytes, declares which
  `BB.RPC.Framing` it uses, and turns the transport-specific inbound messages it
  receives into plain bytes. It knows nothing about envelopes, correlation, or
  streaming — that is the connection's job.

  ## Inbound bytes

  The owning connection process opens the transport (so it owns the socket) and
  receives the transport's native messages in its mailbox — `{:tcp, _, _}` for
  TCP, `{:circuits_uart, _, _}` for UART, and so on. It hands each one to
  `c:handle_message/2`, which normalises it:

  - `{:bytes, data}` — payload bytes to feed the framer (the transport has
    re-armed any per-message flow control, e.g. `active: :once`);
  - `{:closed, reason}` — the peer or link went away;
  - `:ignore` — not ours.

  This keeps the connection transport-agnostic without interposing a per-packet
  process: each transport recognises only its own message shape.

  Concrete implementations: `BB.RPC.Transport.Tcp` (and, future, `Tls`/`Uart`).
  """

  @typedoc "Transport-specific connection state (e.g. a wrapped socket)."
  @type state :: term()

  @doc "Open the transport. The caller becomes the owner of inbound messages."
  @callback connect(opts :: keyword()) :: {:ok, state()} | {:error, term()}

  @doc """
  Arm the transport to start delivering inbound messages.

  Outbound transports (`connect/1` opened the socket) typically arm themselves;
  an acceptor instead `connect/1`s an already-accepted socket without arming,
  transfers ownership to the connection, then calls this once the connection is
  the owner. For transports that deliver unconditionally this is a no-op.
  """
  @callback activate(state()) :: :ok | {:error, term()}

  @doc "Write raw bytes to the wire."
  @callback write(state(), iodata()) :: :ok | {:error, term()}

  @doc "Close the transport."
  @callback close(state()) :: :ok

  @doc "The `BB.RPC.Framing` module this transport frames with."
  @callback framing() :: module()

  @doc "Normalise one inbound transport message into bytes, a close, or `:ignore`."
  @callback handle_message(state(), message :: term()) ::
              {:bytes, binary()} | {:closed, term()} | :ignore
end
