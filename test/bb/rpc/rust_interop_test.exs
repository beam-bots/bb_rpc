# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.RustInteropTest do
  @moduledoc """
  Cross-implementation tests: the Rust `bb-rpc` example clients drive the real
  Elixir `BB.RPC.Acceptor` -> `Connection` -> `Call.Server` stack over TCP.

  Excluded by default (shells out to `cargo`). Run with `mix test --include rust`.
  """

  use ExUnit.Case, async: false

  @moduletag :rust
  @moduletag :capture_log
  @moduletag timeout: 180_000

  alias BB.RPC.{Acceptor, Call, Connection}
  alias BB.RPC.Transport.Tcp

  @rust_dir Path.expand("../../../rust", __DIR__)

  test "the Rust client calls the Elixir server" do
    port = start_acceptor()
    {output, status} = run_rust("tcp_client", port)

    assert status == 0, output
    assert output =~ "ok: 0.15"
  end

  test "the Rust client subscribes and receives streamed payloads" do
    port = start_acceptor()
    {output, status} = run_rust("tcp_subscribe", port)

    assert status == 0, output
    assert output =~ "partial seq=0 value=1"
    assert output =~ "partial seq=1 value=2"
    assert output =~ "partial seq=2 value=3"
    assert output =~ "closed"
  end

  test "the Elixir client calls a method the Rust peer serves" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    rust = Task.async(fn -> run_rust("tcp_serve", port) end)

    # Adopt the Rust peer's connection into a real Connection and call it.
    {:ok, socket} = :gen_tcp.accept(listen, 120_000)
    {:ok, conn} = Connection.start_link(transport: {Tcp, socket: socket})
    :ok = :gen_tcp.controlling_process(socket, conn)
    :ok = Connection.activate(conn)

    {:ok, call} = Connection.call(conn, "add", [2, 3])
    assert {:ok, 5} = Call.await(call)

    # Hang up so the Rust server's serve loop ends.
    :ok = :gen_statem.stop(conn)
    {_output, status} = Task.await(rust, 60_000)
    assert status == 0
  end

  test "duplex: the Rust peer subscribes to Elixir and serves Elixir's calls at once" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    rust = Task.async(fn -> run_rust("tcp_duplex", port) end)

    {:ok, socket} = :gen_tcp.accept(listen, 120_000)

    {:ok, conn} =
      Connection.start_link(
        transport: {Tcp, socket: socket},
        handlers: [AcceptorHandlers.Subscribe]
      )

    :ok = :gen_tcp.controlling_process(socket, conn)
    :ok = Connection.activate(conn)

    # Elixir calls a method the Rust peer serves, while Rust is also receiving
    # the subscription stream Elixir is pushing it — both over the one socket.
    {:ok, call} = Connection.call(conn, "ping", [])
    assert {:ok, "pong"} = Call.await(call)

    # The Rust peer exits once it has both served the ping and seen the stream end.
    {output, status} = Task.await(rust, 60_000)
    assert status == 0, output
    assert output =~ "message seq=0 value=1"
    assert output =~ "message seq=1 value=2"
    assert output =~ "message seq=2 value=3"
    assert output =~ "subscription closed"
  end

  test "the Rust client round-trips a typed Vec3 payload through Elixir" do
    {:ok, acceptor} = Acceptor.start_link(handlers: [TestHandlers.Echo])
    {:ok, port} = Acceptor.port(acceptor)

    {output, status} = run_rust("tcp_typed", port)

    assert status == 0, output
    assert output =~ "vec3 = [1.0, 2.0, 3.0]"
  end

  defp start_acceptor do
    {:ok, acceptor} = Acceptor.start_link(handlers: AcceptorHandlers.all())
    {:ok, port} = Acceptor.port(acceptor)
    port
  end

  defp run_rust(example, port) do
    System.cmd(
      "cargo",
      ["run", "--quiet", "--example", example, "--", "127.0.0.1:#{port}"],
      cd: @rust_dir,
      stderr_to_stdout: true
    )
  end
end
