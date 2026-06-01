# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.TypedTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Typed
  alias BB.RPC.Typed.Value

  defp roundtrip(term), do: term |> Typed.to_cbor() |> CBOR.encode() |> decode()

  defp decode(binary) do
    {:ok, decoded, ""} = CBOR.decode(binary)
    Typed.from_cbor(decoded)
  end

  describe "atom tag" do
    test "an atom round-trips losslessly" do
      assert roundtrip(:base_link) == :base_link
    end

    test "atoms nested in lists and maps round-trip" do
      assert roundtrip([:motion, %{frame_id: :odom}]) == [:motion, %{frame_id: :odom}]
    end

    test "nil, true and false stay native CBOR primitives, not atom tags" do
      assert roundtrip(nil) == nil
      assert roundtrip(true) == true
      assert roundtrip(false) == false
    end

    test "an unknown atom name decodes to the plain string (never to_atom)" do
      tag = %CBOR.Tag{tag: Typed.atom_tag(), value: "definitely_not_an_existing_atom_zzz"}
      assert decode(CBOR.encode(tag)) == "definitely_not_an_existing_atom_zzz"
    end
  end

  describe "typed-payload tag — fixed math types" do
    test "vec3 packs to a 24-byte little-endian f64 string and round-trips" do
      value = %Value{type: "geometry.vec3", value: [1.0, 2.0, 3.0]}
      encoded = Typed.to_cbor(value) |> CBOR.encode()

      assert %CBOR.Tag{tag: tag, value: ["geometry.vec3", %CBOR.Tag{tag: :bytes, value: packed}]} =
               elem(CBOR.decode(encoded), 1)

      assert tag == Typed.typed_tag()
      assert byte_size(packed) == 24
      assert packed == <<1.0::little-float-64, 2.0::little-float-64, 3.0::little-float-64>>
      assert roundtrip(value) == value
    end

    test "every registered math type round-trips at its declared arity" do
      for {type, count} <- Typed.math_types() do
        value = %Value{type: type, value: Enum.map(1..count, &(&1 / 1))}
        assert roundtrip(value) == value
      end
    end
  end

  describe "typed-payload tag — generic types" do
    test "an unregistered type passes its value through and decodes to a Value" do
      value = %Value{type: "geometry.pose", value: %{"x" => 1.0, "label" => "home"}}
      assert roundtrip(value) == value
    end
  end

  describe "unknown tags" do
    test "pass through untouched as CBOR.Tag" do
      tag = %CBOR.Tag{tag: 4242, value: "stranger"}
      assert decode(CBOR.encode(tag)) == tag
    end
  end
end
