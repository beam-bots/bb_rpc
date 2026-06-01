# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC do
  @moduledoc """
  Beam Bots RPC — wire-format core (spike).

  This package is a spike of proposal 0020. It currently implements:

  - `BB.RPC.Codec` — the six RPC opcodes encoded as CBOR arrays.
  - `BB.RPC.Typed` — typed-payload and atom CBOR tags (extensibility + Elixir
    atom fidelity).
  - `BB.RPC.Framing` — framing behaviour with `Framing.LengthPrefix` (reliable
    streams) and `Framing.Cobs` (lossy links, intrinsic CRC-32).
  - `BB.RPC.Transport` — byte-pipe behaviour with `Transport.Tcp` (length-prefix)
    and `Transport.Uart` (COBS+CRC, via the optional `circuits_uart` dependency).
  - `BB.RPC.Connection` — `:gen_statem` tying it together: symmetric peers,
    per-call processes via `BB.RPC.Registry`, request dispatch and streaming.
  - `BB.RPC.Call` / `BB.RPC.Call.Handler` — the client call handle and the
    server-side method behaviour.

  The `Tls` transport, `$.hello`/`$.methods`, reconnection, and the
  `BB.Bridge`/`BB.PubSub` integration described in the proposal are not yet part
  of this spike.

  ## Round-trip

      iex> message = {:call, 1, "param.get", [[:motion, :max_speed]]}
      iex> {:ok, decoded, ""} = message |> BB.RPC.Codec.encode() |> BB.RPC.Codec.decode()
      iex> decoded
      {:call, 1, "param.get", [[:motion, :max_speed]]}
  """
end
