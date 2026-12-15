defmodule ApertureSpike.MixProject do
  use Mix.Project

  def project do
    [
      app: :aperture_spike,
      version: "0.0.0",
      elixir: "~> 1.19",
      start_permanent: false,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger], mod: {ApertureSpike.Application, []}]
  end

  defp deps do
    [
      {:anubis_mcp, "~> 2.0"},
      {:bandit, "~> 1.0"},
      {:plug, "~> 1.0"},
      {:jason, "~> 1.0"},
      {:yaml_elixir, "~> 2.13"}
    ]
  end
end
