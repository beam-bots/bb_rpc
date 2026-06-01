# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule TestHandlers do
  @moduledoc false

  defmodule ParamGet do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "param.get",
      args: [path: [type: {:list, :atom}, required: true]],
      returns: [type: :any]

    @impl true
    def init("param.get", [path]), do: {:reply, [ok: {:value, path}], :done}
  end

  defmodule Boom do
    @moduledoc false
    use BB.RPC.Call.Handler, method: "boom", args: []

    @impl true
    def init("boom", []), do: {:reply, [error: {-32_000, "boom", %{detail: true}}], :done}
  end

  defmodule Subscribe do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "sub",
      args: [topic: [type: :atom, required: true]]

    @impl true
    def init("sub", [topic]), do: {:reply, [partial: :ack], %{topic: topic}}

    @impl true
    def handle_info({:tick, value}, state), do: {:reply, [partial: value], state}
  end

  defmodule Echo do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "echo",
      args: [value: [type: :any, required: true]],
      returns: [type: :any]

    @impl true
    def init("echo", [value]), do: {:reply, [ok: value], :done}
  end

  defmodule Count do
    @moduledoc false
    use BB.RPC.Call.Handler, method: "count", args: []

    @impl true
    def init("count", []), do: {:reply, [partial: 1, partial: 2, partial: 3, ok: "done"], :done}
  end
end
