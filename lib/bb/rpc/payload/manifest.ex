# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Payload.Manifest do
  @moduledoc """
  A language-neutral description of the wire payload types, for cross-language
  codegen (e.g. generating the Rust `TypedPayload` structs).

  Elixir is the source of truth: each entry is derived from a payload's
  `type_name` and its `BB.Message` schema. Three shapes:

  - `packed` — a fixed-shape math type (`count` little-endian `f64`).
  - `map` — a struct serialised as a field map; `fields` give `name`, `type`,
    and `optional`.
  - the `bb.message` envelope (a `map` whose `payload` field is any typed value).

  Field types are `"f64"`/`"i64"`/`"string"`/`"bool"`/`"atom"`,
  `%{"list" => type}`, `%{"enum" => [name]}` for a closed set of atoms, or
  `%{"ref" => type_name}` for a nested typed value (math fields resolve via their
  `{:custom, BB.Message.Option, :validate_*, _}` term; `{:struct, M}` fields via
  `M.type_name/0`). `{:or, [X, nil]}` collapses to an optional `X`.

  `:any` has no wire representation and is rejected — declare a concrete type.
  """

  @math [
    {"geometry.vec3", 3},
    {"geometry.quaternion", 4},
    {"geometry.transform", 16},
    {"geometry.covariance3", 9},
    {"geometry.covariance6", 36}
  ]

  @doc "Build the manifest: the `bb_rpc` core types plus the given payload modules."
  @spec build([module()]) :: [map()]
  def build(payloads \\ []) do
    math_entries() ++ [message_entry() | Enum.map(payloads, &payload_entry/1)]
  end

  @doc "Encode a manifest as indented JSON (stable, for a committed artifact)."
  @spec to_json([map()]) :: String.t()
  def to_json(manifest), do: encode(manifest, 0) <> "\n"

  defp math_entries do
    Enum.map(@math, fn {name, count} ->
      %{"type_name" => name, "kind" => "packed", "count" => count}
    end)
  end

  defp message_entry do
    %{
      "type_name" => "bb.message",
      "kind" => "map",
      "fields" => [
        field("monotonic_time", "i64"),
        field("wall_time", "i64"),
        field("frame_id", "atom"),
        field("payload", "payload")
      ]
    }
  end

  defp payload_entry(module) do
    %{"type_name" => module.type_name(), "kind" => "map", "fields" => fields(module)}
  end

  defp fields(module) do
    Enum.map(module.schema().schema, fn {name, opts} ->
      {type, nilable} = optional_type(opts[:type])

      %{
        "name" => Atom.to_string(name),
        "type" => wire_type(type),
        "optional" => nilable or not Keyword.get(opts, :required, false)
      }
    end)
  end

  defp field(name, type), do: %{"name" => name, "type" => type, "optional" => false}

  # `{:or, [X, nil]}` is an optional `X`; any other union stays a union.
  defp optional_type({:or, alternatives}) do
    case Enum.split_with(alternatives, &nil_alternative?/1) do
      {[_ | _], [type]} -> {type, true}
      _ -> {{:or, alternatives}, false}
    end
  end

  defp optional_type(type), do: {type, false}

  defp nil_alternative?(nil), do: true
  defp nil_alternative?({:literal, nil}), do: true
  defp nil_alternative?(_), do: false

  defp wire_type(:float), do: "f64"
  defp wire_type(:integer), do: "i64"
  defp wire_type(:pos_integer), do: "i64"
  defp wire_type(:non_neg_integer), do: "i64"
  defp wire_type(:string), do: "string"
  defp wire_type(:boolean), do: "bool"
  defp wire_type(:atom), do: "atom"
  defp wire_type({:list, inner}), do: %{"list" => wire_type(inner)}
  defp wire_type({:custom, BB.Message.Option, validator, _}), do: %{"ref" => math_ref(validator)}

  defp wire_type({:in, values}) do
    if Enum.all?(values, &enum_value?/1) do
      %{"enum" => Enum.map(values, &Atom.to_string/1)}
    else
      %{"unknown" => inspect({:in, values})}
    end
  end

  defp wire_type({:struct, module}) do
    Code.ensure_loaded?(module)

    if function_exported?(module, :type_name, 0) do
      %{"ref" => module.type_name()}
    else
      raise ArgumentError,
            "bb_rpc: a {:struct, #{inspect(module)}} field references a module that is not a " <>
              "registered payload (it exports no type_name/0)."
    end
  end

  defp wire_type(:any) do
    raise ArgumentError,
          "bb_rpc: an :any field has no wire representation. Declare a concrete type or a " <>
            "typed-payload ref so peers in other languages can decode it."
  end

  defp wire_type(other), do: %{"unknown" => inspect(other)}

  defp enum_value?(value), do: is_atom(value) and value not in [nil, true, false]

  defp math_ref(:validate_vec3), do: "geometry.vec3"
  defp math_ref(:validate_quaternion), do: "geometry.quaternion"
  defp math_ref(:validate_transform), do: "geometry.transform"
  defp math_ref(:validate_covariance3), do: "geometry.covariance3"
  defp math_ref(:validate_covariance6), do: "geometry.covariance6"
  defp math_ref(other), do: Atom.to_string(other)

  defp encode(map, indent) when is_map(map) do
    pad = String.duplicate("  ", indent + 1)

    inner =
      map
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(",\n", fn {k, v} ->
        ~s(#{pad}#{JSON.encode!(k)}: #{encode(v, indent + 1)})
      end)

    "{\n" <> inner <> "\n" <> String.duplicate("  ", indent) <> "}"
  end

  defp encode([], _indent), do: "[]"

  defp encode(list, indent) when is_list(list) do
    pad = String.duplicate("  ", indent + 1)
    inner = Enum.map_join(list, ",\n", fn item -> pad <> encode(item, indent + 1) end)
    "[\n" <> inner <> "\n" <> String.duplicate("  ", indent) <> "]"
  end

  defp encode(value, _indent), do: JSON.encode!(value)
end
