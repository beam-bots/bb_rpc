<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# bb-rpc (Rust, spike)

A Rust client for the Beam Bots RPC protocol ([proposal 0020](https://github.com/beam-bots/proposals/pull/27)).

One `#![no_std]` codebase that runs on a normal Linux host **and** on embedded
targets (Embassy and friends). The trick is the I/O seam: the client is generic
over [`embedded-io-async`]'s `Read`/`Write` traits, so it doesn't care what's
underneath.

- **std / Linux** — wrap a `tokio` socket (or serial port, or TLS stream) with
  [`embedded-io-adapters`].
- **embedded / Embassy** — `embassy`'s UART, `embassy-net` TCP and
  `embedded-tls` implement those traits (modulo `embedded-io-async` version skew
  — see `embassy-pico/` for a worked RP2040 example and the one-time shim it
  needs on the pinned Rust 1.96 toolchain).

CBOR is [`minicbor`] (no_std, no allocator needed for the envelope). CRC-32 is
the standard ISO-HDLC variant, so framing is **byte-compatible with the Elixir
`bb_rpc`** (the golden vectors in `src/codec.rs` and `src/framing.rs` are shared).

## Layout

| Module | What |
|---|---|
| `codec` | the six opcodes as CBOR arrays; `params`/`result`/`data` are opaque CBOR slices |
| `framing` | `Framing` trait + `LengthPrefix` (TCP/TLS) and `Cobs` (UART, intrinsic CRC-32) |
| `client` | `Client<IO, F, const N>` — `call` / `cancel` / `hello`, fixed `N`-byte buffers, no alloc |
| `hello` | `$.hello` capability negotiation: `Capabilities` (version, max_frame, borrowed `tags`) |

## Transports

`Client<IO, F>` works over anything that is `embedded_io_async::Read + Write`.

```rust,ignore
use bb_rpc::{Client, LengthPrefix, Cobs};
use embedded_io_adapters::tokio_1::FromTokio;

// TCP (std): tokio socket -> adapter
let io = FromTokio::new(tokio::net::TcpStream::connect("gcs.local:4840").await?);
let mut client = Client::<_, LengthPrefix>::new(io);

// UART (std): tokio-serial -> adapter, COBS+CRC framing
let port = tokio_serial::new("/dev/ttyACM0", 115_200).open_native_async()?;
let mut client = Client::<_, Cobs>::new(FromTokio::new(port));

// TLS (std): tokio-rustls stream -> adapter, length-prefix framing
let io = FromTokio::new(tls_stream);
let mut client = Client::<_, LengthPrefix>::new(io);
```

On Embassy the transport types implement the traits directly — no adapter:

```rust,ignore
// embassy-net TCP
let mut client = Client::<_, LengthPrefix>::new(tcp_socket);
// embassy UART (BufferedUart)
let mut client = Client::<_, Cobs>::new(uart);
// embedded-tls over an embassy socket
let mut client = Client::<_, LengthPrefix>::new(tls_connection);
```

## Calling

```rust,ignore
let mut params = Vec::new();
bb_rpc::minicbor::Encoder::new(&mut params).array(1)?.array(2)?.str("motion")?.str("max_speed")?;

match client.call("param.get", &params).await? {
    bb_rpc::Message::Ok { result, .. }    => { /* decode result CBOR */ }
    bb_rpc::Message::Error { code, .. }   => { /* JSON-RPC-style code */ }
    _ => {}
}
```

## Capability negotiation

On connect, either side may run the `$.hello` handshake to agree a frame-size
cap and learn which typed payloads the peer can decode:

```rust,ignore
let peer = client.hello(bb_rpc::hello::PROTOCOL_VERSION, 8192, &["bb.message", "geometry.vec3"]).await?;
let max_frame = peer.max_frame.min(8192);          // cap our sends
if peer.tags.contains("geometry.vec3") { /* safe to send a Vec3 */ }
```

`Capabilities` borrows the peer's `tags` from the read buffer and scans them on
demand, so it needs no allocator. The handshake is optional — a fixed
point-to-point link whose ends are known at build time can skip it.

## Building

```sh
cargo test                                               # host: codec, framing, TCP loopback
cargo build --example tcp_client                         # std example
cargo build --no-default-features --target thumbv7em-none-eabihf   # no_std / embedded
cargo clippy --all-targets --all-features -- -D warnings
(cd embassy-pico && cargo build --release)                         # RP2040 firmware
```

## Typed payloads & codegen

`typed` is the runtime for the `0xBB00`/`0xBB01` tags: a `TypedPayload` trait,
`encode_typed`/`decode_typed`/`decode_atom`, and the packed `f64` math types
(`Vec3`/`Quaternion`/…), byte-compatible with Elixir.

`build.rs` reads `payloads.json` — the manifest emitted by the Elixir
`mix bb.rpc.manifest` (the source of truth) — and generates a struct +
`TypedPayload` impl for each `map` payload type into the `payloads` module. So a
payload defined once in Elixir decodes into a native Rust struct (see
`tests/codegen.rs`, which decodes the Elixir golden bytes for `test.pose` and
`test.sample`).

Codegen'd field types: scalars (`f64`/`i64`/`bool`), `ref`s to the math types or
another generated struct (an Elixir `{:struct, M}` field), `string` (`String`),
`atom` (`String` — an Elixir atom arrives tagged `0xBB01` and reads transparently
as a string; Rust never emits the tag), `{:in, [atoms]}` (a generated unit-variant
Rust enum), `list` (`Vec<T>`), and any of these `optional` (`Option<T>` — both a
non-`required` field and `{:or, [X, nil]}`). A struct with a `string`, `atom`, or
`list` field needs an allocator, so it's emitted behind `#[cfg(feature = "alloc")]`:
it's present in `std` and `no_std + alloc` builds and cfg'd out otherwise, so the
no-alloc build always compiles. (Enums, refs, and scalars need no allocator.) On a
no-`alloc` target (e.g. a stock Embassy app) an alloc-gated payload needs a global
allocator — `embedded-alloc`, or a bump/arena allocator reset per decoded frame.

A field the manifest can't model (`:any`) is rejected at `mix bb.rpc.manifest`
time; a genuinely-unsupported type (e.g. a sentinel union) is skipped with a build
warning so the crate still compiles.

## Scope (spike)

Built: codec, framing (length-prefix + COBS/CRC32), the transport seam, a
`Client` (`call`/`open`/`next`/`cancel`/`hello`), a `Server` and duplex
`Connection`, the typed-payload runtime, the `$.hello` handshake, and
manifest-driven codegen — verified on host (incl.
real TCP round-trips and Elixir interop), compiled `no_std` for
`thumbv7em-none-eabihf` (with and without `alloc`), and built as RP2040 Embassy
firmware (`embassy-pico/`, `thumbv6m-none-eabi`).

Not yet: `$.methods` introspection, and `Tls`/reconnection on the Elixir side.

[`embedded-io-async`]: https://docs.rs/embedded-io-async
[`embedded-io-adapters`]: https://docs.rs/embedded-io-adapters
[`minicbor`]: https://docs.rs/minicbor
