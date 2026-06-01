// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Duplex peer over one socket: subscribe to the peer's stream *and* serve the
//! peer's calls, demultiplexed in one loop. Exits once it has both received the
//! subscription's terminal and served a `ping`.
//!
//! ```sh
//! cargo run --example tcp_duplex -- 127.0.0.1:4840
//! ```

use bb_rpc::{Connection, Handler, LengthPrefix, Outcome, Peer, codec};
use embedded_io_adapters::tokio_1::FromTokio;
use tokio::net::TcpStream;

#[derive(Default)]
struct Node {
    served_ping: bool,
    sub_closed: bool,
}

impl Handler for Node {
    fn handle_call<'a>(&mut self, method: &str, _params: &[u8], out: &'a mut [u8]) -> Outcome<'a> {
        match method {
            "ping" => {
                self.served_ping = true;
                match codec::encode("pong", out) {
                    Ok(result) => Outcome::Reply(result),
                    Err(_) => Outcome::Fail(-32_603, "internal error"),
                }
            }
            _ => Outcome::Fail(-32_601, "method not found"),
        }
    }
}

impl Peer for Node {
    fn handle_message(&mut self, seq: u8, payload: &[u8]) {
        let value = minicbor::decode::<i64>(payload).unwrap_or(-1);
        println!("message seq={seq} value={value}");
    }

    fn handle_closed(&mut self) {
        self.sub_closed = true;
        println!("subscription closed");
    }

    fn finished(&self) -> bool {
        self.served_ping && self.sub_closed
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let addr = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "127.0.0.1:4840".into());
    let stream = TcpStream::connect(&addr).await?;
    let mut conn = Connection::<_, LengthPrefix, _>::new(FromTokio::new(stream), Node::default());

    // params = [["sensor", "imu1"]]
    let mut params = Vec::new();
    let mut enc = minicbor::Encoder::new(&mut params);
    enc.array(1)?.array(2)?.str("sensor")?.str("imu1")?;

    conn.subscribe("pubsub.subscribe", &params).await?;

    match conn.run().await {
        Ok(()) | Err(bb_rpc::Error::UnexpectedEof) => {}
        Err(error) => eprintln!("run error: {error:?}"),
    }

    println!("served_ping={}", conn.peer().served_ping);
    Ok(())
}
