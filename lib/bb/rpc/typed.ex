# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Typed do
  @moduledoc """
  Typed-payload and atom CBOR tags — the extensibility layer.

  Two reserved CBOR tags carry richer-than-CBOR information through the
  envelope:

  - the **typed-payload tag** wraps `[type_name, value]`, where `type_name` is a
    stable text string resolved through a registry. Registered fixed-shape math
    types (`geometry.vec3`, …) encode as a packed little-endian `f64` byte
    string; unregistered types pass their value through untouched and decode to
    a generic `#{inspect(__MODULE__)}.Value`.
  - the **atom tag** wraps an atom's name as a text string, so an Elixir atom
    survives a round-trip losslessly. Other languages read it transparently as a
    string and never emit it.

  Atom safety: decoding resolves names with `String.to_existing_atom/1`, falling
  back to the plain string when no such atom exists. `String.to_atom/1` is never
  called on wire data.

  > #### Provisional tag numbers {: .warning}
  >
  > The concrete tag numbers below are placeholders in the CBOR First-Come
  > First-Served range (≥ 32768) for this spike. Open Question 1 in the proposal
  > settles the final values and whether they are IANA-registered.
  """

  @typed_tag 0xBB00
  @atom_tag 0xBB01

  @math_types %{
    "geometry.vec3" => 3,
    "geometry.quaternion" => 4,
    "geometry.transform" => 16,
    "geometry.covariance3" => 9,
    "geometry.covariance6" => 36
  }

  defmodule Value do
    @moduledoc """
    A typed payload: a `type` name plus its native `value`.

    For a registered math type, `value` is a list of floats in the type's fixed
    element order (quaternion is WXYZ, matrices are row-major). For any other
    type, `value` is whatever the payload decoded to (typically a map).
    """
    defstruct [:type, :value]

    @type t :: %__MODULE__{type: String.t(), value: term()}
  end

  @doc "The reserved tag number for typed payloads."
  @spec typed_tag() :: pos_integer()
  def typed_tag, do: @typed_tag

  @doc "The reserved tag number for atoms."
  @spec atom_tag() :: pos_integer()
  def atom_tag, do: @atom_tag

  @doc "The registered fixed-shape math types and their element counts."
  @spec math_types() :: %{String.t() => pos_integer()}
  def math_types, do: @math_types

  @doc """
  Convert an Elixir term into a CBOR-encodable term.

  Atoms become atom tags, `#{inspect(__MODULE__)}.Value` structs become typed
  payloads, and lists and plain maps are walked recursively. Everything else —
  numbers, strings, `CBOR.Tag` structs already produced by a caller — passes
  through unchanged.
  """
  @spec to_cbor(term()) :: term()
  def to_cbor(%Value{type: type, value: value}) do
    %CBOR.Tag{tag: @typed_tag, value: [type, encode_value(type, value)]}
  end

  def to_cbor(%CBOR.Tag{} = tag), do: tag

  def to_cbor(atom) when is_atom(atom) and atom not in [nil, true, false] do
    %CBOR.Tag{tag: @atom_tag, value: Atom.to_string(atom)}
  end

  def to_cbor(list) when is_list(list), do: Enum.map(list, &to_cbor/1)

  def to_cbor(%_{} = struct), do: struct

  def to_cbor(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_cbor(key), to_cbor(value)} end)
  end

  def to_cbor(other), do: other

  @doc """
  Convert a CBOR-decoded term back into a native Elixir term.

  The inverse of `to_cbor/1`: atom tags resolve to existing atoms (falling back
  to the string), typed-payload tags become `#{inspect(__MODULE__)}.Value`
  structs, byte strings unwrap to binaries, and unknown tags pass through as
  `CBOR.Tag` structs.
  """
  @spec from_cbor(term()) :: term()
  def from_cbor(%CBOR.Tag{tag: @atom_tag, value: name}) when is_binary(name) do
    to_existing_atom(name)
  end

  def from_cbor(%CBOR.Tag{tag: @typed_tag, value: [type, payload]}) when is_binary(type) do
    %Value{type: type, value: decode_value(type, payload)}
  end

  def from_cbor(%CBOR.Tag{tag: :bytes, value: bytes}), do: bytes

  def from_cbor(%CBOR.Tag{} = tag), do: tag

  def from_cbor(list) when is_list(list), do: Enum.map(list, &from_cbor/1)

  def from_cbor(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {from_cbor(key), from_cbor(value)} end)
  end

  def from_cbor(other), do: other

  defp encode_value(type, values) do
    case Map.fetch(@math_types, type) do
      {:ok, count} -> pack_floats(values, count)
      :error -> to_cbor(values)
    end
  end

  defp decode_value(type, %CBOR.Tag{tag: :bytes, value: bytes}) do
    case Map.fetch(@math_types, type) do
      {:ok, count} -> unpack_floats(bytes, count)
      :error -> bytes
    end
  end

  defp decode_value(_type, payload), do: from_cbor(payload)

  defp pack_floats(values, count) when is_list(values) and length(values) == count do
    bytes = for value <- values, into: <<>>, do: <<value::little-float-64>>
    %CBOR.Tag{tag: :bytes, value: bytes}
  end

  defp unpack_floats(bytes, count) when byte_size(bytes) == count * 8 do
    for <<value::little-float-64 <- bytes>>, do: value
  end

  defp to_existing_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> name
  end
end
