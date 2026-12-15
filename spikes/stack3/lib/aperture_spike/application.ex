defmodule ApertureSpike.Application do
  @moduledoc false
  use Application

  defp agent_socket do
    path = ApertureSpike.Worker.socket_path()
    File.mkdir_p!(Path.dirname(path))
    File.rm(path)
    path
  end

  @impl true
  def start(_type, _args) do
    children = [
      ApertureSpike.Fixture.Store,
      %{id: :pg, start: {:pg, :start_link, [ApertureSpike.PG]}},
      {ApertureSpike.MCP, transport: :streamable_http},
      {Bandit, plug: ApertureSpike.Router, port: ApertureSpike.port(), ip: {127, 0, 0, 1}},
      ApertureSpike.Session,
      # What the contained agent reaches, through the egress container's relay: MCP only.
      Supervisor.child_spec(
        {Bandit, plug: ApertureSpike.AgentEndpoint, ip: {:local, agent_socket()}, port: 0},
        id: :agent_endpoint
      )
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: ApertureSpike.Supervisor)
  end
end
