<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# bb_rpc (spike)

A spike of [proposal 0020](https://github.com/beam-bots/proposals/pull/27): the
Beam Bots CBOR-based RPC protocol.

This is **not** the full proposal. It implements only the language-neutral
**wire core** to de-risk the design:

| Module | What it does |
|---|---|
| `BB.RPC.Codec` | The six RPC opcodes (`call`/`ok`/`error`/`partial`/`cancel`/`notification`) as CBOR arrays, mapped to/from `{:ok, _} \| {:error, _}`-shaped tuples. |
| `BB.RPC.Typed` | Typed-payload tag (with the fixed-shape packed-LE-`f64` math types) and the atom tag (lossless Elixir atoms, `String.to_existing_atom/1` only). |
| `BB.RPC.Framing.Cobs` | COBS framing for UART — encode a frame, decode a buffer into frames + remainder, drop corrupt frames. |
| `BB.RPC.Framing.LengthPrefix` | 4-byte big-endian length-prefix framing for TCP/TLS. |

Deliberately **out of scope** for this spike (per the proposal but not built
here): the `:gen_statem` connection, id-correlation tables, request timeouts,
transports, server dispatch, and the `BB.Bridge` / `BB.PubSub` integration. No
`bb` dependency yet.

## Notes for review

- **Tag numbers are provisional.** `0xBB00` (typed) and `0xBB01` (atom) are
  placeholders in the CBOR FCFS range; proposal Open Question 1 settles the
  real values.
- **Wire stability** is pinned by golden hex vectors in `test/bb/rpc/codec_test.exs`
  and the canonical COBS vectors in the framing tests.
- The `cbor` library encodes a UTF-8 binary as a CBOR *text* string and a plain
  atom *lossily* as a string — which is exactly why the atom tag exists.

```sh
mix deps.get
mix test
```
