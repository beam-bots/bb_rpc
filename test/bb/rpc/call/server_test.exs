# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Call.ServerTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Call.Server
  alias TestHandlers.{Boom, ParamGet, Subscribe}

  defp start(module, command, params, id \\ 1) do
    Server.start_link(
      connection: self(),
      id: id,
      module: module,
      command: command,
      params: params
    )
  end

  describe "unary calls" do
    test "a successful call emits a terminal ok and the process exits" do
      {:ok, pid} = start(ParamGet, "param.get", [[:motion, :max_speed]])
      ref = Process.monitor(pid)

      assert_receive {:bb_rpc_send, {:ok, 1, {:value, [:motion, :max_speed]}}}
      assert_receive {:DOWN, ^ref, :process, ^pid, reason}
      assert reason in [:normal, :noproc]
    end

    test "a handler error becomes a terminal error" do
      {:ok, _pid} = start(Boom, "boom", [])
      assert_receive {:bb_rpc_send, {:error, 1, {-32_000, "boom", %{detail: true}}}}
    end

    test "invalid arguments are rejected with -32602 and the handler never starts" do
      assert :ignore = start(ParamGet, "param.get", [])
      assert_receive {:bb_rpc_send, {:error, 1, {-32_602, message, nil}}}
      assert message =~ "required :path option not found"
    end

    test "too many arguments are rejected with -32602" do
      assert :ignore = start(Boom, "boom", [:extra])
      assert_receive {:bb_rpc_send, {:error, 1, {-32_602, message, nil}}}
      assert message =~ "too many arguments"
    end
  end

  describe "streaming calls" do
    test "ack is partial seq 0, items increment seq, cancel closes with terminal ok" do
      {:ok, pid} = start(Subscribe, "sub", [:imu1])
      ref = Process.monitor(pid)

      assert_receive {:bb_rpc_send, {:partial, 1, 0, :ack}}

      send(pid, {:tick, "sample-1"})
      assert_receive {:bb_rpc_send, {:partial, 1, 1, "sample-1"}}

      send(pid, {:tick, "sample-2"})
      assert_receive {:bb_rpc_send, {:partial, 1, 2, "sample-2"}}

      Server.cancel(pid)
      assert_receive {:bb_rpc_send, {:ok, 1, nil}}
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    end

    test "registers under {connection, :in, id} so the connection can find it" do
      {:ok, pid} = start(Subscribe, "sub", [:imu1], 42)
      assert_receive {:bb_rpc_send, {:partial, 42, 0, :ack}}
      assert [{^pid, nil}] = Registry.lookup(BB.RPC.Registry, {self(), :in, 42})
    end
  end
end
