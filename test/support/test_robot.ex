# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule TestRobot do
  @moduledoc "Minimal robot, just enough to give BB.RPC.Bridge tests a real BB.PubSub."

  use BB

  topology do
    link(:base)
  end
end
