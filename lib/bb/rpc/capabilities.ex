# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Capabilities do
  @moduledoc """
  Capabilities exchanged by the `$.hello` handshake.

  Each side advertises a protocol `version`, the maximum frame size it will
  accept (`max_frame`), and the typed-payload type-names it can decode (`tags`).
  They travel as a CBOR map `%{"version" => _, "max_frame" => _, "tags" => [_]}`
  — the single param of a `$.hello` call, echoed back as the peer's `ok` result.

  `negotiate/2` reduces the two ends to the safe common ground: the lower
  version, the smaller frame cap, and the type-names both understand. A peer can
  then avoid sending a payload the other can't decode, and cap its frames to what
  the other will accept.

  The handshake is optional: a closed point-to-point link whose ends are fixed at
  build time can skip it. See `BB.RPC.Connection.hello/2`.
  """

  @version 1

  @enforce_keys [:max_frame]
  defstruct version: @version, max_frame: nil, tags: []

  @type t :: %__MODULE__{
          version: non_neg_integer(),
          max_frame: pos_integer() | :infinity,
          tags: [String.t()]
        }

  @doc "The protocol version this implementation speaks."
  @spec version() :: non_neg_integer()
  def version, do: @version

  @doc "Local capabilities from the decodable type-names and an accepted frame cap."
  @spec local([String.t()], pos_integer()) :: t()
  def local(tags, max_frame) do
    %__MODULE__{version: @version, max_frame: max_frame, tags: Enum.sort(tags)}
  end

  @doc "Encode to the string-keyed wire map."
  @spec to_map(t()) :: %{String.t() => term()}
  def to_map(%__MODULE__{} = caps) do
    %{"version" => caps.version, "max_frame" => caps.max_frame, "tags" => caps.tags}
  end

  @doc "Decode from a received wire map; absent keys fall back to safe defaults."
  @spec from_map(map()) :: t()
  def from_map(map) when is_map(map) do
    %__MODULE__{
      version: Map.get(map, "version", @version),
      max_frame: Map.get(map, "max_frame", :infinity),
      tags: Map.get(map, "tags", [])
    }
  end

  @doc """
  Reduce local and remote capabilities to their safe common ground: the lower
  version, the smaller frame cap, and the type-names both ends understand.
  """
  @spec negotiate(t(), t()) :: t()
  def negotiate(%__MODULE__{} = local, %__MODULE__{} = remote) do
    %__MODULE__{
      version: min(local.version, remote.version),
      max_frame: min(local.max_frame, remote.max_frame),
      tags: common_tags(local.tags, remote.tags)
    }
  end

  defp common_tags(local, remote) do
    remote_set = MapSet.new(remote)
    local |> Enum.filter(&MapSet.member?(remote_set, &1)) |> Enum.sort()
  end
end
