# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Framing.Cobs do
  @moduledoc """
  COBS + CRC-32 framing for lossy or frameless links (UART).

  Consistent Overhead Byte Stuffing removes every `0x00` from the payload so a
  single `0x00` can delimit frames unambiguously. Overhead is bounded at ≤1 byte
  per 254, and resync after corruption is a scan to the next `0x00`.

  Because the link is unreliable, integrity is intrinsic to this framer: a
  CRC-32 of the payload is appended before stuffing, so a frame is

      COBS(payload <> <<crc32(payload)::big-32>>) <> 0x00

  On the way back a frame that fails its CRC — or fails to destuff at all — is
  dropped, which surfaces downstream as a stream `seq` gap (the proposal's
  loss-detection contract). The CRC is intrinsic to this framer and always
  present: an unreliable transport has no integrity to opt out of. CRC-32 is the
  OTP built-in `:erlang.crc32/1` (poly `0x04C11DB7`, reflected; check value
  `0xCBF43926`), so there is no dependency.
  """

  @behaviour BB.RPC.Framing

  @delimiter 0x00
  @max_run 254

  @doc "COBS-encode a payload (with its CRC-32) and append the `0x00` delimiter."
  @impl BB.RPC.Framing
  @spec encode(binary()) :: binary()
  def encode(payload) when is_binary(payload) do
    framed = <<payload::binary, :erlang.crc32(payload)::unsigned-big-32>>
    <<cobs_encode(framed, <<>>, <<>>)::binary, @delimiter>>
  end

  @doc """
  Split and decode every complete frame in `buffer`.

  Returns `{frames, rest}` where `rest` is the trailing bytes after the last
  `0x00` delimiter. Frames that fail to destuff or fail their CRC are dropped.
  """
  @impl BB.RPC.Framing
  @spec decode(binary()) :: {[binary()], binary()}
  def decode(buffer) when is_binary(buffer) do
    {raw_frames, rest} = split(buffer, <<>>, [])

    frames =
      raw_frames
      |> Enum.reject(&(&1 == <<>>))
      |> Enum.flat_map(&decode_frame/1)

    {frames, rest}
  end

  defp decode_frame(frame) do
    case safe_destuff(frame) do
      {:ok, bytes} -> verify_crc(bytes)
      :error -> []
    end
  end

  defp safe_destuff(frame) do
    {:ok, cobs_decode(frame, <<>>)}
  rescue
    MatchError -> :error
  end

  defp split(<<@delimiter, rest::binary>>, current, acc), do: split(rest, <<>>, [current | acc])

  defp split(<<byte, rest::binary>>, current, acc) do
    split(rest, <<current::binary, byte>>, acc)
  end

  defp split(<<>>, current, acc), do: {Enum.reverse(acc), current}

  defp verify_crc(bytes) when byte_size(bytes) >= 4 do
    size = byte_size(bytes) - 4
    <<payload::binary-size(size), crc::unsigned-big-32>> = bytes
    if :erlang.crc32(payload) == crc, do: [payload], else: []
  end

  defp verify_crc(_too_short), do: []

  defp cobs_encode(<<@delimiter, rest::binary>>, run, acc) do
    cobs_encode(rest, <<>>, <<acc::binary, byte_size(run) + 1, run::binary>>)
  end

  defp cobs_encode(<<byte, rest::binary>>, run, acc) when byte_size(run) == @max_run - 1 do
    cobs_encode(rest, <<>>, <<acc::binary, 0xFF, run::binary, byte>>)
  end

  defp cobs_encode(<<byte, rest::binary>>, run, acc) do
    cobs_encode(rest, <<run::binary, byte>>, acc)
  end

  defp cobs_encode(<<>>, run, acc), do: <<acc::binary, byte_size(run) + 1, run::binary>>

  defp cobs_decode(<<code, rest::binary>>, acc) do
    length = code - 1
    <<run::binary-size(length), tail::binary>> = rest
    acc = <<acc::binary, run::binary>>

    cond do
      tail == <<>> -> acc
      code == 0xFF -> cobs_decode(tail, acc)
      true -> cobs_decode(tail, <<acc::binary, @delimiter>>)
    end
  end
end
