# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Transport.TcpTest do
  use ExUnit.Case, async: true

  alias BB.RPC.Framing.LengthPrefix
  alias BB.RPC.Transport.Tcp

  setup do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    on_exit(fn -> :gen_tcp.close(listen) end)
    %{listen: listen, port: port}
  end

  test "declares length-prefix framing" do
    assert Tcp.framing() == LengthPrefix
  end

  test "connect/1 surfaces a refused connection" do
    assert {:error, :econnrefused} = Tcp.connect(host: "localhost", port: 1, timeout: 1_000)
  end

  test "framed round-trip over a loopback socket", %{listen: listen, port: port} do
    {:ok, transport} = Tcp.connect(host: "localhost", port: port)
    {:ok, server} = :gen_tcp.accept(listen, 1_000)

    # client → server, length-prefixed by the declared framing
    framing = Tcp.framing()
    :ok = Tcp.write(transport, framing.encode("param.get"))
    {:ok, on_wire} = :gen_tcp.recv(server, 0, 1_000)
    assert {["param.get"], <<>>} = framing.decode(on_wire)

    # server → client; the owner (this process) gets a {:tcp, _, _} message,
    # which the transport normalises to bytes and re-arms.
    :ok = :gen_tcp.send(server, framing.encode("ok"))
    assert_receive {:tcp, _socket, inbound}, 1_000
    assert {:bytes, ^inbound} = Tcp.handle_message(transport, {:tcp, transport.socket, inbound})
    assert {["ok"], <<>>} = framing.decode(inbound)

    :ok = Tcp.close(transport)
  end

  test "handle_message/2 reports closes and ignores foreign messages", %{
    listen: listen,
    port: port
  } do
    {:ok, transport} = Tcp.connect(host: "localhost", port: port)
    {:ok, server} = :gen_tcp.accept(listen, 1_000)

    assert :ignore = Tcp.handle_message(transport, {:tcp, :other_socket, "x"})
    assert :ignore = Tcp.handle_message(transport, :something_else)

    :ok = :gen_tcp.close(server)
    assert_receive {:tcp_closed, _socket}, 1_000
    assert {:closed, :closed} = Tcp.handle_message(transport, {:tcp_closed, transport.socket})
  end
end
