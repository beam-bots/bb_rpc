//! Per-transport framing, generic over `embedded-io-async`.
//!
//! [`LengthPrefix`] (reliable streams: TCP/TLS) prepends a 4-byte big-endian
//! length. [`Cobs`] (lossy links: UART) appends a CRC-32 then COBS-encodes the
//! lot and terminates with `0x00`. Both produce bytes byte-compatible with the
//! Elixir `bb_rpc` framers.

use crate::{Error, Overflow};
use embedded_io_async::Read;

const CRC: crc::Crc<u32> = crc::Crc::<u32>::new(&crc::CRC_32_ISO_HDLC);
const DELIMITER: u8 = 0x00;

/// Frame a payload onto the wire and recover one from it.
///
/// `read_frame` is `async`; we intentionally don't require its future to be
/// `Send`, so the trait works under Embassy's single-threaded executor as well
/// as multi-threaded ones (where the future is `Send` whenever the transport is).
#[allow(async_fn_in_trait)]
pub trait Framing {
    /// Encode one frame for `payload` into `out`, returning the framed slice.
    fn frame<'o>(payload: &[u8], out: &'o mut [u8]) -> Result<&'o [u8], Overflow>;

    /// Read exactly one frame from `reader` into `buf`, returning the payload.
    async fn read_frame<'b, R: Read>(
        reader: &mut R,
        buf: &'b mut [u8],
    ) -> Result<&'b [u8], Error<R::Error>>;
}

/// 4-byte big-endian length prefix, for reliable in-order streams (TCP/TLS).
pub struct LengthPrefix;

impl Framing for LengthPrefix {
    fn frame<'o>(payload: &[u8], out: &'o mut [u8]) -> Result<&'o [u8], Overflow> {
        let total = 4 + payload.len();
        let dst = out.get_mut(..total).ok_or(Overflow)?;
        dst[..4].copy_from_slice(&(payload.len() as u32).to_be_bytes());
        dst[4..].copy_from_slice(payload);
        Ok(&out[..total])
    }

    async fn read_frame<'b, R: Read>(
        reader: &mut R,
        buf: &'b mut [u8],
    ) -> Result<&'b [u8], Error<R::Error>> {
        let mut header = [0u8; 4];
        read_exact(reader, &mut header).await?;
        let len = u32::from_be_bytes(header) as usize;
        let dst = buf.get_mut(..len).ok_or(Error::FrameTooLarge)?;
        read_exact(reader, dst).await?;
        Ok(&buf[..len])
    }
}

/// COBS framing with an intrinsic CRC-32, for lossy/frameless links (UART).
pub struct Cobs;

impl Framing for Cobs {
    fn frame<'o>(payload: &[u8], out: &'o mut [u8]) -> Result<&'o [u8], Overflow> {
        let crc = CRC.checksum(payload).to_be_bytes();
        let n = cobs_encode(out, payload.iter().copied().chain(crc))?;
        Ok(&out[..n])
    }

    async fn read_frame<'b, R: Read>(
        reader: &mut R,
        buf: &'b mut [u8],
    ) -> Result<&'b [u8], Error<R::Error>> {
        let mut n = 0usize;
        loop {
            let mut byte = [0u8; 1];
            read_exact(reader, &mut byte).await?;
            if byte[0] == DELIMITER {
                if n == 0 {
                    continue; // skip leading/empty delimiters
                }
                break;
            }
            *buf.get_mut(n).ok_or(Error::FrameTooLarge)? = byte[0];
            n += 1;
        }
        let len = cobs_deframe(buf, n)?;
        Ok(&buf[..len])
    }
}

async fn read_exact<R: Read>(reader: &mut R, buf: &mut [u8]) -> Result<(), Error<R::Error>> {
    use embedded_io_async::ReadExactError;

    reader.read_exact(buf).await.map_err(|error| match error {
        ReadExactError::UnexpectedEof => Error::UnexpectedEof,
        ReadExactError::Other(error) => Error::Io(error),
    })
}

fn cobs_encode(out: &mut [u8], data: impl Iterator<Item = u8>) -> Result<usize, Overflow> {
    if out.is_empty() {
        return Err(Overflow);
    }

    let mut code = 1u8;
    let mut code_index = 0usize; // reserved slot for the current block's code
    let mut w = 1usize; // out[0] is the first code slot

    for byte in data {
        if byte != 0 {
            *out.get_mut(w).ok_or(Overflow)? = byte;
            w += 1;
            code += 1;
            if code != 0xFF {
                continue;
            }
        }

        // End the current block: a zero byte, or a full (254-byte) block.
        out[code_index] = code;
        code_index = w;
        *out.get_mut(w).ok_or(Overflow)? = 0; // placeholder, becomes the next code
        w += 1;
        code = 1;
    }

    out[code_index] = code;
    *out.get_mut(w).ok_or(Overflow)? = DELIMITER;
    Ok(w + 1)
}

fn cobs_deframe<E>(buf: &mut [u8], n: usize) -> Result<usize, Error<E>> {
    let destuffed = cobs_decode_in_place(buf, n)?;
    if destuffed < 4 {
        return Err(Error::BadFrame);
    }

    let payload_len = destuffed - 4;
    let crc = u32::from_be_bytes([
        buf[payload_len],
        buf[payload_len + 1],
        buf[payload_len + 2],
        buf[payload_len + 3],
    ]);

    if CRC.checksum(&buf[..payload_len]) != crc {
        return Err(Error::BadCrc);
    }

    Ok(payload_len)
}

fn cobs_decode_in_place<E>(buf: &mut [u8], n: usize) -> Result<usize, Error<E>> {
    let mut r = 0usize;
    let mut w = 0usize;

    while r < n {
        let code = buf[r];
        r += 1;
        if code == 0 {
            return Err(Error::BadFrame);
        }

        for _ in 0..(code - 1) {
            if r >= n {
                return Err(Error::BadFrame);
            }
            buf[w] = buf[r];
            w += 1;
            r += 1;
        }

        if code != 0xFF && r < n {
            buf[w] = 0;
            w += 1;
        }
    }

    Ok(w)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &[u8]) -> Vec<u8> {
        s.chunks(2)
            .map(|c| u8::from_str_radix(core::str::from_utf8(c).unwrap(), 16).unwrap())
            .collect()
    }

    #[test]
    fn length_prefix_frames() {
        let mut out = [0u8; 16];
        assert_eq!(
            LengthPrefix::frame(b"abc", &mut out).unwrap(),
            b"\x00\x00\x00\x03abc"
        );
    }

    #[test]
    fn cobs_golden_frames_match_elixir() {
        let mut out = [0u8; 64];
        // COBS(payload <> crc32(payload)) <> 0x00
        assert_eq!(
            Cobs::frame(b"", &mut out).unwrap(),
            &hex(b"010101010100")[..]
        );
        assert_eq!(
            Cobs::frame(&[0x11, 0x22, 0x00, 0x33], &mut out).unwrap(),
            &hex(b"03112206334df81c7e00")[..]
        );
        assert_eq!(
            Cobs::frame(b"param.get", &mut out).unwrap(),
            &hex(b"0e706172616d2e6765749181f63000")[..]
        );
    }

    #[test]
    fn cobs_round_trips_and_detects_corruption() {
        let payload = b"telemetry frame \x00\x01\xff with zeros";
        let mut out = [0u8; 128];
        let framed = Cobs::frame(payload, &mut out).unwrap();

        // Strip the trailing delimiter, then deframe in place.
        let mut buf = framed[..framed.len() - 1].to_vec();
        let n = buf.len();
        let len = cobs_deframe::<()>(&mut buf, n).unwrap();
        assert_eq!(&buf[..len], payload);

        // Flip a payload byte -> CRC must reject it.
        let mut corrupt = framed[..framed.len() - 1].to_vec();
        corrupt[1] ^= 0xFF;
        let n = corrupt.len();
        assert!(matches!(
            cobs_deframe::<()>(&mut corrupt, n),
            Err(Error::BadCrc) | Err(Error::BadFrame)
        ));
    }
}
