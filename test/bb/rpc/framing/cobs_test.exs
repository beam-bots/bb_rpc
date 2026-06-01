# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Framing.CobsTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Framing.Cobs

  describe "golden UART frames (COBS + CRC-32, wire-format stability)" do
    # frame = COBS(payload <> <<crc32(payload)::big-32>>) <> 0x00.
    # If any of these change, the UART wire format has changed — bump the spec.
    test "fixed framings" do
      vectors = [
        {<<>>, "010101010100"},
        {<<0x11, 0x22, 0x00, 0x33>>, "03112206334df81c7e00"},
        {"param.get", "0e706172616d2e6765749181f63000"}
      ]

      for {payload, hex} <- vectors do
        assert Cobs.encode(payload) == Base.decode16!(hex, case: :lower)
      end
    end
  end

  describe "round-trip" do
    test "arbitrary payloads survive encode/decode, including long zero-free runs" do
      payloads = [
        <<>>,
        <<0>>,
        :binary.copy(<<0xAB>>, 300),
        :binary.copy(<<0>>, 5),
        :crypto.strong_rand_bytes(1000)
      ]

      for payload <- payloads do
        assert {[^payload], <<>>} = Cobs.decode(Cobs.encode(payload))
      end
    end
  end

  describe "decode/1 framing" do
    test "splits multiple frames and returns the trailing partial as remainder" do
      buffer = Cobs.encode("alpha") <> Cobs.encode("beta") <> "incomplete-no-delimiter"
      assert {["alpha", "beta"], "incomplete-no-delimiter"} = Cobs.decode(buffer)
    end

    test "a frame that fails to destuff is dropped, not raised" do
      good = Cobs.encode("good")
      corrupt = <<0x05, 0x11, 0x00>>
      assert {["good", "good"], <<>>} = Cobs.decode(good <> corrupt <> good)
    end

    test "a frame whose CRC fails is dropped" do
      <<prefix::binary-size(2), byte, suffix::binary>> = Cobs.encode("telemetry")
      corrupted = <<prefix::binary, Bitwise.bxor(byte, 0xFF), suffix::binary>>
      assert {[], <<>>} = Cobs.decode(corrupted)
    end
  end
end
