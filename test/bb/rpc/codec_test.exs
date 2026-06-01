# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.CodecTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Codec

  defp roundtrip(message) do
    assert {:ok, decoded, ""} = message |> Codec.encode() |> Codec.decode()
    decoded
  end

  describe "round-trips every opcode" do
    test "call" do
      message = {:call, 123, "param.get", [["motion", "max_speed"]]}
      assert roundtrip(message) == message
    end

    test "ok" do
      message = {:ok, 123, nil}
      assert roundtrip(message) == message
    end

    test "error" do
      message = {:error, 7, {-32601, "method not found", nil}}
      assert roundtrip(message) == message
    end

    test "partial" do
      message = {:partial, 123, 5, "imu-sample"}
      assert roundtrip(message) == message
    end

    test "cancel" do
      message = {:cancel, 123}
      assert roundtrip(message) == message
    end

    test "notification" do
      message = {:notification, "param.changed", [["motion", "max_speed"], 1.5]}
      assert roundtrip(message) == message
    end
  end

  describe "golden wire vectors (wire-format stability)" do
    # If any of these change, the wire format has changed — bump the spec.
    test "fixed opcode encodings" do
      vectors = [
        {{:call, 123, "param.get", [["motion", "max_speed"]]},
         "8400187b69706172616d2e6765748182666d6f74696f6e696d61785f7370656564"},
        {{:ok, 123, nil}, "8301187bf6"},
        {{:error, 7, {-32601, "method not found", nil}},
         "83020783397f58706d6574686f64206e6f7420666f756e64f6"},
        {{:partial, 123, 0, "ok"}, "8403187b00626f6b"},
        {{:cancel, 123}, "8204187b"}
      ]

      for {message, hex} <- vectors do
        assert Codec.encode(message) == Base.decode16!(hex, case: :lower)
      end
    end
  end

  describe "the subscribe-and-stream sequence from the proposal" do
    test "ack is partial seq 0, items follow, terminal ok closes" do
      wire = [
        {:call, 123, "pubsub.subscribe", [["sensor", "imu1"]]},
        {:partial, 123, 0, "ok"},
        {:partial, 123, 1, "sample-1"},
        {:partial, 123, 2, "sample-2"},
        {:cancel, 123},
        {:ok, 123, nil}
      ]

      for message <- wire do
        assert roundtrip(message) == message
      end
    end
  end

  describe "decode/1 errors" do
    test "malformed CBOR is a parse error" do
      assert {:error, :parse_error} = Codec.decode(<<0xFF, 0xFF, 0xFF>>)
    end

    test "a well-formed but invalid envelope is an invalid request" do
      assert {:error, :invalid_request} = Codec.decode(CBOR.encode([99, "nope"]))
    end

    test "returns trailing bytes after a complete message" do
      framed = Codec.encode({:cancel, 1}) <> <<0xAB, 0xCD>>
      assert {:ok, {:cancel, 1}, <<0xAB, 0xCD>>} = Codec.decode(framed)
    end
  end
end
