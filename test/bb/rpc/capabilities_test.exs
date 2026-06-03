# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.CapabilitiesTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Capabilities

  test "local/2 sorts the advertised tags" do
    caps = Capabilities.local(["geometry.vec3", "bb.message"], 4096)
    assert caps.tags == ["bb.message", "geometry.vec3"]
    assert caps.max_frame == 4096
    assert caps.version == Capabilities.version()
  end

  test "to_map/1 and from_map/1 round-trip through the wire shape" do
    caps = Capabilities.local(["bb.message"], 4096)
    assert caps == Capabilities.from_map(Capabilities.to_map(caps))
  end

  test "from_map/1 falls back to safe defaults for absent keys" do
    caps = Capabilities.from_map(%{})
    assert caps.version == Capabilities.version()
    assert caps.max_frame == :infinity
    assert caps.tags == []
  end

  test "negotiate/2 takes the lower version, smaller frame, and shared tags" do
    local = %Capabilities{version: 1, max_frame: 8192, tags: ["bb.message", "geometry.vec3"]}
    remote = %Capabilities{version: 2, max_frame: 4096, tags: ["geometry.vec3", "geometry.quaternion"]}

    assert Capabilities.negotiate(local, remote) == %Capabilities{
             version: 1,
             max_frame: 4096,
             tags: ["geometry.vec3"]
           }
  end
end
