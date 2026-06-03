<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# bb-rpc-pico — Embassy firmware example

A `bb_rpc` client running on an **RP2040** (Raspberry Pi Pico) under
[Embassy](https://embassy.dev), talking to a `bb_rpc` peer over **UART with
COBS/CRC framing** — the proposal's first-class embedded link.

The point: the same `bb_rpc::Client` used on a Linux host (see `../examples/`)
runs here unchanged. Only the transport differs — an `embassy-rp` `BufferedUart`
instead of a tokio socket. On connect it runs the `$.hello` handshake, then
issues a `param.get` call; the on-board LED (GP25) lights on success.

It's a **separate crate** (not a cargo `[[example]]` of `bb-rpc`, which builds
for the host) with its own `no_std`/`no_main` entry, target, linker script, and
RP2040 `memory.x`.

## Build

```sh
rustup target add thumbv6m-none-eabi      # once
cd rust/embassy-pico
cargo build --release                     # target is set in .cargo/config.toml
```

Produces an ARM Cortex-M0+ ELF at
`target/thumbv6m-none-eabi/release/bb-rpc-pico`. To flash, convert to UF2
(`elf2uf2-rs`) and drop it on the Pico's mass-storage bootloader, or run it with
`probe-rs run` over a debug probe.

## Wiring

| Pico pin | Signal |
|---|---|
| GP0 | UART0 TX → peer RX |
| GP1 | UART0 RX ← peer TX |
| GND | common ground |

UART is 115200 8N1 (`Config::default()`). The peer is any `bb_rpc` endpoint on a
COBS-framed serial link — e.g. an Elixir `BB.RPC.Connection` over
`BB.RPC.Transport.Uart`.

## Notes

- **No allocator.** The envelope, `$.hello`, and scalar call params are all
  alloc-free. Decoding a typed payload with `String`/`Vec`/`atom` fields would
  additionally need a global allocator (`embedded-alloc`, or a bump/arena
  allocator reset per frame).
- **`io_compat` shim.** `embassy-rp` 0.2 (the newest release compatible with the
  workspace's pinned Rust 1.96) implements `embedded-io-async` 0.6, while
  `bb_rpc` is on 0.7. `main.rs` carries a ~25-line adapter that forwards between
  the two identically-shaped trait versions. A newer Embassy on a newer toolchain
  would drop it.
