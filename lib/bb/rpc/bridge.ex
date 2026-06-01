# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Bridge do
  @moduledoc """
  A `BB.Bridge` that speaks the Beam Bots RPC protocol over a `BB.RPC.Connection`.

  Translates the inbound `BB.Bridge` callbacks into calls on the peer:

  | `BB.Bridge` callback | Method |
  |---|---|
  | `list_remote/1` | `param.list` |
  | `get_remote/2` | `param.get` |
  | `set_remote/3` | `param.set` |
  | `subscribe_remote/2` | `param.subscribe` (streaming) |

  A `subscribe_remote/2` opens a streaming call; each `partial` (a remote
  parameter value) is re-published into the local `BB.PubSub` as a
  `#{inspect(__MODULE__)}.ParamValue` message under `bridge_path ++ [param]`,
  matching the `:path` returned by `list_remote/1`.

  ## Scope

  This spike implements the **inbound** direction only. `handle_change/3`
  (outbound — exposing local params to a remote client) is a no-op for now; that
  half also needs the connection to serve `param.*` for the local robot, which
  requires per-connection handler context (see proposal).

  ## Options

  - `:transport` — `{transport_module, transport_opts}` for the peer connection.
  """

  use BB.Bridge,
    options_schema: [
      transport: [type: :any, required: true, doc: "{transport_module, transport_opts}"]
    ]

  alias BB.RPC.{Call, Connection}

  defmodule ParamValue do
    @moduledoc "Payload carrying a remote parameter value forwarded into local PubSub."
    defstruct [:value]

    use BB.Message, schema: [value: [type: :any, required: true]]
  end

  defstruct [:robot, :path, :connection, :subscriptions]

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  # ---- BB.Bridge inbound callbacks ----

  @impl BB.Bridge
  def list_remote(state) do
    case unary(state, "param.list", []) do
      {:ok, params} -> {:ok, Enum.map(params, &remote_param(&1, state)), state}
      {:error, error} -> {:error, error, state}
    end
  end

  @impl BB.Bridge
  def get_remote(param_id, state) do
    case unary(state, "param.get", [param_id]) do
      {:ok, value} -> {:ok, value, state}
      {:error, error} -> {:error, error, state}
    end
  end

  @impl BB.Bridge
  def set_remote(param_id, value, state) do
    case unary(state, "param.set", [param_id, value]) do
      {:ok, _result} -> {:ok, state}
      {:error, error} -> {:error, error, state}
    end
  end

  @impl BB.Bridge
  def subscribe_remote(param_id, state) do
    case Connection.call(state.connection, "param.subscribe", [param_id]) do
      {:ok, call} -> {:ok, %{state | subscriptions: Map.put(state.subscriptions, call, param_id)}}
      other -> {:error, other, state}
    end
  end

  @impl BB.Bridge
  def handle_change(_robot, _changed, state), do: {:ok, state}

  # ---- GenServer ----

  @impl GenServer
  def init(opts) do
    %{robot: robot, path: path} = Keyword.fetch!(opts, :bb)
    {transport_mod, transport_opts} = Keyword.fetch!(opts, :transport)

    case Connection.start_link(transport: {transport_mod, transport_opts}) do
      {:ok, connection} ->
        {:ok, %__MODULE__{robot: robot, path: path, connection: connection, subscriptions: %{}}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  # BB.Parameter.{list,get,set,subscribe}_remote reach the bridge as these calls.
  @impl GenServer
  def handle_call(:list_remote, _from, state) do
    case list_remote(state) do
      {:ok, params, state} -> {:reply, {:ok, params}, state}
      {:error, error, state} -> {:reply, {:error, error}, state}
    end
  end

  def handle_call({:get_remote, param_id}, _from, state) do
    case get_remote(param_id, state) do
      {:ok, value, state} -> {:reply, {:ok, value}, state}
      {:error, error, state} -> {:reply, {:error, error}, state}
    end
  end

  def handle_call({:set_remote, param_id, value}, _from, state) do
    case set_remote(param_id, value, state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, error, state} -> {:reply, {:error, error}, state}
    end
  end

  def handle_call({:subscribe_remote, param_id}, _from, state) do
    case subscribe_remote(param_id, state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, error, state} -> {:reply, {:error, error}, state}
    end
  end

  @impl GenServer
  def handle_info({call, {:partial, _seq, value}}, state)
      when is_map_key(state.subscriptions, call) do
    param_id = Map.fetch!(state.subscriptions, call)
    {:ok, message} = ParamValue.new(:remote, value: value)
    BB.PubSub.publish(state.robot, param_path(state, param_id), message)
    {:noreply, state}
  end

  def handle_info({call, {:closed, _result}}, state) when is_map_key(state.subscriptions, call) do
    {:noreply, %{state | subscriptions: Map.delete(state.subscriptions, call)}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # ---- internals ----

  defp unary(state, method, params) do
    {:ok, call} = Connection.call(state.connection, method, params)
    Call.await(call)
  end

  defp remote_param(%{"id" => id} = param, state) do
    %{id: id, value: Map.get(param, "value"), type: nil, doc: nil, path: param_path(state, id)}
  end

  defp param_path(state, param_id) when is_atom(param_id), do: state.path ++ [param_id]

  defp param_path(state, param_id) when is_binary(param_id) do
    state.path ++ [String.to_existing_atom(param_id)]
  end
end
