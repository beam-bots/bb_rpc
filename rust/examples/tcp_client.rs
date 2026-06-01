// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Minimal std client over TCP. Point it at a running `bb_rpc` peer:
//!
//! ```sh
//! cargo run --example tcp_client -- 127.0.0.1:4840
//! ```

use bb_rpc::{Client, LengthPrefix, Message, minicbor};
use embedded_io_adapters::tokio_1::FromTokio;
use tokio::net::TcpStream;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let addr = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "127.0.0.1:4840".into());
    let stream = TcpStream::connect(&addr).await?;

    // The adapter turns a tokio stream into embedded-io-async Read + Write,
    // which is all `Client` needs — the same client runs on Embassy unchanged.
    let mut client = Client::<_, LengthPrefix>::new(FromTokio::new(stream));

    // params = [["motion", "max_speed"]]
    let mut params = Vec::new();
    let mut enc = minicbor::Encoder::new(&mut params);
    enc.array(1)?.array(2)?.str("motion")?.str("max_speed")?;

    match client.call("param.get", &params).await {
        Ok(Message::Ok { result, .. }) => {
            println!(
                "ok: {}",
                minicbor::decode::<f64>(result).unwrap_or(f64::NAN)
            );
        }
        Ok(Message::Error { code, message, .. }) => println!("error {code}: {message}"),
        Ok(other) => println!("unexpected: {other:?}"),
        Err(error) => println!("call failed: {error:?}"),
    }

    Ok(())
}
