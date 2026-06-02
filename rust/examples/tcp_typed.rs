// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Round-trip a typed payload to an Elixir peer: send a `Vec3` as a call
//! argument and decode the `Vec3` the peer echoes back.
//!
//! ```sh
//! cargo run --example tcp_typed -- 127.0.0.1:4840
//! ```

use bb_rpc::typed::Vec3;
use bb_rpc::{Client, LengthPrefix, Message, decode_typed, encode_typed, minicbor};
use embedded_io_adapters::tokio_1::FromTokio;
use tokio::net::TcpStream;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let addr = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "127.0.0.1:4840".into());
    let stream = TcpStream::connect(&addr).await?;
    let mut client = Client::<_, LengthPrefix>::new(FromTokio::new(stream));

    // params = [Vec3([1.0, 2.0, 3.0])] — one positional arg, a typed payload.
    let mut params = Vec::new();
    let mut enc = minicbor::Encoder::new(&mut params);
    enc.array(1)?;
    encode_typed(&mut enc, &Vec3([1.0, 2.0, 3.0]))?;

    match client.call("echo", &params).await {
        Ok(Message::Ok { result, .. }) => {
            let vec3 = decode_typed::<Vec3>(&mut minicbor::Decoder::new(result))?;
            println!("vec3 = {:?}", vec3.0);
        }
        Ok(Message::Error { code, message, .. }) => println!("error {code}: {message}"),
        Ok(other) => println!("unexpected: {other:?}"),
        Err(error) => println!("call failed: {error:?}"),
    }

    Ok(())
}
