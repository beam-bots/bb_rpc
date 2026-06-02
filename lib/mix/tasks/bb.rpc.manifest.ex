# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.Bb.Rpc.Manifest do
  @shortdoc "Emit the bb_rpc payload type manifest as JSON"
  @moduledoc """
  Write the language-neutral payload manifest (for cross-language codegen).

      mix bb.rpc.manifest --out vectors/payloads.json

  Payload modules come from `config :bb_rpc, payloads: [...]`; the `bb_rpc` core
  types (math + `bb.message`) are always included. With no `--out`, prints to
  stdout.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile")
    {opts, _argv, _} = OptionParser.parse(args, strict: [out: :string])

    payloads = Application.get_env(:bb_rpc, :payloads, [])
    Enum.each(payloads, &Code.ensure_loaded!/1)

    json = payloads |> BB.RPC.Payload.Manifest.build() |> BB.RPC.Payload.Manifest.to_json()

    case opts[:out] do
      nil ->
        IO.puts(json)

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, json)
        Mix.shell().info("wrote #{path}")
    end
  end
end
