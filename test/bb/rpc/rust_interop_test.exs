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

  alias BB.RPC.Acceptor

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
