# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule RemoteHandlers do
  @moduledoc "Canned `param.*` handlers standing in for a remote peer in bridge tests."

  defmodule ParamList do
    @moduledoc false
    use BB.RPC.Call.Handler, method: "param.list", args: []

    @impl true
    def init("param.list", []) do
      params = [%{"id" => "speed", "value" => 1.0}, %{"id" => "gain", "value" => 0.5}]
      {:reply, [ok: params], :done}
    end
  end

  defmodule ParamGet do
    @moduledoc false
    use BB.RPC.Call.Handler, method: "param.get", args: [id: [type: :any, required: true]]

    @impl true
    def init("param.get", ["speed"]), do: {:reply, [ok: 1.0], :done}
    def init("param.get", [_id]), do: {:reply, [error: {-32_602, "no such param", nil}], :done}
  end

  defmodule ParamSet do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "param.set",
      args: [id: [type: :any, required: true], value: [type: :any, required: true]]

    @impl true
    def init("param.set", [_id, _value]), do: {:reply, [ok: true], :done}
  end

  defmodule ParamSubscribe do
    @moduledoc false
    use BB.RPC.Call.Handler, method: "param.subscribe", args: [id: [type: :any, required: true]]

    # seq 0 is the current value; seq 1 a subsequent change. Stays open.
    @impl true
    def init("param.subscribe", [_id]), do: {:reply, [partial: 1.0, partial: 2.0], :subscribed}
  end

  @doc "All handler modules, for `BB.RPC.Connection`'s `:handlers`."
  def all, do: [ParamList, ParamGet, ParamSet, ParamSubscribe]
end
