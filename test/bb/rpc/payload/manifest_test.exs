# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Payload.ManifestTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Payload.Manifest
  alias TestPayloads.{Health, Limit, Pose, Reading, Untyped}

  defp entry(manifest, type_name), do: Enum.find(manifest, &(&1["type_name"] == type_name))
  defp field(fields, name), do: Enum.find(fields, &(&1["name"] == name))

  test "always includes the core math types as packed entries" do
    manifest = Manifest.build()

    assert %{"kind" => "packed", "count" => 3} = entry(manifest, "geometry.vec3")
    assert %{"kind" => "packed", "count" => 36} = entry(manifest, "geometry.covariance6")
  end

  test "describes the BB.Message envelope" do
    fields = entry(Manifest.build(), "bb.message")["fields"]

    assert %{"name" => "frame_id", "type" => "atom"} =
             Enum.find(fields, &(&1["name"] == "frame_id"))

    assert %{"name" => "payload", "type" => "payload"} =
             Enum.find(fields, &(&1["name"] == "payload"))
  end

  test "derives a payload's fields from its schema, mapping math fields to refs" do
    pose = entry(Manifest.build([Pose]), "test.pose")

    assert pose["kind"] == "map"

    assert [
             %{"name" => "position", "type" => %{"ref" => "geometry.vec3"}, "optional" => false},
             %{"name" => "orientation", "type" => %{"ref" => "geometry.quaternion"}}
           ] = pose["fields"]
  end

  test "maps scalar and math-ref field types" do
    fields = entry(Manifest.build([Reading]), "test.reading")["fields"]

    assert %{"type" => %{"ref" => "geometry.vec3"}} = field(fields, "position")
    assert %{"type" => "string"} = field(fields, "label")
  end

  test "rejects :any fields" do
    assert_raise ArgumentError, ~r/:any/, fn -> Manifest.build([Untyped]) end
  end

  test "collapses {:or, [X, nil]} to an optional X, and maps enums and struct refs" do
    fields = entry(Manifest.build([Limit, Health]), "test.health")["fields"]

    assert %{"type" => %{"enum" => ["ok", "degraded", "critical"]}, "optional" => false} =
             field(fields, "state")

    assert %{"type" => "f64", "optional" => true} = field(fields, "temperature")
    assert %{"type" => %{"ref" => "test.limit"}, "optional" => false} = field(fields, "limit")
  end

  test "to_json/1 emits valid JSON that round-trips to the manifest" do
    manifest = Manifest.build([Pose, Reading])
    assert JSON.decode!(Manifest.to_json(manifest)) == manifest
  end
end
