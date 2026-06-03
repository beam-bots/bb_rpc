//! Typed-payload and atom CBOR tags — the Rust counterpart to Elixir's
//! `BB.RPC.Typed`.
//!
//! A typed payload travels as `tag(0xBB00, [type_name, value])`. The fixed-shape
//! geometry types pack as little-endian `f64` byte strings (byte-compatible with
//! the Elixir side). Elixir atoms arrive as `tag(0xBB01, "name")` — Rust reads
//! them as plain strings and never emits them.
//!
//! These are the building blocks codegen'd payload structs sit on: a generated
//! struct implements [`TypedPayload`], reading/writing its `value` (a CBOR map),
//! and [`encode_typed`]/[`decode_typed`] wrap it in the tag + type-name.

use minicbor::data::Tag;
use minicbor::encode::{self, Write};
use minicbor::{Decoder, Encoder, decode};

/// CBOR tag for a typed payload (`[type_name, value]`).
pub const TYPED_TAG: u64 = 0xBB00;
/// CBOR tag for an Elixir atom (a text string).
pub const ATOM_TAG: u64 = 0xBB01;

/// A value that serialises as a typed payload: a stable `TYPE_NAME` and a
/// CBOR-encodable `value` (packed bytes for the math types, a map otherwise).
pub trait TypedPayload: Sized {
    /// The language-neutral wire name, e.g. `"geometry.vec3"`.
    const TYPE_NAME: &'static str;

    /// Encode the inner value (the tag and type-name are written by `encode_typed`).
    fn encode_value<W: Write>(&self, e: &mut Encoder<W>) -> Result<(), encode::Error<W::Error>>;

    /// Decode the inner value (the tag and type-name are consumed by `decode_typed`).
    fn decode_value(d: &mut Decoder) -> Result<Self, decode::Error>;
}

/// Encode `value` as a full typed payload: `tag(0xBB00, [type_name, value])`.
pub fn encode_typed<W: Write, T: TypedPayload>(
    e: &mut Encoder<W>,
    value: &T,
) -> Result<(), encode::Error<W::Error>> {
    e.tag(Tag::new(TYPED_TAG))?;
    e.array(2)?;
    e.str(T::TYPE_NAME)?;
    value.encode_value(e)
}

/// Decode a typed payload, checking the tag and that the wire type-name is `T`'s.
pub fn decode_typed<T: TypedPayload>(d: &mut Decoder) -> Result<T, decode::Error> {
    expect_tag(d, TYPED_TAG)?;
    d.array()?;
    if d.str()? != T::TYPE_NAME {
        return Err(decode::Error::message("unexpected typed-payload type name"));
    }
    T::decode_value(d)
}

/// Peek the type-name of a typed payload without consuming the value, so a
/// caller can dispatch on it. Leaves the decoder positioned after the name.
pub fn peek_type_name<'b>(d: &mut Decoder<'b>) -> Result<&'b str, decode::Error> {
    expect_tag(d, TYPED_TAG)?;
    d.array()?;
    d.str()
}

/// Decode an atom-tagged string (`tag(0xBB01, "name")`).
pub fn decode_atom<'b>(d: &mut Decoder<'b>) -> Result<&'b str, decode::Error> {
    expect_tag(d, ATOM_TAG)?;
    d.str()
}

/// Read an atom-valued field: an atom tag's string, or (from a non-Elixir peer
/// that doesn't emit the tag) a plain string. Rust never emits the tag itself.
pub fn read_atom<'b>(d: &mut Decoder<'b>) -> Result<&'b str, decode::Error> {
    if matches!(d.datatype()?, minicbor::data::Type::Tag) {
        decode_atom(d)
    } else {
        d.str()
    }
}

fn expect_tag(d: &mut Decoder, tag: u64) -> Result<(), decode::Error> {
    if d.tag()?.as_u64() == tag {
        Ok(())
    } else {
        Err(decode::Error::message("unexpected CBOR tag"))
    }
}

macro_rules! packed_math {
    ($name:ident, $type_name:literal, $n:literal) => {
        #[doc = concat!("Fixed-shape `", $type_name, "`: ", stringify!($n), " packed little-endian `f64`.")]
        #[derive(Debug, Clone, Copy, PartialEq)]
        pub struct $name(pub [f64; $n]);

        impl TypedPayload for $name {
            const TYPE_NAME: &'static str = $type_name;

            fn encode_value<W: Write>(
                &self,
                e: &mut Encoder<W>,
            ) -> Result<(), encode::Error<W::Error>> {
                let mut buf = [0u8; $n * 8];
                for (i, value) in self.0.iter().enumerate() {
                    buf[i * 8..i * 8 + 8].copy_from_slice(&value.to_le_bytes());
                }
                e.bytes(&buf)?;
                Ok(())
            }

            fn decode_value(d: &mut Decoder) -> Result<Self, decode::Error> {
                let bytes = d.bytes()?;
                if bytes.len() != $n * 8 {
                    return Err(decode::Error::message("unexpected packed length"));
                }
                let mut out = [0.0f64; $n];
                for (i, slot) in out.iter_mut().enumerate() {
                    *slot = f64::from_le_bytes(bytes[i * 8..(i + 1) * 8].try_into().unwrap());
                }
                Ok($name(out))
            }
        }
    };
}

packed_math!(Vec3, "geometry.vec3", 3);
packed_math!(Quaternion, "geometry.quaternion", 4);
packed_math!(Transform, "geometry.transform", 16);
packed_math!(Covariance3, "geometry.covariance3", 9);
packed_math!(Covariance6, "geometry.covariance6", 36);

#[cfg(test)]
mod tests {
    use super::*;

    fn encode<T: TypedPayload>(value: &T) -> Vec<u8> {
        let mut buf = Vec::new();
        encode_typed(&mut Encoder::new(&mut buf), value).unwrap();
        buf
    }

    fn unhex(s: &str) -> Vec<u8> {
        s.as_bytes()
            .chunks(2)
            .map(|c| u8::from_str_radix(core::str::from_utf8(c).unwrap(), 16).unwrap())
            .collect()
    }

    #[test]
    fn math_types_match_elixir_golden() {
        assert_eq!(
            encode(&Vec3([1.0, 2.0, 3.0])),
            unhex(
                "d9bb00826d67656f6d657472792e766563335818000000000000f03f00000000000000400000000000000840"
            )
        );
        assert_eq!(
            encode(&Quaternion([1.0, 0.0, 0.0, 0.0])),
            unhex(
                "d9bb00827367656f6d657472792e7175617465726e696f6e5820000000000000f03f000000000000000000000000000000000000000000000000"
            )
        );
    }

    #[test]
    fn every_math_type_round_trips() {
        let bytes = encode(&Transform([1.0; 16]));
        assert_eq!(
            decode_typed::<Transform>(&mut Decoder::new(&bytes)).unwrap(),
            Transform([1.0; 16])
        );

        let bytes = encode(&Covariance6([0.5; 36]));
        assert_eq!(
            decode_typed::<Covariance6>(&mut Decoder::new(&bytes)).unwrap(),
            Covariance6([0.5; 36])
        );
    }

    #[test]
    fn rejects_a_type_name_mismatch() {
        let bytes = encode(&Vec3([0.0, 0.0, 0.0]));
        assert!(decode_typed::<Quaternion>(&mut Decoder::new(&bytes)).is_err());
    }

    #[test]
    fn decodes_an_elixir_atom_as_a_string() {
        let bytes = unhex("d9bb0169626173655f6c696e6b");
        assert_eq!(decode_atom(&mut Decoder::new(&bytes)).unwrap(), "base_link");
    }
}
