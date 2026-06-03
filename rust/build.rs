// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Generate `TypedPayload` structs from `payloads.json` (the Elixir-emitted
//! manifest). Each `map` entry — except the runtime-provided `bb.message` —
//! becomes a struct plus a `TypedPayload` impl over its CBOR field map. Types
//! with a not-yet-supported field type (`any`) are skipped with a warning, so
//! the crate always builds. Types with `string`, `atom`, or `list` fields need
//! an allocator, so they're gated behind the `alloc` feature.

use serde_json::Value;
use std::{env, fs, path::Path};

fn main() {
    println!("cargo:rerun-if-changed=payloads.json");

    let manifest = fs::read_to_string("payloads.json").expect("read payloads.json");
    let types: Vec<Value> = serde_json::from_str(&manifest).expect("parse payloads.json");

    let mut out = String::from("// @generated from payloads.json — do not edit.\n\n");
    for ty in &types {
        if ty["kind"] != "map" || ty["type_name"] == "bb.message" {
            continue;
        }
        let name = ty["type_name"].as_str().unwrap();
        match gen_type(ty) {
            Ok(code) => out.push_str(&code),
            Err(reason) => println!("cargo:warning=bb-rpc codegen: skipping {name}: {reason}"),
        }
    }

    let dst = Path::new(&env::var("OUT_DIR").unwrap()).join("payloads.rs");
    fs::write(dst, out).unwrap();
}

enum Base {
    F64,
    I64,
    Bool,
    Str,
    Atom,
    Ref(String),
    List(Box<Base>),
}

impl Base {
    fn of(ty: &Value) -> Result<Base, String> {
        match ty {
            Value::String(s) => match s.as_str() {
                "f64" => Ok(Base::F64),
                "i64" => Ok(Base::I64),
                "bool" => Ok(Base::Bool),
                "string" => Ok(Base::Str),
                "atom" => Ok(Base::Atom),
                other => Err(format!("unsupported field type {other:?}")),
            },
            Value::Object(o) if o.contains_key("ref") => {
                Ok(Base::Ref(ref_type(o["ref"].as_str().unwrap())))
            }
            Value::Object(o) if o.contains_key("list") => {
                Ok(Base::List(Box::new(Base::of(&o["list"])?)))
            }
            other => Err(format!("unsupported field type {other}")),
        }
    }

    fn rust_type(&self) -> String {
        match self {
            Base::F64 => "f64".into(),
            Base::I64 => "i64".into(),
            Base::Bool => "bool".into(),
            Base::Str | Base::Atom => "alloc::string::String".into(),
            Base::Ref(ty) => ty.clone(),
            Base::List(element) => format!("alloc::vec::Vec<{}>", element.rust_type()),
        }
    }

    fn needs_alloc(&self) -> bool {
        matches!(self, Base::Str | Base::Atom | Base::List(_))
    }

    fn is_copy(&self) -> bool {
        matches!(self, Base::F64 | Base::I64 | Base::Bool)
    }

    /// Encode the field directly (required case): `self.{name}`.
    fn encode_field(&self, name: &str) -> String {
        match self {
            Base::F64 => format!("e.f64(self.{name})?;"),
            Base::I64 => format!("e.i64(self.{name})?;"),
            Base::Bool => format!("e.bool(self.{name})?;"),
            Base::Str | Base::Atom => format!("e.str(&self.{name})?;"),
            Base::Ref(_) => format!("crate::typed::encode_typed(e, &self.{name})?;"),
            Base::List(element) => {
                let pat = if element.is_copy() { "&item" } else { "item" };
                format!(
                    "e.array(self.{name}.len() as u64)?; for {pat} in &self.{name} {{ {} }}",
                    element.encode_binding("item")
                )
            }
        }
    }

    /// Encode a matched binding: a `Copy` value for scalars, a reference otherwise.
    fn encode_binding(&self, b: &str) -> String {
        match self {
            Base::F64 => format!("e.f64({b})?;"),
            Base::I64 => format!("e.i64({b})?;"),
            Base::Bool => format!("e.bool({b})?;"),
            Base::Str | Base::Atom => format!("e.str({b})?;"),
            Base::Ref(_) => format!("crate::typed::encode_typed(e, {b})?;"),
            Base::List(element) => {
                let pat = if element.is_copy() { "&item" } else { "item" };
                format!(
                    "e.array({b}.len() as u64)?; for {pat} in {b} {{ {} }}",
                    element.encode_binding("item")
                )
            }
        }
    }

    /// An expression decoding one value of `Inner`.
    fn decode(&self) -> String {
        match self {
            Base::F64 => "d.f64()?".into(),
            Base::I64 => "d.i64()?".into(),
            Base::Bool => "d.bool()?".into(),
            Base::Str => "alloc::string::String::from(d.str()?)".into(),
            Base::Atom => "alloc::string::String::from(crate::typed::read_atom(d)?)".into(),
            Base::Ref(ty) => format!("crate::typed::decode_typed::<{ty}>(d)?"),
            Base::List(element) => format!(
                "{{ let len = d.array()?.ok_or(minicbor::decode::Error::message(\"expected a definite-length array\"))?; let mut items = alloc::vec::Vec::new(); for _ in 0..len {{ items.push({}); }} items }}",
                element.decode()
            ),
        }
    }
}

fn gen_type(ty: &Value) -> Result<String, String> {
    let type_name = ty["type_name"].as_str().unwrap();
    let ident = type_ident(type_name);
    let fields = ty["fields"].as_array().unwrap();

    let mut needs_alloc = false;
    let (mut defs, mut encodes, mut decls, mut arms, mut builds) = (
        String::new(),
        String::new(),
        String::new(),
        String::new(),
        String::new(),
    );

    for field in fields {
        let name = field["name"].as_str().unwrap();
        let optional = field["optional"].as_bool().unwrap_or(false);
        let base = Base::of(&field["type"])?;
        needs_alloc |= base.needs_alloc();

        let inner = base.rust_type();

        if optional {
            let target = if base.is_copy() {
                format!("self.{name}")
            } else {
                format!("&self.{name}")
            };
            defs.push_str(&format!("    pub {name}: Option<{inner}>,\n"));
            encodes.push_str(&format!(
                "        e.str({name:?})?;\n        match {target} {{\n            Some(value) => {{ {} }}\n            None => {{ e.null()?; }}\n        }}\n",
                base.encode_binding("value")
            ));
            decls.push_str(&format!(
                "        let mut {name}: Option<Option<{inner}>> = None;\n"
            ));
            arms.push_str(&format!(
                "                {name:?} => {name} = Some(if matches!(d.datatype()?, minicbor::data::Type::Null) {{ d.skip()?; None }} else {{ Some({}) }}),\n",
                base.decode()
            ));
            builds.push_str(&format!("            {name}: {name}.flatten(),\n"));
        } else {
            defs.push_str(&format!("    pub {name}: {inner},\n"));
            encodes.push_str(&format!(
                "        e.str({name:?})?;\n        {}\n",
                base.encode_field(name)
            ));
            decls.push_str(&format!(
                "        let mut {name}: Option<{inner}> = None;\n"
            ));
            arms.push_str(&format!(
                "                {name:?} => {name} = Some({}),\n",
                base.decode()
            ));
            builds.push_str(&format!(
                "            {name}: {name}.ok_or(minicbor::decode::Error::message(\"missing field: {name}\"))?,\n"
            ));
        }
    }

    let cfg = if needs_alloc {
        "#[cfg(feature = \"alloc\")]\n"
    } else {
        ""
    };

    Ok(format!(
        "{cfg}#[derive(Debug, Clone, PartialEq)]\n\
         pub struct {ident} {{\n{defs}}}\n\n\
         {cfg}impl crate::typed::TypedPayload for {ident} {{\n\
         \x20   const TYPE_NAME: &'static str = {type_name:?};\n\n\
         \x20   fn encode_value<W: minicbor::encode::Write>(\n\
         \x20       &self,\n\
         \x20       e: &mut minicbor::Encoder<W>,\n\
         \x20   ) -> Result<(), minicbor::encode::Error<W::Error>> {{\n\
         \x20       e.map({n})?;\n{encodes}        Ok(())\n    }}\n\n\
         \x20   fn decode_value(d: &mut minicbor::Decoder) -> Result<Self, minicbor::decode::Error> {{\n\
         {decls}\
         \x20       let len = d.map()?.ok_or(minicbor::decode::Error::message(\"expected a definite-length map\"))?;\n\
         \x20       for _ in 0..len {{\n\
         \x20           match d.str()? {{\n{arms}\
         \x20               _ => return Err(minicbor::decode::Error::message(\"unexpected field\")),\n\
         \x20           }}\n\
         \x20       }}\n\
         \x20       Ok(Self {{\n{builds}        }})\n    }}\n}}\n\n",
        n = fields.len()
    ))
}

fn ref_type(type_name: &str) -> String {
    match type_name {
        "geometry.vec3" => "crate::typed::Vec3".into(),
        "geometry.quaternion" => "crate::typed::Quaternion".into(),
        "geometry.transform" => "crate::typed::Transform".into(),
        "geometry.covariance3" => "crate::typed::Covariance3".into(),
        "geometry.covariance6" => "crate::typed::Covariance6".into(),
        other => type_ident(other),
    }
}

fn type_ident(type_name: &str) -> String {
    type_name
        .rsplit('.')
        .next()
        .unwrap()
        .split('_')
        .map(|part| {
            let mut chars = part.chars();
            match chars.next() {
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                None => String::new(),
            }
        })
        .collect()
}
