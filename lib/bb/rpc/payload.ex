# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defprotocol BB.RPC.Payload do
  @moduledoc """
  How a struct serialises as a typed payload on the wire.

  A typed payload travels as `tag(T, [type_name, value])`. This protocol is the
  **encode** half: it gives a struct a stable `type_name` (a language-neutral
  string like `"geometry.vec3"` or `"bb.sensor.imu"`) and a CBOR-friendly
  `value` (a map of named fields, or packed bytes for the fixed math types).
  `BB.RPC.Typed` walks the value recursively, so a payload whose fields are
  themselves typed values (e.g. an `Imu` holding a `Quaternion`) just works.

  Decoding is the inverse, keyed by `type_name` through a
  `BB.RPC.Payload.Registry` (a protocol can't dispatch on a wire string).

  A package adds a payload type by implementing this protocol for its struct and
  registering a decoder. For a struct built with `use BB.Message`, both sides are
  one-liners over its schema:

      defimpl BB.RPC.Payload, for: MyApp.Reading do
        def type_name(_), do: "myapp.reading"
        def to_cbor(reading), do: BB.RPC.Payload.Schema.to_map(reading)
      end

  `bb`'s own types (`BB.Math.*`, `BB.Message`) can't implement a `bb_rpc`
  protocol (that would be a circular dependency), so `bb_rpc` provides their
  impls and decoders here.
  """

  @fallback_to_any false

  @doc "The stable, language-neutral wire name for this payload."
  @spec type_name(t()) :: String.t()
  def type_name(value)

  @doc "The payload's CBOR-friendly value (a map of fields, or packed bytes)."
  @spec to_cbor(t()) :: term()
  def to_cbor(value)
end

defmodule BB.RPC.Payload.Schema do
  @moduledoc """
  Derive a payload's wire shape from its `BB.Message` schema, so map-shaped
  payloads need no hand-written codec.
  """

  @doc "Field names of a `use BB.Message` payload, in declaration order."
  @spec fields(module()) :: [atom()]
  def fields(module), do: module.schema().schema |> Keyword.keys()

  @doc "Encode a payload struct to a string-keyed map (values left for `BB.RPC.Typed`)."
  @spec to_map(struct()) :: %{String.t() => term()}
  def to_map(%module{} = struct) do
    Map.new(fields(module), fn key -> {Atom.to_string(key), Map.get(struct, key)} end)
  end

  @doc "Rebuild a payload struct from an (already-decoded) string-keyed map."
  @spec to_struct(map(), module()) :: struct()
  def to_struct(map, module) when is_map(map) do
    struct(
      module,
      Map.new(fields(module), fn key -> {key, Map.get(map, Atom.to_string(key))} end)
    )
  end
end

defmodule BB.RPC.Payload.Math do
  @moduledoc false
  # Packed little-endian f64, shared by the fixed-shape geometry types.

  @spec bytes([float()]) :: CBOR.Tag.t()
  def bytes(floats) do
    packed = for value <- floats, into: <<>>, do: <<value::little-float-64>>
    %CBOR.Tag{tag: :bytes, value: packed}
  end

  @spec floats(binary()) :: [float()]
  def floats(bytes), do: for(<<value::little-float-64 <- bytes>>, do: value)
end

defimpl BB.RPC.Payload, for: BB.Math.Vec3 do
  def type_name(_vec3), do: "geometry.vec3"
  def to_cbor(vec3), do: BB.RPC.Payload.Math.bytes(BB.Math.Vec3.to_list(vec3))
end

defimpl BB.RPC.Payload, for: BB.Math.Quaternion do
  def type_name(_quaternion), do: "geometry.quaternion"
  def to_cbor(quaternion), do: BB.RPC.Payload.Math.bytes(BB.Math.Quaternion.to_list(quaternion))
end

defimpl BB.RPC.Payload, for: BB.Message do
  def type_name(_message), do: "bb.message"

  def to_cbor(message) do
    %{
      "monotonic_time" => message.monotonic_time,
      "wall_time" => message.wall_time,
      "frame_id" => message.frame_id,
      "payload" => message.payload
    }
  end
end

defmodule BB.RPC.Payload.Registry do
  @moduledoc """
  Maps wire `type_name`s to decoders, built per connection from the `bb_rpc`
  core types plus any payload modules a connection is configured with.

  A decoder receives the already-recursively-decoded value (see `BB.RPC.Typed`)
  and returns the native struct. A configured payload module must export
  `type_name/0` and `from_cbor/1`.
  """

  alias BB.Math.{Quaternion, Vec3}
  alias BB.RPC.Payload.Math

  @type decoder :: (term() -> struct())
  @type t :: %{String.t() => decoder()}

  @doc "Decoders for the `bb_rpc` core types (math + `BB.Message`)."
  @spec core() :: t()
  def core do
    %{
      "geometry.vec3" => fn bytes -> Vec3.from_list(Math.floats(bytes)) end,
      "geometry.quaternion" => fn bytes -> Quaternion.from_list(Math.floats(bytes)) end,
      "bb.message" => &decode_message/1
    }
  end

  @doc "Build a registry: the core decoders merged with the given payload modules'."
  @spec build([module()]) :: t()
  def build(payloads \\ []) do
    Map.merge(
      core(),
      Map.new(payloads, fn module -> {module.type_name(), &module.from_cbor/1} end)
    )
  end

  defp decode_message(map) do
    %BB.Message{
      monotonic_time: map["monotonic_time"],
      wall_time: map["wall_time"],
      frame_id: map["frame_id"],
      payload: map["payload"]
    }
  end
end
