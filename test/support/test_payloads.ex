# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule TestPayloads do
  @moduledoc "Stand-in for a third-party package adding a wire-exchangeable payload type."

  defmodule Reading do
    @moduledoc false
    import BB.Message.Option

    defstruct [:position, :label]

    use BB.Message,
      schema: [
        position: [type: vec3_type(), required: true],
        label: [type: :string, required: true]
      ]

    # The decode half (the protocol below is the encode half).
    def type_name, do: "test.reading"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Reading do
    def type_name(_reading), do: "test.reading"
    def to_cbor(reading), do: BB.RPC.Payload.Schema.to_map(reading)
  end

  defmodule Pose do
    @moduledoc false
    import BB.Message.Option

    defstruct [:position, :orientation]

    use BB.Message,
      schema: [
        position: [type: vec3_type(), required: true],
        orientation: [type: quaternion_type(), required: true]
      ]

    def type_name, do: "test.pose"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Pose do
    def type_name(_pose), do: "test.pose"
    def to_cbor(pose), do: BB.RPC.Payload.Schema.to_map(pose)
  end

  defmodule Sample do
    @moduledoc false
    defstruct [:label, :score, :note]

    use BB.Message,
      schema: [
        label: [type: :string, required: true],
        score: [type: :float, required: true],
        note: [type: :string]
      ]

    def type_name, do: "test.sample"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Sample do
    def type_name(_sample), do: "test.sample"
    def to_cbor(sample), do: BB.RPC.Payload.Schema.to_map(sample)
  end

  defmodule Scan do
    @moduledoc false
    defstruct [:ranges, :frame]

    use BB.Message,
      schema: [
        ranges: [type: {:list, :float}, required: true],
        frame: [type: :string, required: true]
      ]

    def type_name, do: "test.scan"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Scan do
    def type_name(_scan), do: "test.scan"
    def to_cbor(scan), do: BB.RPC.Payload.Schema.to_map(scan)
  end

  defmodule Event do
    @moduledoc false
    defstruct [:kind, :seq]

    use BB.Message,
      schema: [
        kind: [type: :atom, required: true],
        seq: [type: :integer, required: true]
      ]

    def type_name, do: "test.event"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Event do
    def type_name(_event), do: "test.event"
    def to_cbor(event), do: BB.RPC.Payload.Schema.to_map(event)
  end

  defmodule Limit do
    @moduledoc false
    defstruct [:lower, :upper]

    use BB.Message,
      schema: [
        lower: [type: :float, required: true],
        upper: [type: :float, required: true]
      ]

    def type_name, do: "test.limit"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Limit do
    def type_name(_limit), do: "test.limit"
    def to_cbor(limit), do: BB.RPC.Payload.Schema.to_map(limit)
  end

  defmodule Health do
    @moduledoc false
    defstruct [:state, :temperature, :limit]

    use BB.Message,
      schema: [
        state: [type: {:in, [:ok, :degraded, :critical]}, required: true],
        temperature: [type: {:or, [:float, nil]}, required: true],
        limit: [type: {:struct, TestPayloads.Limit}, required: true]
      ]

    def type_name, do: "test.health"
    def from_cbor(map), do: BB.RPC.Payload.Schema.to_struct(map, __MODULE__)
  end

  defimpl BB.RPC.Payload, for: Health do
    def type_name(_health), do: "test.health"
    def to_cbor(health), do: BB.RPC.Payload.Schema.to_map(health)
  end

  defmodule Untyped do
    @moduledoc "Has an :any field; only reachable by the manifest's rejection test."
    defstruct [:blob]

    use BB.Message, schema: [blob: [type: :any, required: true]]

    def type_name, do: "test.untyped"
  end
end
