defmodule ApertureSpike.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      ApertureSpike.Fixture.Store,
      %{id: :pg, start: {:pg, :start_link, [ApertureSpike.PG]}},
      {ApertureSpike.MCP, transport: :streamable_http},
      {Bandit, plug: ApertureSpike.Router, port: ApertureSpike.port(), ip: {127, 0, 0, 1}},
      ApertureSpike.Session
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: ApertureSpike.Supervisor)
  end
end
