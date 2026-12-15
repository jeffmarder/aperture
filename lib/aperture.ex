defmodule Aperture do
  @moduledoc """
  Aperture lets an AI agent operate a web application through a fixed set of named actions. See
  docs/design.md. This module holds only settings.
  """

  @doc "The loopback port MCP is served on for clients on this machine."
  def port, do: String.to_integer(System.get_env("APERTURE_PORT", "4747"))

  @doc "The map file to load: APERTURE_MAP, or the configured one (the fixture shop's in dev and test)."
  def map_path do
    System.get_env("APERTURE_MAP") || Application.get_env(:aperture, :map) ||
      raise "No map: set APERTURE_MAP to a map file"
  end
end
