# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.ConnectionTest do
  use ExUnit.Case, async: true

  alias BB.RPC.{Call, Connection}
  alias TestHandlers.{Count, Echo, Subscribe}

  setup do
    {:ok, link} = PairTransport.Link.start_link()

    {:ok, server} =
      Connection.start_link(
        transport: {PairTransport, link: link, side: :b},
        handlers: [Echo, Count, Subscribe]
      )

    {:ok, client} =
      Connection.start_link(transport: {PairTransport, link: link, side: :a}, handlers: [])

    %{client: client, server: server}
  end

  describe "unary calls" do
    test "a served call returns its result via await", %{client: client} do
      {:ok, call} = Connection.call(client, "echo", [42])
      assert {:ok, 42} = Call.await(call)
    end

    test "round-trips a structured argument", %{client: client} do
      {:ok, call} = Connection.call(client, "echo", [%{"path" => [1, 2, 3]}])
      assert {:ok, %{"path" => [1, 2, 3]}} = Call.await(call)
    end

    test "round-trips a typed payload (Vec3) to its native struct", %{client: client} do
      {:ok, call} = Connection.call(client, "echo", [BB.Math.Vec3.new(1.0, 0.0, -0.5)])
      assert {:ok, %BB.Math.Vec3{} = vec3} = Call.await(call)
      assert BB.Math.Vec3.to_list(vec3) == [1.0, 0.0, -0.5]
    end

    test "an unserved method is answered with -32601", %{client: client} do
      {:ok, call} = Connection.call(client, "nope", [])
      assert {:error, {-32_601, "method not found", nil}} = Call.await(call)
    end

    test "invalid params are answered with -32602", %{client: client} do
      {:ok, call} = Connection.call(client, "echo", [1, 2])
      assert {:error, {-32_602, _message, nil}} = Call.await(call)
    end
  end

  describe "streaming calls" do
    test "partials arrive in order with seq, then a terminal", %{client: client} do
      {:ok, call} = Connection.call(client, "count", [])
      assert_receive {^call, {:partial, 0, 1}}
      assert_receive {^call, {:partial, 1, 2}}
      assert_receive {^call, {:partial, 2, 3}}
      assert_receive {^call, {:closed, {:ok, "done"}}}
    end

    test "subscribe, then client cancel closes the stream", %{client: client} do
      {:ok, call} = Connection.call(client, "sub", [:imu1])
      assert_receive {^call, {:partial, 0, :ack}}

      :ok = Call.cancel(call)
      assert_receive {^call, {:closed, {:ok, nil}}}
    end
  end

  describe "peer symmetry" do
    test "the server can call the client, which serves nothing and -32601s", %{server: server} do
      {:ok, call} = Connection.call(server, "anything", [])
      assert {:error, {-32_601, "method not found", nil}} = Call.await(call)
    end
  end
end
