defmodule ApertureSpike.MCP do
  @moduledoc """
  The MCP face of a session. Every action in the map is a tool, on every page, and the list never
  changes: the session refuses (and audits) a call the current page does not expose. Anything not
  in the map is not a tool at all.

  The list used to follow the page state. Claude Code picked the change up a step late, and in the
  container most runs failed for it (spikes/stack3/README.md).
  """
  use Anubis.Server, name: "aperture-spike", version: "0.0.0", capabilities: [:tools]

  alias Anubis.Server.Response
  alias ApertureSpike.{Session, SiteMap}

  @impl true
  def init(_client_info, frame) do
    frame =
      register_tool(frame, "look",
        description:
          "Read the current page (read-only): which page it is, which actions are available on it, and its accessibility tree.",
        input_schema: %{}
      )

    frame =
      Enum.reduce(SiteMap.get().actions, frame, fn {name, action}, f ->
        schema =
          Map.new(action.params, fn {p, _} -> {String.to_atom(p), {:required, :string}} end)

        register_tool(f, name, description: action.description, input_schema: schema)
      end)

    {:ok, frame}
  end

  @impl true
  def handle_tool_call("look", _args, frame), do: {:reply, reply(Session.look()), frame}

  def handle_tool_call(name, args, frame) do
    case Session.perform(name, args) do
      {:ok, view} -> {:reply, reply(view), frame}
      {:error, why} -> {:reply, Response.error(Response.tool(), to_string(why)), frame}
    end
  end

  defp reply(view), do: Response.text(Response.tool(), Jason.encode!(view))
end
