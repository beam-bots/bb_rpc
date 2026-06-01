// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Subscribe over TCP and print streamed payloads, cancelling after a few.
//!
//! ```sh
//! cargo run --example tcp_subscribe -- 127.0.0.1:4840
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
    let mut client = Client::<_, LengthPrefix>::new(FromTokio::new(stream));

    // params = [["sensor", "imu1"]]
    let mut params = Vec::new();
    let mut enc = minicbor::Encoder::new(&mut params);
    enc.array(1)?.array(2)?.str("sensor")?.str("imu1")?;

    client.open("pubsub.subscribe", &params).await?;

    let mut received = 0;
    loop {
        let mut cancel = false;
        let done = match client.next().await? {
            Message::Partial { seq, result, .. } => {
                let value = minicbor::decode::<i64>(result).unwrap_or(-1);
                println!("partial seq={seq} value={value}");
                received += 1;
                cancel = received == 3;
                false
            }
            Message::Ok { .. } => {
                println!("closed");
                true
            }
            Message::Error { code, message, .. } => {
                println!("error {code}: {message}");
                true
            }
            _ => false,
        };

        if done {
            break;
        }
        if cancel {
            client.cancel().await?;
        }
    }

    Ok(())
}
