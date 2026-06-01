# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Framing do
  @moduledoc """
  Behaviour for per-transport framing.

  A framer turns a CBOR payload into wire bytes and recovers payloads from an
  incrementally-arriving byte stream. There are two implementors, split by the
  reliability of the transport beneath them:

  - `BB.RPC.Framing.LengthPrefix` — for reliable, in-order streams (TCP/TLS). The
    transport already guarantees delivery and order, so a length prefix is all
    that's needed.
  - `BB.RPC.Framing.Cobs` — for lossy, frameless links (UART). COBS delimiting
    plus an intrinsic CRC-32 integrity check; a corrupt frame is dropped rather
    than surfaced, which shows up downstream as a stream `seq` gap.

  Integrity is a property of the framer, not a separate layer: a payload either
  arrived over a transport that guarantees it (length-prefix) or over one that
  does not (COBS, which therefore carries its own CRC).
  """

  @doc "Frame a single payload for the wire."
  @callback encode(payload :: binary()) :: iodata()

  @doc """
  Recover complete payloads from a buffer of received bytes.

  Returns `{payloads, rest}`, where `rest` is the trailing partial frame to
  prepend to the next chunk of bytes. Frames that fail framing or integrity
  checks are dropped.
  """
  @callback decode(buffer :: binary()) :: {[binary()], binary()}
end
