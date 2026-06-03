//! `$.hello` capability negotiation: the Rust counterpart to Elixir's
//! `BB.RPC.Capabilities`.
//!
//! Each side advertises a protocol `version`, the largest frame it will accept
//! (`max_frame`), and the typed-payload type-names it can decode (`tags`). They
//! travel as a CBOR map `{"version", "max_frame", "tags"}` — the single param of
//! a `$.hello` call, echoed back as the peer's `ok` result.
//!
//! Decoding is allocation-free: [`Capabilities`] borrows the `tags` array as a
//! raw CBOR slice and scans it on demand ([`Tags::contains`]), so it runs on a
//! no-`alloc` target. The caller negotiates by taking `min(max_frame)` and
//! checking `tags.contains(name)` for each payload it intends to send.

use crate::Overflow;
use crate::codec::SliceWriter;
use minicbor::encode::{self, Write};
use minicbor::{Decoder, Encoder, decode};

/// The protocol version this implementation speaks.
pub const PROTOCOL_VERSION: u32 = 1;

/// A peer's advertised capabilities, borrowing `tags` from the decoded CBOR.
#[derive(Debug, Clone, Copy)]
pub struct Capabilities<'a> {
    pub version: u32,
    pub max_frame: u32,
    pub tags: Tags<'a>,
}

/// The set of typed-payload type-names a peer understands — a borrowed view over
/// the CBOR array, scanned on demand so no allocation is needed.
#[derive(Debug, Clone, Copy)]
pub struct Tags<'a>(&'a [u8]);

impl<'a> Capabilities<'a> {
    /// Decode a capabilities map (a `$.hello` reply's `ok` result, or a call's
    /// single param). Absent keys fall back to safe defaults.
    pub fn decode(input: &'a [u8]) -> Result<Capabilities<'a>, decode::Error> {
        let mut d = Decoder::new(input);
        let n = d
            .map()?
            .ok_or_else(|| decode::Error::message("expected a definite-length map"))?;

        let mut version = PROTOCOL_VERSION;
        let mut max_frame = u32::MAX;
        let mut tags = Tags(&input[..0]);

        for _ in 0..n {
            match d.str()? {
                "version" => version = d.u32()?,
                "max_frame" => max_frame = d.u32()?,
                "tags" => {
                    let start = d.position();
                    d.skip()?;
                    tags = Tags(&input[start..d.position()]);
                }
                _ => d.skip()?,
            }
        }

        Ok(Capabilities {
            version,
            max_frame,
            tags,
        })
    }
}

impl Tags<'_> {
    /// Whether the peer advertised understanding of `name`.
    pub fn contains(&self, name: &str) -> bool {
        let mut d = Decoder::new(self.0);
        let Ok(Some(len)) = d.array() else {
            return false;
        };

        for _ in 0..len {
            match d.str() {
                Ok(tag) if tag == name => return true,
                Ok(_) => {}
                Err(_) => return false,
            }
        }

        false
    }
}

/// Encode the params of a `$.hello` call: `[ {version, max_frame, tags} ]`.
pub fn encode_params<'o>(
    version: u32,
    max_frame: u32,
    tags: &[&str],
    out: &'o mut [u8],
) -> Result<&'o [u8], Overflow> {
    let n = {
        let mut enc = Encoder::new(SliceWriter { buf: out, pos: 0 });
        enc.array(1).map_err(|_| Overflow)?;
        write_map(&mut enc, version, max_frame, tags).map_err(|_| Overflow)?;
        enc.writer().pos
    };
    Ok(&out[..n])
}

/// Encode the bare capabilities map — the `ok` result a served `$.hello` replies.
pub fn encode_map<'o>(
    version: u32,
    max_frame: u32,
    tags: &[&str],
    out: &'o mut [u8],
) -> Result<&'o [u8], Overflow> {
    let n = {
        let mut enc = Encoder::new(SliceWriter { buf: out, pos: 0 });
        write_map(&mut enc, version, max_frame, tags).map_err(|_| Overflow)?;
        enc.writer().pos
    };
    Ok(&out[..n])
}

fn write_map<W: Write>(
    enc: &mut Encoder<W>,
    version: u32,
    max_frame: u32,
    tags: &[&str],
) -> Result<(), encode::Error<W::Error>> {
    enc.map(3)?
        .str("version")?
        .u32(version)?
        .str("max_frame")?
        .u32(max_frame)?
        .str("tags")?
        .array(tags.len() as u64)?;

    for tag in tags {
        enc.str(tag)?;
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unhex(s: &str) -> Vec<u8> {
        s.as_bytes()
            .chunks(2)
            .map(|c| u8::from_str_radix(core::str::from_utf8(c).unwrap(), 16).unwrap())
            .collect()
    }

    #[test]
    fn map_round_trips() {
        let mut buf = [0u8; 128];
        let cbor = encode_map(1, 4096, &["bb.message", "geometry.vec3"], &mut buf).unwrap();

        let caps = Capabilities::decode(cbor).unwrap();
        assert_eq!(caps.version, 1);
        assert_eq!(caps.max_frame, 4096);
        assert!(caps.tags.contains("geometry.vec3"));
        assert!(caps.tags.contains("bb.message"));
        assert!(!caps.tags.contains("test.pose"));
    }

    #[test]
    fn decodes_the_elixir_golden_capabilities() {
        // Capabilities.local(["bb.message", "geometry.vec3"], 4096)
        //   |> Capabilities.to_map() |> BB.RPC.Typed.to_cbor() |> CBOR.encode()
        let cbor = unhex(
            "a3696d61785f6672616d651910006474616773826a62622e6d6573736167656d67656f6d657472792e766563336776657273696f6e01",
        );
        let caps = Capabilities::decode(&cbor).unwrap();
        assert_eq!(caps.version, 1);
        assert_eq!(caps.max_frame, 4096);
        assert!(caps.tags.contains("bb.message"));
        assert!(caps.tags.contains("geometry.vec3"));
    }

    #[test]
    fn params_wrap_the_map_in_a_one_element_array() {
        let mut buf = [0u8; 128];
        let params = encode_params(1, 256, &["bb.message"], &mut buf).unwrap();

        let mut d = Decoder::new(params);
        assert_eq!(d.array().unwrap(), Some(1));
        let caps = Capabilities::decode(&params[d.position()..]).unwrap();
        assert_eq!(caps.max_frame, 256);
        assert!(caps.tags.contains("bb.message"));
    }
}
