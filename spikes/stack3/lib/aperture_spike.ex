defmodule ApertureSpike do
  @moduledoc "Spike: an MCP server whose tool list follows the page state of a brokered browser."
  def port, do: String.to_integer(System.get_env("APERTURE_PORT", "4747"))
  def origin, do: "http://127.0.0.1:#{port()}"
end
