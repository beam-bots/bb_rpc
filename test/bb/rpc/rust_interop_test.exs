# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.RustInteropTest do
  @moduledoc """
  Cross-implementation wire test: the Rust `bb-rpc` client (the `tcp_client`
  example) calls a minimal Elixir server built from the real `BB.RPC.Codec` and
  `BB.RPC.Framing.LengthPrefix`.

  Excluded by default (shells out to `cargo`). Run with `mix test --include rust`.
  """

  use ExUnit.Case, async: false

  @moduletag :rust
  @moduletag timeout: 180_000

  alias BB.RPC.Codec
  alias BB.RPC.Framing.LengthPrefix

  @rust_dir Path.expand("../../../rust", __DIR__)

  test "the Rust client round-trips a call against an Elixir server" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    rust =
      Task.async(fn ->
        System.cmd(
          "cargo",
          ["run", "--quiet", "--example", "tcp_client", "--", "127.0.0.1:#{port}"],
          cd: @rust_dir,
          stderr_to_stdout: true
        )
      end)

    {:ok, socket} = :gen_tcp.accept(listen, 120_000)

    # Decode the Rust client's call with the real Elixir codec.
    frame = recv_frame(socket)
    assert {:ok, {:call, id, "param.get", [["motion", "max_speed"]]}, ""} = Codec.decode(frame)

    # Reply with a terminal ok carrying a float, framed the same way.
    reply = LengthPrefix.encode(Codec.encode({:ok, id, 0.15}))
    :ok = :gen_tcp.send(socket, reply)

    {output, status} = Task.await(rust, 150_000)
    assert status == 0, "rust client failed:\n#{output}"
    assert output =~ "ok: 0.15"
  end

  test "the Rust client subscribes and receives streamed payloads" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    rust =
      Task.async(fn ->
        System.cmd(
          "cargo",
          ["run", "--quiet", "--example", "tcp_subscribe", "--", "127.0.0.1:#{port}"],
          cd: @rust_dir,
          stderr_to_stdout: true
        )
      end)

    {:ok, socket} = :gen_tcp.accept(listen, 120_000)

    assert {:ok, {:call, id, "pubsub.subscribe", [["sensor", "imu1"]]}, ""} =
             Codec.decode(recv_frame(socket))

    # Stream a few payloads as partials (seq 0..2).
    for {seq, value} <- [{0, 10}, {1, 20}, {2, 30}] do
      :ok = :gen_tcp.send(socket, LengthPrefix.encode(Codec.encode({:partial, id, seq, value})))
    end

    # The client cancels after three; close with a terminal ok.
    assert {:ok, {:cancel, ^id}, ""} = Codec.decode(recv_frame(socket))
    :ok = :gen_tcp.send(socket, LengthPrefix.encode(Codec.encode({:ok, id, nil})))

    {output, status} = Task.await(rust, 150_000)
    assert status == 0, "rust client failed:\n#{output}"
    assert output =~ "partial seq=0 value=10"
    assert output =~ "partial seq=1 value=20"
    assert output =~ "partial seq=2 value=30"
    assert output =~ "closed"
  end

  defp recv_frame(socket) do
    {:ok, <<len::unsigned-big-32>>} = :gen_tcp.recv(socket, 4, 30_000)
    {:ok, payload} = :gen_tcp.recv(socket, len, 30_000)
    payload
  end
end
