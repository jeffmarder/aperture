defmodule Mix.Tasks.Aperture.Key do
  @shortdoc "Prints a new key for encrypting stored credentials"
  @moduledoc """
  Prints a new key. Put it in the broker's environment as `APERTURE_MASTER_KEY`, and keep a copy
  somewhere safe: without it the stored passwords cannot be read, and there is no other copy.

      mix aperture.key
  """
  use Mix.Task

  @impl true
  def run(_args), do: Mix.shell().info("APERTURE_MASTER_KEY=" <> Aperture.Credentials.new_key())
end
