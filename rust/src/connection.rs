//! A duplex endpoint: serve inbound calls *and* receive an outbound
//! subscription's stream, demultiplexed in one read loop on one socket.
//!
//! [`run`](Connection::run) reads frames and routes by opcode — inbound
//! `call`/`cancel` are served via the [`Peer`] (a [`Handler`]), while
//! `ok`/`error`/`partial` for the open subscription are delivered to the peer.
//! All writes are reactive (serve-responses plus the up-front `subscribe`), so
//! this needs no executor channels and runs on one task.
//!
//! What it does *not* do: issue a brand-new outbound call while parked in
//! `read_frame().await`. That needs a `select` over the socket and a command
//! source (two tasks + a channel) — out of scope here.

use crate::Error;
use crate::codec::{self, Message};
use crate::framing::Framing;
use crate::server::{Handler, Outcome};
use core::marker::PhantomData;
use embedded_io_async::{Read, Write};

const NULL: [u8; 1] = [0xf6];

/// A duplex participant: serves inbound calls ([`Handler`]) and reacts to its
/// own subscription's stream.
pub trait Peer: Handler {
    /// A streamed item arrived for the open subscription.
    fn handle_message(&mut self, _seq: u8, _payload: &[u8]) {}
    /// The open subscription closed (terminal received).
    fn handle_closed(&mut self) {}
    /// Return `true` to stop `run` gracefully after the current frame.
    fn finished(&self) -> bool {
        false
    }
}

/// A duplex connection over transport `IO`, framed by `F`, peer `P`.
pub struct Connection<IO, F, P, const N: usize = 256> {
    io: IO,
    peer: P,
    next_id: u64,
    subscription: Option<u64>,
    rx: [u8; N],
    tx: [u8; N],
    _framing: PhantomData<fn() -> F>,
}

impl<IO, F, P, const N: usize> Connection<IO, F, P, N>
where
    IO: Read + Write,
    F: Framing,
    P: Peer,
{
    /// Wrap a connected transport and a peer.
    pub fn new(io: IO, peer: P) -> Self {
        Self {
            io,
            peer,
            next_id: 0,
            subscription: None,
            rx: [0; N],
            tx: [0; N],
            _framing: PhantomData,
        }
    }

    /// Open a streaming subscription; its items arrive via `Peer::handle_message`
    /// during [`run`](Self::run).
    pub async fn subscribe(
        &mut self,
        method: &str,
        params: &[u8],
    ) -> Result<u64, Error<IO::Error>> {
        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1);
        self.subscription = Some(id);
        self.send(&Message::Call { id, method, params }).await?;
        Ok(id)
    }

    /// Borrow the peer (e.g. to read collected state after `run`).
    pub fn peer(&self) -> &P {
        &self.peer
    }

    /// Run the demux loop until the peer is `finished` or the connection closes.
    pub async fn run(&mut self) -> Result<(), Error<IO::Error>> {
        loop {
            let len = F::read_frame(&mut self.io, &mut self.rx).await?.len();
            self.handle(len).await?;
            if self.peer.finished() {
                return Ok(());
            }
        }
    }

    async fn handle(&mut self, len: usize) -> Result<(), Error<IO::Error>> {
        let mut scratch = [0u8; N];

        let response = match Message::decode(&self.rx[..len]) {
            // Inbound work: serve it.
            Ok(Message::Call { id, method, params }) => {
                match self.peer.handle_call(method, params, &mut scratch) {
                    Outcome::Reply(result) => Some(Message::Ok { id, result }),
                    Outcome::Fail(code, message) => Some(Message::Error {
                        id,
                        code,
                        message,
                        data: &NULL,
                    }),
                }
            }

            // Answers to our subscription.
            Ok(Message::Partial { id, seq, result }) if self.subscription == Some(id) => {
                self.peer.handle_message(seq, result);
                None
            }

            Ok(Message::Ok { id, .. } | Message::Error { id, .. })
                if self.subscription == Some(id) =>
            {
                self.subscription = None;
                self.peer.handle_closed();
                None
            }

            _ => None,
        };

        match response {
            Some(message) => self.send(&message).await,
            None => Ok(()),
        }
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
    use crate::framing::LengthPrefix;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    #[derive(Default)]
    struct Node {
        messages: Vec<i64>,
        served_ping: bool,
        sub_closed: bool,
    }

    impl Handler for Node {
        fn handle_call<'a>(
            &mut self,
            method: &str,
            _params: &[u8],
            out: &'a mut [u8],
        ) -> Outcome<'a> {
            match method {
                "ping" => {
                    self.served_ping = true;
                    Outcome::Reply(codec::encode("pong", out).unwrap())
                }
                _ => Outcome::Fail(-32_601, "method not found"),
            }
        }
    }

    impl Peer for Node {
        fn handle_message(&mut self, _seq: u8, payload: &[u8]) {
            self.messages
                .push(minicbor::decode::<i64>(payload).unwrap());
        }
        fn handle_closed(&mut self) {
            self.sub_closed = true;
        }
        fn finished(&self) -> bool {
            self.served_ping && self.sub_closed
        }
    }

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
    async fn serves_a_call_while_receiving_a_subscription() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();

            let sub = match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Call { id, method, .. } => {
                    assert_eq!(method, "pubsub.subscribe");
                    id
                }
                other => panic!("expected subscribe, got {other:?}"),
            };

            for (seq, value) in [(0u8, 1i64), (1, 2), (2, 3)] {
                let mut r = [0u8; 8];
                let result = codec::encode(value, &mut r).unwrap();
                write_message(
                    &mut sock,
                    &Message::Partial {
                        id: sub,
                        seq,
                        result,
                    },
                )
                .await;
            }
            write_message(
                &mut sock,
                &Message::Ok {
                    id: sub,
                    result: &[0xf6],
                },
            )
            .await;

            // Now call the peer (our own id space) — it must serve while subscribed.
            write_message(
                &mut sock,
                &Message::Call {
                    id: 0,
                    method: "ping",
                    params: &[0x80],
                },
            )
            .await;
            match Message::decode(&read_frame(&mut sock).await).unwrap() {
                Message::Ok { result, .. } => {
                    assert_eq!(minicbor::decode::<&str>(result).unwrap(), "pong")
                }
                other => panic!("expected pong, got {other:?}"),
            }
        });

        let stream = TcpStream::connect(addr).await.unwrap();
        let io = embedded_io_adapters::tokio_1::FromTokio::new(stream);
        let mut conn = Connection::<_, LengthPrefix, _>::new(io, Node::default());

        let mut params = Vec::new();
        minicbor::Encoder::new(&mut params)
            .array(1)
            .unwrap()
            .array(2)
            .unwrap()
            .str("s")
            .unwrap()
            .str("imu1")
            .unwrap();
        conn.subscribe("pubsub.subscribe", &params).await.unwrap();
        conn.run().await.unwrap();

        assert_eq!(conn.peer().messages, [1, 2, 3]);
        assert!(conn.peer().served_ping);
        server.await.unwrap();
    }
}
