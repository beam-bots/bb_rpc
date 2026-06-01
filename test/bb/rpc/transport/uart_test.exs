# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

# Mirrors the source guard: the transport only exists when circuits_uart is present.
if Code.ensure_loaded?(BB.RPC.Transport.Uart) do
  defmodule BB.RPC.Transport.UartTest do
    use ExUnit.Case, async: true

    alias BB.RPC.Framing.Cobs
    alias BB.RPC.Transport.Uart

    # Opening a real port needs hardware; these cover the framing declaration and
    # the inbound-message normalisation, which is all the connection relies on.

    test "frames with COBS + CRC" do
      assert Uart.framing() == Cobs
    end

    describe "handle_message/2" do
      setup do
        %{transport: %Uart{uart: self(), device: "/dev/ttyTEST"}}
      end

      test "normalises inbound bytes from its device", %{transport: transport} do
        assert {:bytes, "frame"} =
                 Uart.handle_message(transport, {:circuits_uart, "/dev/ttyTEST", "frame"})
      end

      test "reports a device error as closed", %{transport: transport} do
        assert {:closed, {:error, :eio}} =
                 Uart.handle_message(transport, {:circuits_uart, "/dev/ttyTEST", {:error, :eio}})
      end

      test "ignores other devices and foreign messages", %{transport: transport} do
        assert :ignore = Uart.handle_message(transport, {:circuits_uart, "/dev/ttyOTHER", "x"})
        assert :ignore = Uart.handle_message(transport, :something_else)
      end
    end
  end
end
