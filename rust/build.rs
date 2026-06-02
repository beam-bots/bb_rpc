// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! Generate `TypedPayload` structs from `payloads.json` (the Elixir-emitted
//! manifest). Each `map` entry — except the runtime-provided `bb.message` —
//! becomes a struct plus a `TypedPayload` impl over its CBOR field map. Types
//! whose fields aren't yet supported by the generator are skipped with a warning,
//! so the crate always builds.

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

fn gen_type(ty: &Value) -> Result<String, String> {
    let type_name = ty["type_name"].as_str().unwrap();
    let ident = type_ident(type_name);
    let fields = ty["fields"].as_array().unwrap();

    let mut defs = String::new();
    let mut encodes = String::new();
    let mut decls = String::new();
    let mut arms = String::new();
    let mut builds = String::new();

    for field in fields {
        let name = field["name"].as_str().unwrap();
        if field["optional"].as_bool().unwrap_or(false) {
            return Err(format!("optional field {name:?} not yet supported"));
        }
        let (rust_ty, encode, decode) = codec(&field["type"], name)?;

        defs.push_str(&format!("    pub {name}: {rust_ty},\n"));
        encodes.push_str(&format!("        e.str({name:?})?;\n        {encode}\n"));
        decls.push_str(&format!(
            "        let mut {name}: Option<{rust_ty}> = None;\n"
        ));
        arms.push_str(&format!(
            "                {name:?} => {name} = Some({decode}),\n"
        ));
        builds.push_str(&format!(
            "            {name}: {name}.ok_or(minicbor::decode::Error::message(\"missing field: {name}\"))?,\n"
        ));
    }

    Ok(format!(
        "#[derive(Debug, Clone, PartialEq)]\n\
         pub struct {ident} {{\n{defs}}}\n\n\
         impl crate::typed::TypedPayload for {ident} {{\n\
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

/// (rust type, encode statement, decode expression) for a field.
fn codec(ty: &Value, name: &str) -> Result<(String, String, String), String> {
    match ty {
        Value::String(s) => match s.as_str() {
            "f64" => Ok((
                "f64".into(),
                format!("e.f64(self.{name})?;"),
                "d.f64()?".into(),
            )),
            "i64" => Ok((
                "i64".into(),
                format!("e.i64(self.{name})?;"),
                "d.i64()?".into(),
            )),
            "bool" => Ok((
                "bool".into(),
                format!("e.bool(self.{name})?;"),
                "d.bool()?".into(),
            )),
            other => Err(format!("unsupported field type {other:?}")),
        },
        Value::Object(o) if o.contains_key("ref") => {
            let rust_ty = ref_type(o["ref"].as_str().unwrap());
            Ok((
                rust_ty.clone(),
                format!("crate::typed::encode_typed(e, &self.{name})?;"),
                format!("crate::typed::decode_typed::<{rust_ty}>(d)?"),
            ))
        }
        other => Err(format!("unsupported field type {other}")),
    }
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
