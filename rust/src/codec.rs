//! Envelope codec: the six RPC opcodes as CBOR arrays.
//!
//! `params`, `result` and an error's `data` are carried as raw, pre-encoded CBOR
//! slices. Each is the trailing element of its (definite-length) array, so on
//! decode it is simply the rest of the frame — no `skip`, no `alloc`.

use minicbor::encode::Write;
use minicbor::{Decoder, Encoder};

/// A decoded (or to-be-encoded) RPC message. `params`/`result`/`data` borrow
/// raw CBOR bytes from the surrounding buffer and must each be exactly one CBOR
/// item (e.g. `0xf6` for `null`, `0x80` for an empty array).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Message<'a> {
    Call {
        id: u64,
        method: &'a str,
        params: &'a [u8],
    },
    Ok {
        id: u64,
        result: &'a [u8],
    },
    Error {
        id: u64,
        code: i64,
        message: &'a str,
        data: &'a [u8],
    },
    Partial {
        id: u64,
        seq: u8,
        result: &'a [u8],
    },
    Cancel {
        id: u64,
    },
    Notification {
        method: &'a str,
        params: &'a [u8],
    },
}

impl<'a> Message<'a> {
    /// Encode the envelope into `enc`.
    pub fn encode<W: Write>(
        &self,
        enc: &mut Encoder<W>,
    ) -> Result<(), minicbor::encode::Error<W::Error>> {
        match *self {
            Message::Call { id, method, params } => {
                enc.array(4)?.u8(0)?.u64(id)?.str(method)?;
                raw(enc, params)
            }
            Message::Ok { id, result } => {
                enc.array(3)?.u8(1)?.u64(id)?;
                raw(enc, result)
            }
            Message::Error {
                id,
                code,
                message,
                data,
            } => {
                enc.array(3)?.u8(2)?.u64(id)?;
                enc.array(3)?.i64(code)?.str(message)?;
                raw(enc, data)
            }
            Message::Partial { id, seq, result } => {
                enc.array(4)?.u8(3)?.u64(id)?.u8(seq)?;
                raw(enc, result)
            }
            Message::Cancel { id } => {
                enc.array(2)?.u8(4)?.u64(id)?;
                Ok(())
            }
            Message::Notification { method, params } => {
                enc.array(2)?.u8(5)?.str(method)?;
                raw(enc, params)
            }
        }
    }

    /// Decode one envelope from `input` (which must contain exactly one frame).
    pub fn decode(input: &'a [u8]) -> Result<Message<'a>, minicbor::decode::Error> {
        let mut d = Decoder::new(input);
        d.array()?;

        match d.u8()? {
            0 => {
                let id = d.u64()?;
                let method = d.str()?;
                Ok(Message::Call {
                    id,
                    method,
                    params: rest(&d, input),
                })
            }
            1 => {
                let id = d.u64()?;
                Ok(Message::Ok {
                    id,
                    result: rest(&d, input),
                })
            }
            2 => {
                let id = d.u64()?;
                d.array()?;
                let code = d.i64()?;
                let message = d.str()?;
                Ok(Message::Error {
                    id,
                    code,
                    message,
                    data: rest(&d, input),
                })
            }
            3 => {
                let id = d.u64()?;
                let seq = d.u8()?;
                Ok(Message::Partial {
                    id,
                    seq,
                    result: rest(&d, input),
                })
            }
            4 => Ok(Message::Cancel { id: d.u64()? }),
            5 => {
                let method = d.str()?;
                Ok(Message::Notification {
                    method,
                    params: rest(&d, input),
                })
            }
            _ => Err(minicbor::decode::Error::message("invalid opcode")),
        }
    }
}

/// Encode `msg` into `out`, returning the number of bytes written, or
/// [`crate::Overflow`] if `out` is too small. Allocation-free.
pub fn encode_into(msg: &Message, out: &mut [u8]) -> Result<usize, crate::Overflow> {
    let mut enc = Encoder::new(SliceWriter { buf: out, pos: 0 });
    msg.encode(&mut enc).map_err(|_| crate::Overflow)?;
    Ok(enc.writer().pos)
}

/// Encode any CBOR value into `out`, returning the written slice. Handlers use
/// this to build a result/params without an allocator.
pub fn encode<T: minicbor::Encode<()>>(value: T, out: &mut [u8]) -> Result<&[u8], crate::Overflow> {
    let n = {
        let mut enc = Encoder::new(SliceWriter { buf: out, pos: 0 });
        enc.encode(value).map_err(|_| crate::Overflow)?;
        enc.writer().pos
    };
    Ok(&out[..n])
}

pub(crate) struct SliceWriter<'a> {
    pub(crate) buf: &'a mut [u8],
    pub(crate) pos: usize,
}

pub(crate) struct EndOfSlice;

impl Write for SliceWriter<'_> {
    type Error = EndOfSlice;

    fn write_all(&mut self, data: &[u8]) -> Result<(), EndOfSlice> {
        let end = self.pos.checked_add(data.len()).ok_or(EndOfSlice)?;
        let dst = self.buf.get_mut(self.pos..end).ok_or(EndOfSlice)?;
        dst.copy_from_slice(data);
        self.pos = end;
        Ok(())
    }
}

fn raw<W: Write>(
    enc: &mut Encoder<W>,
    item: &[u8],
) -> Result<(), minicbor::encode::Error<W::Error>> {
    enc.writer_mut()
        .write_all(item)
        .map_err(minicbor::encode::Error::write)
}

fn rest<'a>(d: &Decoder<'a>, input: &'a [u8]) -> &'a [u8] {
    &input[d.position()..]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode(msg: &Message) -> Vec<u8> {
        let mut buf = Vec::new();
        msg.encode(&mut Encoder::new(&mut buf)).unwrap();
        buf
    }

    // Golden vectors shared with the Elixir implementation (bb_rpc).
    #[test]
    fn golden_vectors_match_elixir() {
        // params for the call: CBOR of [["motion", "max_speed"]]
        let params = hex(b"8182666d6f74696f6e696d61785f7370656564");
        let call = Message::Call {
            id: 123,
            method: "param.get",
            params: &params,
        };
        assert_eq!(
            encode(&call),
            hex(b"8400187b69706172616d2e6765748182666d6f74696f6e696d61785f7370656564")
        );

        let null = [0xf6u8];
        assert_eq!(
            encode(&Message::Ok {
                id: 123,
                result: &null
            }),
            hex(b"8301187bf6")
        );
        assert_eq!(
            encode(&Message::Error {
                id: 7,
                code: -32601,
                message: "method not found",
                data: &null
            }),
            hex(b"83020783397f58706d6574686f64206e6f7420666f756e64f6")
        );
        assert_eq!(encode(&Message::Cancel { id: 123 }), hex(b"8204187b"));
    }

    #[test]
    fn round_trips_every_opcode() {
        let p = [0x80u8]; // empty array
        let null = [0xf6u8];
        for msg in [
            Message::Call {
                id: 1,
                method: "m",
                params: &p,
            },
            Message::Ok {
                id: 1,
                result: &null,
            },
            Message::Error {
                id: 1,
                code: -32602,
                message: "bad",
                data: &null,
            },
            Message::Partial {
                id: 1,
                seq: 5,
                result: &p,
            },
            Message::Cancel { id: 1 },
            Message::Notification {
                method: "n",
                params: &p,
            },
        ] {
            let bytes = encode(&msg);
            assert_eq!(Message::decode(&bytes).unwrap(), msg);
        }
    }

    fn hex(s: &[u8]) -> Vec<u8> {
        s.chunks(2)
            .map(|c| u8::from_str_radix(core::str::from_utf8(c).unwrap(), 16).unwrap())
            .collect()
    }
}
