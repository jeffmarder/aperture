defmodule Aperture.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    # A map that does not validate stops the application here, with every error listed.
    Aperture.SiteMap.put(Aperture.MapFile.load!(Aperture.map_path()))
    Application.put_env(:aperture, ApertureWeb.Endpoint, ApertureWeb.endpoint_config())
    Logger.info("Sign in to the control room at #{ApertureWeb.url()}")

    # Development and test add the fixture shop here (config/config.exs); production adds nothing.
    children =
      Application.get_env(:aperture, :extra_children, []) ++
        [
          # Said outright: left to itself the MCP library starts only when Phoenix is serving
          # endpoints by Phoenix's own setting, which is off when the application is not started
          # by `mix phx.server`.
          {Aperture.MCP, transport: {:streamable_http, start: true}},
          # MCP for clients on this machine.
          {Bandit, plug: Aperture.Endpoint, port: Aperture.port(), ip: {127, 0, 0, 1}},
          Aperture.Session,
          # The people who may sign in. Its table is made or brought up to date at each start.
          Aperture.Repo,
          {Ecto.Migrator, repos: [Aperture.Repo], log_migrator_sql: false},
          # Does the runs people start, one at a time.
          Aperture.Runner,
          # The pages people use: sign-in, the control room, jobs, runs, the people page.
          ApertureWeb.Endpoint,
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

    # A socket file left by a broker that has gone is removed. One that answers belongs to a
    # broker that is running: taking it would leave that broker's agents without their tools.
    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 500) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        raise "Another broker is running here (#{path} answers). Stop it first."

      {:error, _} ->
        File.rm(path)
        path
    end
  end
end
