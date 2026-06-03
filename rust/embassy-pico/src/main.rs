// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Embassy firmware: a `bb_rpc` client on an RP2040 (Raspberry Pi Pico),
//! talking to a `bb_rpc` peer over UART with COBS/CRC framing — the proposal's
//! first-class embedded link.
//!
//! The same `bb_rpc::Client` that runs on a Linux host (see `examples/`) runs
//! here unchanged; only the transport differs. The RP2040 `BufferedUart`
//! implements `embedded-io-async`'s `Read`/`Write`, which is all `Client` needs
//! — modulo a version shim (`io_compat`): embassy-rp 0.2, the newest compatible
//! with the pinned Rust 1.96, is a major version behind bb_rpc on that trait.
//!
//! Wiring: UART0 on GP0 (TX) / GP1 (RX) at 115200 8N1; the on-board LED (GP25)
//! lights when the handshake and the demo call succeed. No allocator is used —
//! the envelope, `$.hello`, and scalar params are all alloc-free. Decoding a
//! typed payload with `String`/`Vec`/`atom` fields would additionally need a
//! global allocator (e.g. `embedded-alloc`).
//!
//! ```sh
//! cargo build --release            # builds for thumbv6m-none-eabi (see .cargo/config.toml)
//! ```

#![no_std]
#![no_main]

use bb_rpc::{Client, Cobs, Message, hello};
use embassy_executor::Spawner;
use embassy_rp::bind_interrupts;
use embassy_rp::gpio::{Level, Output};
use embassy_rp::peripherals::UART0;
use embassy_rp::uart::{BufferedInterruptHandler, BufferedUart, Config as UartConfig};
use embassy_time::Timer;
use panic_halt as _;
use static_cell::StaticCell;

bind_interrupts!(struct Irqs {
    UART0_IRQ => BufferedInterruptHandler<UART0>;
});

// CBOR of `[["motion", "max_speed"]]` — the positional params for `param.get`.
const PARAM_GET: &[u8] = &[
    0x81, 0x82, 0x66, b'm', b'o', b't', b'i', b'o', b'n', 0x69, b'm', b'a', b'x', b'_', b's', b'p',
    b'e', b'e', b'd',
];

#[embassy_executor::main]
async fn main(_spawner: Spawner) {
    let p = embassy_rp::init(Default::default());
    let mut led = Output::new(p.PIN_25, Level::Low);

    static TX: StaticCell<[u8; 256]> = StaticCell::new();
    static RX: StaticCell<[u8; 256]> = StaticCell::new();
    let tx_buf = &mut TX.init([0; 256])[..];
    let rx_buf = &mut RX.init([0; 256])[..];

    let uart = BufferedUart::new(
        p.UART0,
        Irqs,
        p.PIN_0,
        p.PIN_1,
        tx_buf,
        rx_buf,
        UartConfig::default(),
    );

    let mut client = Client::<_, Cobs>::new(io_compat::Compat(uart));

    // 1. Handshake: agree a frame cap and learn the peer's payload types.
    if let Ok(peer) = client
        .hello(hello::PROTOCOL_VERSION, 256, &["bb.message", "geometry.vec3"])
        .await
    {
        if peer.tags.contains("geometry.vec3") {
            led.set_high();
        }
    }

    // 2. A unary call, exactly as on the host.
    if let Ok(Message::Ok { .. }) = client.call("param.get", PARAM_GET).await {
        led.set_high();
    }

    loop {
        Timer::after_secs(1).await;
    }
}

/// Bridge embassy-rp's `embedded-io-async` 0.6 UART onto bb_rpc's 0.7 bound. The
/// two trait versions are identical in shape; this just forwards the calls.
mod io_compat {
    use embedded_io_async as eio;
    use embedded_io_async_06 as eio06;

    pub struct Compat<T>(pub T);

    #[derive(Debug)]
    pub struct CompatError;

    impl core::fmt::Display for CompatError {
        fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
            f.write_str("uart error")
        }
    }

    impl core::error::Error for CompatError {}

    impl embedded_io::Error for CompatError {
        fn kind(&self) -> embedded_io::ErrorKind {
            embedded_io::ErrorKind::Other
        }
    }

    impl<T> eio::ErrorType for Compat<T> {
        type Error = CompatError;
    }

    impl<T: eio06::Read> eio::Read for Compat<T> {
        async fn read(&mut self, buf: &mut [u8]) -> Result<usize, CompatError> {
            self.0.read(buf).await.map_err(|_| CompatError)
        }
    }

    impl<T: eio06::Write> eio::Write for Compat<T> {
        async fn write(&mut self, buf: &[u8]) -> Result<usize, CompatError> {
            self.0.write(buf).await.map_err(|_| CompatError)
        }

        async fn flush(&mut self) -> Result<(), CompatError> {
            self.0.flush().await.map_err(|_| CompatError)
        }
    }
}
