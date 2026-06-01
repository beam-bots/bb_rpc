# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Framing.LengthPrefixTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Framing.LengthPrefix

  test "encode/1 prepends a 4-byte big-endian length" do
    assert LengthPrefix.encode("abc") == <<0, 0, 0, 3, "abc">>
  end

  test "decode/1 returns complete frames and the trailing partial as remainder" do
    buffer = LengthPrefix.encode("alpha") <> LengthPrefix.encode("beta") <> <<0, 0, 0, 9, "part">>
    assert {["alpha", "beta"], <<0, 0, 0, 9, "part">>} = LengthPrefix.decode(buffer)
  end

  test "a length header with no payload yet is left as remainder" do
    assert {[], <<0, 0, 0, 5>>} = LengthPrefix.decode(<<0, 0, 0, 5>>)
  end

  test "round-trips arbitrary payloads" do
    payload = :crypto.strong_rand_bytes(500)
    assert {[^payload], <<>>} = LengthPrefix.decode(LengthPrefix.encode(payload))
  end
end
