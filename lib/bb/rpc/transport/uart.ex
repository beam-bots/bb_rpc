# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

# `circuits_uart` is an optional dependency, so this transport only compiles when
# it is present. Apps that don't drive UART hardware omit the dep and this module
# simply doesn't exist.
if Code.ensure_loaded?(Circuits.UART) do
  defmodule BB.RPC.Transport.Uart do
    @moduledoc """
    UART byte-stream transport over `circuits_uart`.

    Frames with `BB.RPC.Framing.Cobs` — the link is lossy and frameless, so COBS
    delimits frames and the framer's intrinsic CRC-32 guards integrity.

    `circuits_uart` is an **optional** dependency: add it to your own `deps` to
    use this transport (this module is only compiled when it is present). The
    port is opened in active mode with raw framing (`Circuits.UART.Framing.None`)
    owned by the calling connection, so inbound bytes arrive as
    `{:circuits_uart, device, data}` messages that `handle_message/2`
    normalises — our framer, not `circuits_uart`'s, owns framing.

    ## Options

    - `:device` — serial port name, e.g. `"/dev/ttyACM0"`. Required.
    - `:speed` — baud rate. Defaults to `115_200`.
    """

    @behaviour BB.RPC.Transport

    defstruct [:uart, :device]

    @type t :: %__MODULE__{uart: pid(), device: binary()}

    @default_speed 115_200

    @impl BB.RPC.Transport
    def framing, do: BB.RPC.Framing.Cobs

    # The port is opened `active: true`, so it already delivers.
    @impl BB.RPC.Transport
    def activate(%__MODULE__{}), do: :ok

    @impl BB.RPC.Transport
    def connect(opts) do
      device = Keyword.fetch!(opts, :device)
      speed = Keyword.get(opts, :speed, @default_speed)

      case Circuits.UART.start_link() do
        {:ok, uart} ->
          open(uart, device, speed)

        {:error, _reason} = error ->
          error
      end
    end

    @impl BB.RPC.Transport
    def write(%__MODULE__{uart: uart}, iodata) do
      Circuits.UART.write(uart, IO.iodata_to_binary(iodata))
    end

    @impl BB.RPC.Transport
    def close(%__MODULE__{uart: uart}) do
      Circuits.UART.close(uart)
      Circuits.UART.stop(uart)
    end

    @impl BB.RPC.Transport
    def handle_message(%__MODULE__{device: device}, {:circuits_uart, device, data})
        when is_binary(data) do
      {:bytes, data}
    end

    def handle_message(%__MODULE__{device: device}, {:circuits_uart, device, {:error, reason}}) do
      {:closed, {:error, reason}}
    end

    def handle_message(%__MODULE__{}, _message), do: :ignore

    defp open(uart, device, speed) do
      case Circuits.UART.open(uart, device,
             speed: speed,
             active: true,
             framing: Circuits.UART.Framing.None
           ) do
        :ok ->
          {:ok, %__MODULE__{uart: uart, device: device}}

        {:error, _reason} = error ->
          Circuits.UART.stop(uart)
          error
      end
    end
  end
end
