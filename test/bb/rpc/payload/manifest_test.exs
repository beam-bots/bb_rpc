# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Payload.ManifestTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Payload.Manifest
  alias TestPayloads.{Pose, Reading}

  defp entry(manifest, type_name), do: Enum.find(manifest, &(&1["type_name"] == type_name))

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

  test "maps scalar and :any field types" do
    fields = entry(Manifest.build([Reading]), "test.reading")["fields"]

    assert %{"name" => "position", "type" => "any"} =
             Enum.find(fields, &(&1["name"] == "position"))

    assert %{"name" => "label", "type" => "string"} = Enum.find(fields, &(&1["name"] == "label"))
  end

  test "to_json/1 emits valid JSON that round-trips to the manifest" do
    manifest = Manifest.build([Pose, Reading])
    assert JSON.decode!(Manifest.to_json(manifest)) == manifest
  end
end
