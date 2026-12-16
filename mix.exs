defmodule Aperture.MixProject do
  use Mix.Project

  def project do
    [
      app: :aperture,
      version: "0.0.0",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger], mod: {Aperture.Application, []}]
  end

  # The fixture shop and the demo are compiled outside production only.
  defp elixirc_paths(:prod), do: ["lib"]
  defp elixirc_paths(_), do: ["lib", "test/support"]

  # Unit tests must not start the application: that would open a browser.
  defp aliases, do: [test: "test --no-start"]

  defp deps do
    [
      {:anubis_mcp, "~> 2.0"},
      {:bandit, "~> 1.0"},
      {:plug, "~> 1.0"},
      {:jason, "~> 1.0"},
      {:yaml_elixir, "~> 2.13"},
      # The pages people use: sign-in, the control room, the people page.
      {:phoenix, "~> 1.8"},
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_html, "~> 4.4"},
      # People and their roles, in one SQLite file.
      {:ecto_sqlite3, "~> 0.27.0"},
      {:pbkdf2_elixir, "~> 3.0"},
      # Already here through anubis_mcp; named because the integration tests use it as their HTTP client.
      {:finch, "~> 0.25"}
    ]
  end
end
