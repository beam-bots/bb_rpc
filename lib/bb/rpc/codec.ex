# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Codec do
  @moduledoc """
  Envelope codec: the six RPC opcodes as CBOR arrays.

  Each message is a CBOR array whose first element is a single-byte opcode.
  Messages are represented in Elixir as tagged tuples that map directly onto the
  `{:ok, _} | {:error, _}` contract:

      0  call          {:call, id, method, params}
      1  ok            {:ok, id, result}
      2  error         {:error, id, {code, message, data}}
      3  partial       {:partial, id, seq, result}
      4  cancel        {:cancel, id}
      5  notification  {:notification, method, params}

  `params`, `result` and an error's `data` are run through `BB.RPC.Typed` so
  atoms and typed payloads survive the wire losslessly.
  """

  alias BB.RPC.Typed

  defguardp is_id(id) when is_integer(id) and id >= 0

  @type id :: non_neg_integer()
  @type method :: String.t()
  @type seq :: 0..255
  @type error :: {integer(), String.t(), term()}

  @type message ::
          {:call, id(), method(), term()}
          | {:ok, id(), term()}
          | {:error, id(), error()}
          | {:partial, id(), seq(), term()}
          | {:cancel, id()}
          | {:notification, method(), term()}

  @doc """
  Encode a message tuple to its CBOR binary representation.
  """
  @spec encode(message()) :: binary()
  def encode({:call, id, method, params}) when is_id(id) and is_binary(method) do
    CBOR.encode([0, id, method, Typed.to_cbor(params)])
  end

  def encode({:ok, id, result}) when is_id(id) do
    CBOR.encode([1, id, Typed.to_cbor(result)])
  end

  def encode({:error, id, {code, message, data}}) when is_id(id) and is_integer(code) do
    CBOR.encode([2, id, [code, message, Typed.to_cbor(data)]])
  end

  def encode({:partial, id, seq, result}) when is_id(id) and seq in 0..255 do
    CBOR.encode([3, id, seq, Typed.to_cbor(result)])
  end

  def encode({:cancel, id}) when is_id(id) do
    CBOR.encode([4, id])
  end

  def encode({:notification, method, params}) when is_binary(method) do
    CBOR.encode([5, method, Typed.to_cbor(params)])
  end

  @doc """
  Decode one message from the front of a CBOR binary.

  Returns `{:ok, message, rest}` with any trailing bytes, or `{:error, reason}`
  for malformed CBOR (`:parse_error`) or a well-formed array that is not a valid
  envelope (`:invalid_request`).

  `registry` (a `BB.RPC.Payload.Registry`) decodes typed payloads in
  `params`/`result`/`data` to their native structs; with the default empty
  registry they decode to `BB.RPC.Typed.Value`.
  """
  @spec decode(binary(), BB.RPC.Payload.Registry.t()) ::
          {:ok, message(), binary()} | {:error, :parse_error | :invalid_request}
  def decode(binary, registry \\ %{}) when is_binary(binary) do
    case CBOR.decode(binary) do
      {:ok, array, rest} ->
        with {:ok, message} <- from_array(array, registry), do: {:ok, message, rest}

      {:error, _reason} ->
        {:error, :parse_error}
    end
  end

  defp from_array([0, id, method, params], registry) when is_id(id) and is_binary(method) do
    {:ok, {:call, id, method, Typed.from_cbor(params, registry)}}
  end

  defp from_array([1, id, result], registry) when is_id(id) do
    {:ok, {:ok, id, Typed.from_cbor(result, registry)}}
  end

  defp from_array([2, id, [code, message, data]], registry) when is_id(id) and is_integer(code) do
    {:ok, {:error, id, {code, message, Typed.from_cbor(data, registry)}}}
  end

  defp from_array([3, id, seq, result], registry) when is_id(id) and seq in 0..255 do
    {:ok, {:partial, id, seq, Typed.from_cbor(result, registry)}}
  end

  defp from_array([4, id], _registry) when is_id(id) do
    {:ok, {:cancel, id}}
  end

  defp from_array([5, method, params], registry) when is_binary(method) do
    {:ok, {:notification, method, Typed.from_cbor(params, registry)}}
  end

  defp from_array(_other, _registry), do: {:error, :invalid_request}
end
