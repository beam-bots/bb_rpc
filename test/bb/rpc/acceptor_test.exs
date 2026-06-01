# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.AcceptorTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  alias BB.RPC.{Acceptor, Call, Connection}
  alias BB.RPC.Transport.Tcp
  alias TestHandlers.{Count, Echo}

  setup do
    {:ok, acceptor} = Acceptor.start_link(handlers: [Echo, Count])
    {:ok, port} = Acceptor.port(acceptor)
    {:ok, client} = Connection.start_link(transport: {Tcp, host: "localhost", port: port})
    %{client: client}
  end

  test "serves a unary call over an accepted connection", %{client: client} do
    {:ok, call} = Connection.call(client, "echo", [42])
    assert {:ok, 42} = Call.await(call)
  end

  test "an unserved method is answered with -32601", %{client: client} do
    {:ok, call} = Connection.call(client, "nope", [])
    assert {:error, {-32_601, "method not found", nil}} = Call.await(call)
  end

  test "streams partials over an accepted connection", %{client: client} do
    {:ok, call} = Connection.call(client, "count", [])
    assert_receive {^call, {:partial, 0, 1}}
    assert_receive {^call, {:partial, 1, 2}}
    assert_receive {^call, {:partial, 2, 3}}
    assert_receive {^call, {:closed, {:ok, "done"}}}
  end
end
