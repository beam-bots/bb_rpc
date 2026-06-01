# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.RPC.Call.Handler do
  @moduledoc """
  Behaviour for serving one inbound RPC method.

  A handler module serves a single method. It declares the method name and the
  `Spark.Options` schemas for its arguments and return value, then implements
  `c:init/2` (and, for streaming methods, message callbacks). The handler is
  **not** a process — `BB.RPC.Call.Server` is the per-call wrapper GenServer
  that validates the arguments, runs the callbacks, assigns stream sequence
  numbers, and frames each response onto the wire. This mirrors how
  `BB.Estimator.Server` wraps a `BB.Estimator` callback module.

  ## Responses

  Every emitting callback returns `{:reply, responses, state}`, where `responses`
  is an ordered keyword list of:

  - `partial: value` — a streamed item; keeps the call open. The wrapper assigns
    the per-stream `seq` (starting at 0, wrapping at 2^8).
  - `ok: result` — terminal success; closes the call.
  - `error: {code, message, data}` — terminal failure; closes the call.

  Anything after a terminal in the same list is ignored. `{:noreply, state}`
  emits nothing and keeps the call open; `{:stop, reason, state}` stops it.

  ## Arguments

  `args` is a `Spark.Options` schema declared in declaration order. Inbound
  positional params are zipped onto it and validated *before* `c:init/2` is
  called; a mismatch is answered with `error -32602` and the handler never runs.

      defmodule ParamGet do
        use BB.RPC.Call.Handler,
          method: "param.get",
          args: [path: [type: {:list, :atom}, required: true]],
          returns: [type: :any]

        @impl true
        def init("param.get", [path]), do: {:reply, [ok: Store.fetch(path)], :done}
      end

  A streaming handler keeps state in the wrapper process and emits on inbound
  messages:

      defmodule PubsubSubscribe do
        use BB.RPC.Call.Handler,
          method: "pubsub.subscribe",
          args: [path: [type: {:list, :atom}, required: true]]

        @impl true
        def init("pubsub.subscribe", [path]) do
          BB.PubSub.subscribe(robot(), path)
          {:reply, [partial: :ok], %{path: path}}
        end

        @impl true
        def handle_info({:bb, path, %BB.Message{} = msg}, state) do
          {:reply, [partial: [path, msg]], state}
        end
      end
  """

  alias BB.Component.OptionsSchema
  alias BB.RPC.Codec

  @type command :: String.t()
  @type response :: {:partial, term()} | {:ok, term()} | {:error, Codec.error()}
  @type responses :: [response()]
  @type state :: term()

  @typedoc "Return shape shared by every emitting callback."
  @type reply ::
          {:reply, responses(), state()}
          | {:noreply, state()}
          | {:stop, reason :: term(), state()}

  @doc "The single method this handler serves."
  @callback method() :: String.t()

  @doc "`Spark.Options` schema for the positional arguments, in declaration order."
  @callback args_schema() :: Spark.Options.t()

  @doc "`Spark.Options` schema describing the return value (introspection only)."
  @callback returns_schema() :: Spark.Options.t()

  @doc "Configuration options schema (see `BB.Component.OptionsSchema`)."
  @callback options_schema() :: Spark.Options.t()

  @doc """
  Start the call from the validated command and arguments.

  Return `{:reply, responses, state}` to emit responses (a terminal closes the
  call immediately), `{:noreply, state}` to keep the call open and emit later, or
  `{:stop, reason}` to abort (answered with `error -32603`).
  """
  @callback init(command(), args :: [term()]) ::
              {:reply, responses(), state()} | {:noreply, state()} | {:stop, reason :: term()}

  @doc "Handle a message delivered to the call process (e.g. a forwarded PubSub message)."
  @callback handle_info(msg :: term(), state()) :: reply()

  @doc "Handle an asynchronous cast."
  @callback handle_cast(request :: term(), state()) :: reply()

  @doc "Handle a continue instruction."
  @callback handle_continue(arg :: term(), state()) :: reply()

  @doc "React to a referenced BB parameter changing while the call is open."
  @callback handle_options(new_opts :: keyword(), state()) :: reply()

  @doc "Clean up when the call ends (same semantics as `c:GenServer.terminate/2`)."
  @callback terminate(reason :: term(), state()) :: term()

  @optional_callbacks [
    handle_info: 2,
    handle_cast: 2,
    handle_continue: 2,
    handle_options: 2,
    terminate: 2
  ]

  @doc """
  Validate inbound positional params against a handler's `args_schema/0`.

  Returns `{:ok, values}` in declaration order (defaults applied) or
  `{:error, {-32602, message, nil}}`.
  """
  @spec validate_args(module(), [term()]) :: {:ok, [term()]} | {:error, Codec.error()}
  def validate_args(module, params) when is_list(params) do
    schema = module.args_schema()
    names = Keyword.keys(schema.schema)

    if length(params) > length(names) do
      {:error, {-32_602, "too many arguments: expected at most #{length(names)}", nil}}
    else
      case Spark.Options.validate(Enum.zip(names, params), schema) do
        {:ok, validated} -> {:ok, Enum.map(names, &Keyword.get(validated, &1))}
        {:error, error} -> {:error, {-32_602, Exception.message(error), nil}}
      end
    end
  end

  def validate_args(_module, _params), do: {:error, {-32_602, "params must be an array", nil}}

  @doc false
  defmacro __using__(opts) do
    method = opts[:method] || raise ArgumentError, "`use BB.RPC.Call.Handler` requires `:method`"
    args = Keyword.get(opts, :args, [])
    returns = Keyword.get(opts, :returns, type: :any)

    quote do
      @behaviour BB.RPC.Call.Handler

      @__bb_rpc_args_schema Spark.Options.new!(unquote(args))
      @__bb_rpc_returns_schema Spark.Options.new!(result: unquote(returns))

      @impl BB.RPC.Call.Handler
      def method, do: unquote(method)

      @impl BB.RPC.Call.Handler
      def args_schema, do: @__bb_rpc_args_schema

      @impl BB.RPC.Call.Handler
      def returns_schema, do: @__bb_rpc_returns_schema

      @impl BB.RPC.Call.Handler
      def handle_info(_msg, state), do: {:noreply, state}

      @impl BB.RPC.Call.Handler
      def handle_cast(_request, state), do: {:noreply, state}

      @impl BB.RPC.Call.Handler
      def handle_continue(_arg, state), do: {:noreply, state}

      @impl BB.RPC.Call.Handler
      def handle_options(_new_opts, state), do: {:noreply, state}

      @impl BB.RPC.Call.Handler
      def terminate(_reason, _state), do: :ok

      defoverridable handle_info: 2,
                     handle_cast: 2,
                     handle_continue: 2,
                     handle_options: 2,
                     terminate: 2

      unquote(OptionsSchema.inject(BB.RPC.Call.Handler, opts[:options_schema]))
    end
  end
end
