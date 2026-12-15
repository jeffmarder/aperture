defmodule Aperture.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # A map that does not validate stops the application here, with every error listed.
    Aperture.SiteMap.put(Aperture.MapFile.load!(Aperture.map_path()))
    Aperture.ControlRoom.init_token()

    # Development and test add the fixture shop here (config/config.exs); production adds nothing.
    children =
      Application.get_env(:aperture, :extra_children, []) ++
        [
          {Aperture.MCP, transport: :streamable_http},
          # MCP for clients on this machine.
          {Bandit, plug: Aperture.Endpoint, port: Aperture.port(), ip: {127, 0, 0, 1}},
          Aperture.Session,
          # Where a person approves or refuses held commit actions.
          Aperture.ControlRoom,
          # MCP for the contained agent, through the egress container's relay.
          Supervisor.child_spec(
            {Bandit, plug: Aperture.AgentEndpoint, ip: {:local, agent_socket()}, port: 0},
            id: :agent_endpoint
          )
        ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Aperture.Supervisor)
  end

  defp agent_socket do
    path = Aperture.Agent.socket_path()
    File.mkdir_p!(Path.dirname(path))
    File.rm(path)
    path
  end
end
