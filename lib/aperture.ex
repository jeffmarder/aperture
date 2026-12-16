defmodule Aperture do
  @moduledoc """
  Aperture lets an AI agent operate a web application through a fixed set of named actions. See
  docs/design.md. This module holds only settings.
  """

  @doc "The loopback port MCP is served on for clients on this machine."
  def port, do: String.to_integer(System.get_env("APERTURE_PORT", "4747"))

  @doc "Where the maps that jobs can use are kept: APERTURE_MAPS, or the configured directory, or the directory of the map loaded at start."
  def maps_dir,
    do:
      System.get_env("APERTURE_MAPS") || Application.get_env(:aperture, :maps_dir) ||
        Path.dirname(map_path())

  @doc "Whether a person who started a run is barred from deciding its held actions (APERTURE_SEPARATE_APPROVAL=1)."
  def separate_approval?,
    do:
      Application.get_env(:aperture, :separate_approval) ||
        System.get_env("APERTURE_SEPARATE_APPROVAL") in ~w(1 true on yes)

  @doc "The map file to load: APERTURE_MAP, or the configured one (the fixture shop's in dev and test)."
  def map_path do
    System.get_env("APERTURE_MAP") || Application.get_env(:aperture, :map) ||
      raise "No map: set APERTURE_MAP to a map file"
  end
end
