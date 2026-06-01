# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule AcceptorHandlers do
  @moduledoc "Handlers an acceptor serves to the Rust example clients."

  defmodule ParamGet do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "param.get",
      args: [path: [type: {:list, :string}, required: true]]

    @impl true
    def init("param.get", [_path]), do: {:reply, [ok: 0.15], :done}
  end

  defmodule Subscribe do
    @moduledoc false
    use BB.RPC.Call.Handler,
      method: "pubsub.subscribe",
      args: [path: [type: {:list, :string}, required: true]]

    @impl true
    def init("pubsub.subscribe", [_path]) do
      {:reply, [partial: 1, partial: 2, partial: 3, ok: "done"], :done}
    end
  end

  def all, do: [ParamGet, Subscribe]
end
