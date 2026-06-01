# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Framing.LengthPrefix do
  @moduledoc """
  Length-prefix framing for reliable, in-order streams (TCP/TLS).

  Each frame is a 4-byte big-endian unsigned length followed by that many bytes
  of payload. The transport already guarantees delivery and order, so a frame
  boundary is all that is needed.
  """

  @behaviour BB.RPC.Framing

  @max_frame 0xFFFFFFFF

  @doc "Frame a single payload."
  @impl BB.RPC.Framing
  @spec encode(binary()) :: binary()
  def encode(payload) when is_binary(payload) and byte_size(payload) <= @max_frame do
    <<byte_size(payload)::unsigned-big-32, payload::binary>>
  end

  @doc """
  Decode as many complete frames as `buffer` contains.

  Returns `{frames, rest}` where `rest` is the trailing partial frame to prepend
  to the next chunk of bytes.
  """
  @impl BB.RPC.Framing
  @spec decode(binary()) :: {[binary()], binary()}
  def decode(buffer) when is_binary(buffer), do: decode(buffer, [])

  defp decode(<<len::unsigned-big-32, payload::binary-size(len), rest::binary>>, acc) do
    decode(rest, [payload | acc])
  end

  defp decode(rest, acc), do: {Enum.reverse(acc), rest}
end
