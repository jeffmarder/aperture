defmodule ApertureSpike do
  @moduledoc "Spike: an MCP server over a brokered browser, where a map file names everything an agent can do."
  def port, do: String.to_integer(System.get_env("APERTURE_PORT", "4747"))
end
