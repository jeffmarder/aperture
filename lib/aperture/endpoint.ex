defmodule Aperture.Endpoint do
  @moduledoc """
  MCP for clients on this machine, on a loopback port. It has no authentication yet: anything that
  can reach the port can use the session.
  """
  use Plug.Router

  plug(Aperture.Unmapped)
  plug(:match)
  plug(:dispatch)

  forward("/mcp",
    to: Anubis.Server.Transport.StreamableHTTP.Plug,
    init_opts: [server: Aperture.MCP]
  )

  match _ do
    send_resp(conn, 404, "not found")
  end
end
