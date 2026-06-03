#![cfg_attr(not(feature = "std"), no_std)]
#![doc = "Beam Bots RPC client — `no_std` core that runs on std (Linux) and embedded (Embassy)."]

// Codegen'd payload types with `String`/`Vec` fields need an allocator.
#[cfg(feature = "alloc")]
extern crate alloc;

pub mod client;
pub mod codec;
pub mod connection;
pub mod framing;
pub mod hello;
pub mod server;
pub mod typed;

pub mod payloads {
    //! Codegen'd typed-payload structs (see build.rs + payloads.json).
    include!(concat!(env!("OUT_DIR"), "/payloads.rs"));
}

pub use client::Client;
pub use codec::{Message, encode};
pub use connection::{Connection, Peer};
pub use framing::{Cobs, Framing, LengthPrefix};
pub use hello::Capabilities;
pub use server::{Handler, Outcome, Server};
pub use typed::{TypedPayload, decode_typed, encode_typed};

// Re-exported so callers can encode params / decode results without pinning
// their own minicbor version.
pub use minicbor;

/// A frame or message did not fit the supplied buffer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Overflow;

/// Errors from a connection, parameterised by the transport's own error type.
#[derive(Debug)]
pub enum Error<E> {
    /// The underlying transport failed.
    Io(E),
    /// The stream ended mid-frame.
    UnexpectedEof,
    /// A frame did not fit the supplied buffer.
    FrameTooLarge,
    /// A frame could not be destuffed (malformed COBS).
    BadFrame,
    /// A frame failed its CRC.
    BadCrc,
    /// The envelope was not valid CBOR / not a valid message.
    Decode(minicbor::decode::Error),
    /// A response did not correlate to the outstanding call.
    UnexpectedMessage,
}

impl<E: core::fmt::Display> core::fmt::Display for Error<E> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Error::Io(error) => write!(f, "transport error: {error}"),
            Error::UnexpectedEof => f.write_str("unexpected end of stream"),
            Error::FrameTooLarge => f.write_str("frame too large for buffer"),
            Error::BadFrame => f.write_str("malformed frame"),
            Error::BadCrc => f.write_str("frame failed CRC"),
            Error::Decode(error) => write!(f, "decode error: {error:?}"),
            Error::UnexpectedMessage => f.write_str("unexpected message"),
        }
    }
}

impl<E: core::error::Error + 'static> core::error::Error for Error<E> {
    fn source(&self) -> Option<&(dyn core::error::Error + 'static)> {
        match self {
            Error::Io(error) => Some(error),
            _ => None,
        }
    }
}
