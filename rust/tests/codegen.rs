// SPDX-FileCopyrightText: 2026 James Harton
//
// SPDX-License-Identifier: Apache-2.0

//! The codegen'd `Pose` (from payloads.json) decodes the bytes the Elixir
//! `bb_rpc` produces for a `test.pose`, and round-trips.

use bb_rpc::minicbor::{Decoder, Encoder};
use bb_rpc::payloads::{Event, Pose, Sample, Scan};
use bb_rpc::typed::{Quaternion, Vec3};
use bb_rpc::{decode_typed, encode_typed};

fn unhex(s: &str) -> Vec<u8> {
    s.as_bytes()
        .chunks(2)
        .map(|c| u8::from_str_radix(std::str::from_utf8(c).unwrap(), 16).unwrap())
        .collect()
}

#[test]
fn decodes_the_elixir_golden_pose() {
    // BB.RPC.Typed.to_cbor(%TestPayloads.Pose{position: Vec3.new(1,2,3),
    //   orientation: Quaternion.new(1,0,0,0)}) |> CBOR.encode()
    let bytes = unhex(
        "d9bb008269746573742e706f7365a26b6f7269656e746174696f6ed9bb00827367656f6d657472792e7175617465726e696f6e5820000000000000f03f00000000000000000000000000000000000000000000000068706f736974696f6ed9bb00826d67656f6d657472792e766563335818000000000000f03f00000000000000400000000000000840",
    );

    let pose = decode_typed::<Pose>(&mut Decoder::new(&bytes)).unwrap();
    assert_eq!(pose.position, Vec3([1.0, 2.0, 3.0]));
    assert_eq!(pose.orientation, Quaternion([1.0, 0.0, 0.0, 0.0]));
}

#[test]
fn round_trips() {
    let pose = Pose {
        position: Vec3([1.0, 0.0, -0.5]),
        orientation: Quaternion([0.0, 1.0, 0.0, 0.0]),
    };

    let mut buf = Vec::new();
    encode_typed(&mut Encoder::new(&mut buf), &pose).unwrap();
    assert_eq!(decode_typed::<Pose>(&mut Decoder::new(&buf)).unwrap(), pose);
}

// `Sample { label: String, score: f64, note: Option<String> }` — exercises
// string and optional codegen against the Elixir golden bytes.

#[test]
fn decodes_sample_with_a_set_optional() {
    let bytes = unhex(
        "d9bb00826b746573742e73616d706c65a3656c6162656c63696d75646e6f7465637261776573636f7265fb3fd0000000000000",
    );
    let sample = decode_typed::<Sample>(&mut Decoder::new(&bytes)).unwrap();
    assert_eq!(sample.label, "imu");
    assert_eq!(sample.score, 0.25);
    assert_eq!(sample.note, Some("raw".to_string()));
}

#[test]
fn decodes_sample_with_a_nil_optional() {
    let bytes = unhex(
        "d9bb00826b746573742e73616d706c65a3656c6162656c63696d75646e6f7465f66573636f7265fb3fd0000000000000",
    );
    let sample = decode_typed::<Sample>(&mut Decoder::new(&bytes)).unwrap();
    assert_eq!(sample.label, "imu");
    assert_eq!(sample.note, None);
}

#[test]
fn sample_round_trips() {
    let sample = Sample {
        label: "tcp".to_string(),
        score: 1.5,
        note: None,
    };
    let mut buf = Vec::new();
    encode_typed(&mut Encoder::new(&mut buf), &sample).unwrap();
    assert_eq!(
        decode_typed::<Sample>(&mut Decoder::new(&buf)).unwrap(),
        sample
    );
}

// `Scan { ranges: Vec<f64>, frame: String }` — exercises list codegen.

#[test]
fn decodes_the_elixir_golden_scan() {
    let bytes = unhex(
        "d9bb008269746573742e7363616ea2656672616d65656c617365726672616e67657383fb3ff0000000000000fb4000000000000000fb4008000000000000",
    );
    let scan = decode_typed::<Scan>(&mut Decoder::new(&bytes)).unwrap();
    assert_eq!(scan.ranges, vec![1.0, 2.0, 3.0]);
    assert_eq!(scan.frame, "laser");
}

#[test]
fn scan_round_trips() {
    let scan = Scan {
        ranges: vec![0.1, 0.2, 0.3, 0.4],
        frame: "lidar".to_string(),
    };
    let mut buf = Vec::new();
    encode_typed(&mut Encoder::new(&mut buf), &scan).unwrap();
    assert_eq!(decode_typed::<Scan>(&mut Decoder::new(&buf)).unwrap(), scan);
}

// `Event { kind: String, seq: i64 }` — `kind` is an Elixir atom: it arrives
// tagged (0xBB01) and reads as a plain string. Rust never emits the tag, so a
// round-trip writes a plain string that `read_atom` accepts too.

#[test]
fn decodes_the_elixir_golden_event() {
    // kind is the atom :started, carried as tag(0xBB01, "started").
    let bytes =
        unhex("d9bb00826a746573742e6576656e74a2646b696e64d9bb01677374617274656463736571182a");
    let event = decode_typed::<Event>(&mut Decoder::new(&bytes)).unwrap();
    assert_eq!(event.kind, "started");
    assert_eq!(event.seq, 42);
}

#[test]
fn event_round_trips() {
    let event = Event {
        kind: "stopped".to_string(),
        seq: -1,
    };
    let mut buf = Vec::new();
    encode_typed(&mut Encoder::new(&mut buf), &event).unwrap();
    assert_eq!(
        decode_typed::<Event>(&mut Decoder::new(&buf)).unwrap(),
        event
    );
}
