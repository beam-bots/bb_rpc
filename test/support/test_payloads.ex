# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule TestPayloads do
  @moduledoc "Stand-in for a third-party package adding a wire-exchangeable payload type."

  defmodule Reading do
    @moduledoc false
    defstruct [:position, :label]

    use BB.Message,
      schema: [
        position: [type: :any, required: true],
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
end
