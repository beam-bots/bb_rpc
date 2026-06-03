//! The RPC client: generic over an `embedded-io-async` transport and a framing.
//!
//! The same `Client` runs on std (wrap a tokio socket with
//! `embedded-io-adapters`) and on embedded (Embassy's UART / `embassy-net`
//! TCP / `embedded-tls` implement the traits natively). Buffers are fixed-size
//! (`const N`), so it needs no allocator.

use crate::Error;
use crate::codec::{self, Message};
use crate::framing::Framing;
use core::marker::PhantomData;
use embedded_io_async::{Read, Write};
use minicbor::Decoder;

/// An RPC client over transport `IO`, framed by `F`, with `N`-byte buffers.
///
/// One call is in flight at a time. A unary call uses [`call`](Self::call); a
/// streaming call uses [`open`](Self::open) then [`next`](Self::next) until a
/// terminal arrives (or [`cancel`](Self::cancel)).
pub struct Client<IO, F, const N: usize = 256> {
    io: IO,
    next_id: u64,
    active: u64,
    tx: [u8; N],
    rx: [u8; N],
    _framing: PhantomData<fn() -> F>,
}

impl<IO, F, const N: usize> Client<IO, F, N>
where
    IO: Read + Write,
    F: Framing,
{
    /// Wrap a connected transport.
    pub fn new(io: IO) -> Self {
        Self {
            io,
            next_id: 0,
            active: 0,
            tx: [0; N],
            rx: [0; N],
            _framing: PhantomData,
        }
    }

    /// Issue a call and wait for its terminal response.
    ///
    /// `params` must be one pre-encoded CBOR item. Returns the terminal
    /// `Ok`/`Error`, borrowing this client's read buffer. Any `partial`s are
    /// skipped — use [`open`](Self::open)/[`next`](Self::next) to receive them.
    pub async fn call<'r>(
        &'r mut self,
        method: &str,
        params: &[u8],
    ) -> Result<Message<'r>, Error<IO::Error>> {
        self.begin(method, params).await?;
        let len = self.recv(false).await?;
        Message::decode(&self.rx[..len]).map_err(Error::Decode)
    }

    /// Run the `$.hello` handshake: send our capabilities, return the peer's.
    ///
    /// `tags` is the type-names this end can decode. The reply borrows this
    /// client's read buffer. Negotiate by taking `min(max_frame, peer.max_frame)`
    /// and `peer.tags.contains(name)` for each payload you intend to send.
    pub async fn hello<'r>(
        &'r mut self,
        version: u32,
        max_frame: u32,
        tags: &[&str],
    ) -> Result<crate::hello::Capabilities<'r>, Error<IO::Error>> {
        let mut scratch = [0u8; N];
        let params = crate::hello::encode_params(version, max_frame, tags, &mut scratch)
            .map_err(|_| Error::FrameTooLarge)?;
        self.begin("$.hello", params).await?;

        let len = self.recv(false).await?;
        match Message::decode(&self.rx[..len]).map_err(Error::Decode)? {
            Message::Ok { result, .. } => {
                crate::hello::Capabilities::decode(result).map_err(Error::Decode)
            }
            _ => Err(Error::UnexpectedMessage),
        }
    }

    /// Start a (possibly streaming) call without waiting. Follow with
    /// [`next`](Self::next) to read each `partial` and the terminal.
    pub async fn open(&mut self, method: &str, params: &[u8]) -> Result<(), Error<IO::Error>> {
        self.begin(method, params).await
    }

    /// Read the next message for the open call: a `Partial`, or the terminal
    /// `Ok`/`Error`. Borrows this client's read buffer.
    pub async fn next(&mut self) -> Result<Message<'_>, Error<IO::Error>> {
        let len = self.recv(true).await?;
        Message::decode(&self.rx[..len]).map_err(Error::Decode)
    }

    /// Cancel the open call. The peer's terminal then closes the stream.
    pub async fn cancel(&mut self) -> Result<(), Error<IO::Error>> {
        let id = self.active;
        self.send(&Message::Cancel { id }).await
    }

    async fn begin(&mut self, method: &str, params: &[u8]) -> Result<(), Error<IO::Error>> {
        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1);
        self.active = id;
        self.send(&Message::Call { id, method, params }).await
    }

    /// Read frames until one for the active id arrives, returning its length.
    /// `partials` selects whether `partial` (3) counts, or only the terminals.
    async fn recv(&mut self, partials: bool) -> Result<usize, Error<IO::Error>> {
        let id = self.active;
        loop {
            let payload = F::read_frame(&mut self.io, &mut self.rx).await?;
            let (op, rid) = peek(payload)?;
            let terminal = op == 1 || op == 2;
            if rid == Some(id) && (terminal || (partials && op == 3)) {
                return Ok(payload.len());
            }
        }
    }

    async fn send(&mut self, message: &Message<'_>) -> Result<(), Error<IO::Error>> {
        let mut cbor = [0u8; N];
        let len = codec::encode_into(message, &mut cbor).map_err(|_| Error::FrameTooLarge)?;
        let framed = F::frame(&cbor[..len], &mut self.tx).map_err(|_| Error::FrameTooLarge)?;
        self.io.write_all(framed).await.map_err(Error::Io)
    }
}

/// Read just the opcode and id without holding a borrow on the read buffer.
fn peek<E>(payload: &[u8]) -> Result<(u8, Option<u64>), Error<E>> {
    let mut d = Decoder::new(payload);
    d.array().map_err(Error::Decode)?;
    let op = d.u8().map_err(Error::Decode)?;
    // Only `notification` (5) carries no id.
    let id = if op == 5 {
        None
    } else {
        Some(d.u64().map_err(Error::Decode)?)
    };
    Ok((op, id))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::framing::LengthPrefix;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    async fn read_frame(sock: &mut TcpStream) -> Vec<u8> {
        let mut header = [0u8; 4];
        sock.read_exact(&mut header).await.unwrap();
        let mut frame = vec![0u8; u32::from_be_bytes(header) as usize];
        sock.read_exact(&mut frame).await.unwrap();
        frame
    }

    async fn write_message(sock: &mut TcpStream, message: &Message<'_>) {
        let mut cbor = [0u8; 64];
        let n = codec::encode_into(message, &mut cbor).unwrap();
        let mut out = [0u8; 64];
        sock.write_all(LengthPrefix::frame(&cbor[..n], &mut out).unwrap())
            .await
            .unwrap();
    }

    #[tokio::test]
    async fn unary_call_round_trips_over_tcp() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let id = match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Call { id, method, .. } => {
                    assert_eq!(method, "echo");
                    id
                }
                other => panic!("expected call, got {other:?}"),
            };
            write_message(
                &mut sock,
                &Message::Ok {
                    id,
                    result: &[0x18, 0x2a],
                },
            )
            .await;
        });

        let stream = TcpStream::connect(addr).await.unwrap();
        let io = embedded_io_adapters::tokio_1::FromTokio::new(stream);
        let mut client = Client::<_, LengthPrefix>::new(io);

        let params = [0x81, 0x18, 0x2a]; // [42]
        match client.call("echo", &params).await.unwrap() {
            Message::Ok { id, result } => {
                assert_eq!(id, 0);
                assert_eq!(minicbor::decode::<u64>(result).unwrap(), 42);
            }
            other => panic!("expected ok, got {other:?}"),
        }
        server.await.unwrap();
    }

    #[tokio::test]
    async fn hello_handshake_returns_peer_capabilities() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let id = match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Call { id, method, params } => {
                    assert_eq!(method, "$.hello");
                    let mut d = minicbor::Decoder::new(params);
                    assert_eq!(d.array().unwrap(), Some(1));
                    let caller =
                        crate::hello::Capabilities::decode(&params[d.position()..]).unwrap();
                    assert_eq!(caller.max_frame, 8192);
                    assert!(caller.tags.contains("bb.message"));
                    id
                }
                other => panic!("expected call, got {other:?}"),
            };

            let mut buf = [0u8; 64];
            let result =
                crate::hello::encode_map(1, 4096, &["bb.message", "geometry.vec3"], &mut buf)
                    .unwrap();
            write_message(&mut sock, &Message::Ok { id, result }).await;
        });

        let stream = TcpStream::connect(addr).await.unwrap();
        let io = embedded_io_adapters::tokio_1::FromTokio::new(stream);
        let mut client = Client::<_, LengthPrefix>::new(io);

        let peer = client.hello(1, 8192, &["bb.message"]).await.unwrap();
        assert_eq!(peer.version, 1);
        assert_eq!(peer.max_frame, 4096);
        assert!(peer.tags.contains("geometry.vec3"));
        assert!(!peer.tags.contains("test.pose"));
        server.await.unwrap();
    }

    #[tokio::test]
    async fn subscription_receives_partials_then_terminal() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let id = match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Call { id, method, .. } => {
                    assert_eq!(method, "pubsub.subscribe");
                    id
                }
                other => panic!("expected call, got {other:?}"),
            };

            for (seq, value) in [(0u8, 10i64), (1, 20), (2, 30)] {
                let result = codec_int(value);
                write_message(
                    &mut sock,
                    &Message::Partial {
                        id,
                        seq,
                        result: &result,
                    },
                )
                .await;
            }
            // Client cancels after collecting; reply with the terminal ok.
            match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Cancel { id: c } => assert_eq!(c, id),
                other => panic!("expected cancel, got {other:?}"),
            }
            write_message(
                &mut sock,
                &Message::Ok {
                    id,
                    result: &[0xf6],
                },
            )
            .await;
        });

        let stream = TcpStream::connect(addr).await.unwrap();
        let io = embedded_io_adapters::tokio_1::FromTokio::new(stream);
        let mut client = Client::<_, LengthPrefix>::new(io);

        let mut params = Vec::new();
        let mut enc = minicbor::Encoder::new(&mut params);
        enc.array(1)
            .unwrap()
            .array(2)
            .unwrap()
            .str("sensor")
            .unwrap()
            .str("imu1")
            .unwrap();
        client.open("pubsub.subscribe", &params).await.unwrap();

        let mut got = Vec::new();
        loop {
            let mut cancel = false;
            let done = match client.next().await.unwrap() {
                Message::Partial { seq, result, .. } => {
                    got.push((seq, minicbor::decode::<i64>(result).unwrap()));
                    cancel = got.len() == 3;
                    false
                }
                Message::Ok { .. } => true,
                other => panic!("unexpected: {other:?}"),
            };
            if done {
                break;
            }
            if cancel {
                client.cancel().await.unwrap();
            }
        }

        assert_eq!(got, [(0, 10), (1, 20), (2, 30)]);
        server.await.unwrap();
    }

    fn codec_int(value: i64) -> Vec<u8> {
        let mut v = Vec::new();
        minicbor::Encoder::new(&mut v).i64(value).unwrap();
        v
    }
}
