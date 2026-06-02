# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.TypedTest do
  use ExUnit.Case, async: true

  alias BB.Math.Vec3
  alias BB.RPC.Payload.Registry
  alias BB.RPC.Typed
  alias BB.RPC.Typed.Value
  alias TestPayloads.Reading

  # Reference these atoms so String.to_existing_atom/1 resolves them on decode.
  @frame :base
  @segment :motion

  defp roundtrip(term, registry \\ %{}) do
    {:ok, decoded, ""} = term |> Typed.to_cbor() |> CBOR.encode() |> CBOR.decode()
    Typed.from_cbor(decoded, registry)
  end

  describe "atoms" do
    test "round-trip losslessly, nested in lists and maps" do
      assert roundtrip([@segment, %{frame_id: @frame}]) == [@segment, %{frame_id: @frame}]
    end

    test "nil/true/false stay native primitives" do
      assert roundtrip([nil, true, false]) == [nil, true, false]
    end

    test "an unknown atom name decodes to the plain string" do
      tag = %CBOR.Tag{tag: Typed.atom_tag(), value: "definitely_not_an_atom_zzz"}
      {:ok, decoded, ""} = tag |> CBOR.encode() |> CBOR.decode()
      assert Typed.from_cbor(decoded) == "definitely_not_an_atom_zzz"
    end
  end

  describe "core math payloads" do
    test "a Vec3 packs to little-endian f64 and round-trips" do
      vec3 = Vec3.new(1.0, 2.0, 3.0)
      decoded = roundtrip(vec3, Registry.core())
      assert %Vec3{} = decoded
      assert Vec3.to_list(decoded) == [1.0, 2.0, 3.0]
    end
  end

  describe "third-party payloads (the extension point)" do
    test "a registered payload with a nested math field round-trips" do
      registry = Registry.build([Reading])
      reading = %Reading{position: Vec3.new(1.0, 0.0, -0.5), label: "tcp"}

      decoded = roundtrip(reading, registry)
      assert %Reading{label: "tcp", position: %Vec3{} = position} = decoded
      assert Vec3.to_list(position) == [1.0, 0.0, -0.5]
    end

    test "an unregistered type decodes to a generic Value" do
      registry = Registry.core()
      reading = %Reading{position: Vec3.new(0.0, 0.0, 0.0), label: "x"}

      assert %Value{type: "test.reading", value: %{"label" => "x"}} = roundtrip(reading, registry)
    end
  end

  describe "BB.Message envelope" do
    test "a full message round-trips, payload and frame_id included" do
      message = BB.Message.new!(Reading, @frame, position: Vec3.new(2.0, 0.0, 0.0), label: "imu")
      registry = Registry.build([Reading])

      assert %BB.Message{frame_id: :base, payload: %Reading{label: "imu", position: %Vec3{}}} =
               roundtrip(message, registry)
    end
  end
end
