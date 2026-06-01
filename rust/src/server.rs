//! The serving side: dispatch inbound `call`s to a [`Handler`] and reply.
//!
//! `Server` reads frames over an `embedded-io-async` transport, decodes inbound
//! `call`s, runs the handler, and writes the terminal `Ok`/`Error`. Combined
//! with [`crate::Client`] dialling out (the peer connects, then serves), this
//! lets a remote peer — e.g. an Elixir `BB.RPC.Connection` — call methods the
//! Rust side serves. Unary only for now (no streamed partials from the server).

use crate::Error;
use crate::codec::{self, Message};
use crate::framing::Framing;
use core::marker::PhantomData;
use embedded_io_async::{Read, Write};

const NULL: [u8; 1] = [0xf6];

/// The outcome of serving one call.
pub enum Outcome<'a> {
    /// Terminal success; `result` is one pre-encoded CBOR item (see [`codec::encode`]).
    Reply(&'a [u8]),
    /// Terminal failure with a JSON-RPC-style code and message (data is `null`).
    Fail(i64, &'static str),
}

/// Serves inbound calls. `out` is scratch the handler may encode its result into.
pub trait Handler {
    fn handle_call<'a>(&mut self, method: &str, params: &[u8], out: &'a mut [u8]) -> Outcome<'a>;
}

/// A serving endpoint over transport `IO`, framed by `F`, with `N`-byte buffers.
pub struct Server<IO, F, H, const N: usize = 256> {
    io: IO,
    handler: H,
    rx: [u8; N],
    tx: [u8; N],
    _framing: PhantomData<fn() -> F>,
}

impl<IO, F, H, const N: usize> Server<IO, F, H, N>
where
    IO: Read + Write,
    F: Framing,
    H: Handler,
{
    /// Wrap a connected transport and a handler.
    pub fn new(io: IO, handler: H) -> Self {
        Self {
            io,
            handler,
            rx: [0; N],
            tx: [0; N],
            _framing: PhantomData,
        }
    }

    /// Serve inbound calls until the connection closes (then `UnexpectedEof`).
    pub async fn serve(&mut self) -> Result<(), Error<IO::Error>> {
        loop {
            let len = F::read_frame(&mut self.io, &mut self.rx).await?.len();
            self.dispatch(len).await?;
        }
    }

    async fn dispatch(&mut self, len: usize) -> Result<(), Error<IO::Error>> {
        let mut scratch = [0u8; N];

        let (id, outcome) = match Message::decode(&self.rx[..len]) {
            Ok(Message::Call { id, method, params }) => {
                (id, self.handler.handle_call(method, params, &mut scratch))
            }
            // Cancel, responses to calls we didn't make, and bad frames are ignored.
            _ => return Ok(()),
        };

        let message = match outcome {
            Outcome::Reply(result) => Message::Ok { id, result },
            Outcome::Fail(code, message) => Message::Error {
                id,
                code,
                message,
                data: &NULL,
            },
        };

        self.send(&message).await
    }

    async fn send(&mut self, message: &Message<'_>) -> Result<(), Error<IO::Error>> {
        let mut cbor = [0u8; N];
        let len = codec::encode_into(message, &mut cbor).map_err(|_| Error::FrameTooLarge)?;
        let framed = F::frame(&cbor[..len], &mut self.tx).map_err(|_| Error::FrameTooLarge)?;
        self.io.write_all(framed).await.map_err(Error::Io)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Client;
    use crate::framing::LengthPrefix;

    struct Adder;

    impl Handler for Adder {
        fn handle_call<'a>(
            &mut self,
            method: &str,
            params: &[u8],
            out: &'a mut [u8],
        ) -> Outcome<'a> {
            match method {
                "add" => {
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

    // A duplex pipe via two loopback TCP sockets: client on one end, server on
    // the other, proving the serving path end to end.
    #[tokio::test]
    async fn serves_a_call_from_a_client() {
        use tokio::net::{TcpListener, TcpStream};

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let io = embedded_io_adapters::tokio_1::FromTokio::new(sock);
            let mut server = Server::<_, LengthPrefix, _>::new(io, Adder);
            let _ = server.serve().await; // ends with UnexpectedEof when the client hangs up
        });

        let stream = TcpStream::connect(addr).await.unwrap();
        let io = embedded_io_adapters::tokio_1::FromTokio::new(stream);
        let mut client = Client::<_, LengthPrefix>::new(io);

        // params = [2, 3]
        let mut params = Vec::new();
        minicbor::Encoder::new(&mut params)
            .array(2)
            .unwrap()
            .i64(2)
            .unwrap()
            .i64(3)
            .unwrap();

        match client.call("add", &params).await.unwrap() {
            Message::Ok { result, .. } => assert_eq!(minicbor::decode::<i64>(result).unwrap(), 5),
            other => panic!("expected ok, got {other:?}"),
        }

        drop(client);
        server.await.unwrap();
    }
}
