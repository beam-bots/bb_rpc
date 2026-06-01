# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.BridgeTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  alias BB.RPC.{Bridge, Connection}
  alias BB.RPC.Bridge.ParamValue

  # The bridge re-publishes remote changes under bridge_path ++ [param]; reference
  # the atoms here so the param-id strings resolve via String.to_existing_atom/1.
  @bridge_path [:remote]
  @speed :speed

  setup do
    start_supervised!(TestRobot)
    {:ok, link} = PairTransport.Link.start_link()

    {:ok, _peer} =
      Connection.start_link(
        transport: {PairTransport, link: link, side: :b},
        handlers: RemoteHandlers.all()
      )

    {:ok, bridge} =
      Bridge.start_link(
        bb: %{robot: TestRobot, path: @bridge_path},
        transport: {PairTransport, link: link, side: :a}
      )

    %{bridge: bridge}
  end

  test "list_remote returns the peer's params with derived paths", %{bridge: bridge} do
    assert {:ok, params} = GenServer.call(bridge, :list_remote)

    assert %{id: "speed", value: 1.0, path: [:remote, :speed]} =
             Enum.find(params, &(&1.id == "speed"))

    assert %{id: "gain", value: 0.5, path: [:remote, :gain]} =
             Enum.find(params, &(&1.id == "gain"))
  end

  test "get_remote reads a value, and surfaces a remote error", %{bridge: bridge} do
    assert {:ok, 1.0} = GenServer.call(bridge, {:get_remote, "speed"})

    assert {:error, {-32_602, "no such param", nil}} =
             GenServer.call(bridge, {:get_remote, "nope"})
  end

  test "set_remote writes a value", %{bridge: bridge} do
    assert :ok = GenServer.call(bridge, {:set_remote, "speed", 2.0})
  end

  test "subscribe_remote forwards remote changes into local PubSub", %{bridge: bridge} do
    {:ok, _} = BB.PubSub.subscribe(TestRobot, @bridge_path ++ [@speed])

    assert :ok = GenServer.call(bridge, {:subscribe_remote, "speed"})

    assert_receive {:bb, [:remote, :speed], %BB.Message{payload: %ParamValue{value: 1.0}}}
    assert_receive {:bb, [:remote, :speed], %BB.Message{payload: %ParamValue{value: 2.0}}}
  end
end
