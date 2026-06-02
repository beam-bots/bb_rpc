# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Typed do
  @moduledoc """
  Typed-payload and atom CBOR tags — the recursion engine for extensibility.

  Two reserved CBOR tags carry richer-than-CBOR information through the envelope:

  - the **typed-payload tag** wraps `[type_name, value]`. Any struct with a
    `BB.RPC.Payload` implementation encodes as one (recursively, so a payload's
    typed fields nest); decoding looks `type_name` up in a
    `BB.RPC.Payload.Registry` and falls back to a generic `#{inspect(__MODULE__)}.Value`
    for unknown names.
  - the **atom tag** wraps an atom's name as text, so Elixir atoms survive a
    round-trip. Other languages read it as a plain string and never emit it.

  Atom safety: decoding resolves names with `String.to_existing_atom/1`, falling
  back to the plain string. `String.to_atom/1` is never called on wire data.

  > #### Provisional tag numbers {: .warning}
  >
  > `0xBB00`/`0xBB01` are placeholders in the CBOR First-Come First-Served range
  > (≥ 32768) for this spike; Open Question 1 settles the final values.
  """

  @typed_tag 0xBB00
  @atom_tag 0xBB01

  defmodule Value do
    @moduledoc "A typed payload whose `type` name has no registered decoder; round-trips as-is."
    defstruct [:type, :value]

    @type t :: %__MODULE__{type: String.t(), value: term()}
  end

  defimpl BB.RPC.Payload, for: Value do
    def type_name(%{type: type}), do: type
    def to_cbor(%{value: value}), do: value
  end

  @doc "The reserved tag number for typed payloads."
  @spec typed_tag() :: pos_integer()
  def typed_tag, do: @typed_tag

  @doc "The reserved tag number for atoms."
  @spec atom_tag() :: pos_integer()
  def atom_tag, do: @atom_tag

  @doc """
  Convert an Elixir term into a CBOR-encodable term.

  Atoms become atom tags; structs with a `BB.RPC.Payload` implementation become
  typed payloads (their value walked recursively); lists and plain maps recurse;
  everything else passes through.
  """
  @spec to_cbor(term()) :: term()
  def to_cbor(%CBOR.Tag{} = tag), do: tag

  def to_cbor(atom) when is_atom(atom) and atom not in [nil, true, false] do
    %CBOR.Tag{tag: @atom_tag, value: Atom.to_string(atom)}
  end

  def to_cbor(list) when is_list(list), do: Enum.map(list, &to_cbor/1)

  def to_cbor(%_{} = struct) do
    case BB.RPC.Payload.impl_for(struct) do
      nil ->
        struct

      _impl ->
        %CBOR.Tag{
          tag: @typed_tag,
          value: [BB.RPC.Payload.type_name(struct), to_cbor(BB.RPC.Payload.to_cbor(struct))]
        }
    end
  end

  def to_cbor(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_cbor(key), to_cbor(value)} end)
  end

  def to_cbor(other), do: other

  @doc """
  Convert a CBOR-decoded term back into a native Elixir term.

  `registry` (a `BB.RPC.Payload.Registry`) maps typed-payload names to decoders;
  unknown names become a `#{inspect(__MODULE__)}.Value`. With the default empty
  registry, typed payloads all decode to `Value` (atoms and built-ins still
  resolve normally).
  """
  @spec from_cbor(term(), BB.RPC.Payload.Registry.t()) :: term()
  def from_cbor(term, registry \\ %{})

  def from_cbor(%CBOR.Tag{tag: @atom_tag, value: name}, _registry) when is_binary(name) do
    to_existing_atom(name)
  end

  def from_cbor(%CBOR.Tag{tag: @typed_tag, value: [type, payload]}, registry)
      when is_binary(type) do
    decoded = from_cbor(payload, registry)

    case Map.get(registry, type) do
      nil -> %Value{type: type, value: decoded}
      decoder -> decoder.(decoded)
    end
  end

  def from_cbor(%CBOR.Tag{tag: :bytes, value: bytes}, _registry), do: bytes

  def from_cbor(%CBOR.Tag{} = tag, _registry), do: tag

  def from_cbor(list, registry) when is_list(list) do
    Enum.map(list, &from_cbor(&1, registry))
  end

  def from_cbor(map, registry) when is_map(map) do
    Map.new(map, fn {key, value} -> {from_cbor(key, registry), from_cbor(value, registry)} end)
  end

  def from_cbor(other, _registry), do: other

  defp to_existing_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> name
  end
end
