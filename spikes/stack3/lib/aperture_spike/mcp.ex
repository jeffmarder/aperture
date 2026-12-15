defmodule ApertureSpike.MCP do
  @moduledoc """
  The MCP face of a session. Every affordance in the map is registered, and `server_tools/2`
  withholds all but the ones the current page state exposes, from tools/list and from tools/call
  alike. When a call moves the page to another state, the client is told the list changed.
  """
  use Anubis.Server,
    name: "aperture-spike",
    version: "0.0.0",
    capabilities: [{:tools, list_changed?: true}]

  alias Anubis.Server.Response
  alias ApertureSpike.{Session, SiteMap}

  @impl true
  def init(_client_info, frame) do
    # Every MCP session joins the group the browser session notifies. Under the stateless revision
    # (2026-07-28) each request is its own short session and only the `subscriptions/listen` one
    # lives on, so "the session that served the call" is the wrong place to send a change notice.
    :pg.join(ApertureSpike.PG, :mcp_sessions, self())

    frame =
      register_tool(frame, "look",
        description:
          "Read the current page (read-only): its state, what you may do there, and its accessibility tree.",
        input_schema: %{}
      )

    frame =
      Enum.reduce(SiteMap.map().affordances, frame, fn {name, aff}, f ->
        register_tool(f, name, description: aff.description, input_schema: aff.params)
      end)

    {:ok, frame}
  end

  @impl true
  def server_tools(tools, _frame) do
    # APERTURE_TOOLS=all lists every action in the map whatever the state; the session still refuses
    # (and audits) one that the current state does not expose. The default lists only what the state exposes.
    if System.get_env("APERTURE_TOOLS") == "all" do
      tools
    else
      allowed = ["look" | Session.affordances()]
      Enum.filter(tools, &(&1.name in allowed))
    end
  end

  @impl true
  def handle_tool_call("look", _args, frame), do: {:reply, reply(Session.look()), frame}

  def handle_tool_call(name, args, frame) do
    case Session.perform(name, args) do
      {:ok, %{view: view}} ->
        {:reply, reply(view), frame}

      {:error, why} ->
        {:reply, Response.error(Response.tool(), to_string(why)), frame}
    end
  end

  defp reply(view), do: Response.text(Response.tool(), Jason.encode!(view))
end
