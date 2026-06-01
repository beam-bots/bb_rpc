// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Connect to a peer and *serve* calls it issues (peer-symmetric: dial out, then
//! serve). Serves `add` over `["a", "b"]`-style integer params.
//!
//! ```sh
//! cargo run --example tcp_serve -- 127.0.0.1:4840
//! ```

use bb_rpc::{Handler, LengthPrefix, Outcome, Server, codec};
use embedded_io_adapters::tokio_1::FromTokio;
use tokio::net::TcpStream;

struct Adder;

impl Handler for Adder {
    fn handle_call<'a>(&mut self, method: &str, params: &[u8], out: &'a mut [u8]) -> Outcome<'a> {
        match method {
            "add" => {
                // params = [a, b]
                let mut d = minicbor::Decoder::new(params);
                let _ = d.array();
                let a = d.i64().unwrap_or(0);
                let b = d.i64().unwrap_or(0);
                match codec::encode(a + b, out) {
                    Ok(result) => Outcome::Reply(result),
                    Err(_) => Outcome::Fail(-32_603, "internal error"),
                }
            }
            _ => Outcome::Fail(-32_601, "method not found"),
        }
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let addr = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "127.0.0.1:4840".into());
    let stream = TcpStream::connect(&addr).await?;
    let mut server = Server::<_, LengthPrefix, _>::new(FromTokio::new(stream), Adder);

    // Serve until the peer hangs up.
    match server.serve().await {
        Ok(()) | Err(bb_rpc::Error::UnexpectedEof) => {}
        Err(error) => eprintln!("serve error: {error:?}"),
    }

    println!("served");
    Ok(())
}
