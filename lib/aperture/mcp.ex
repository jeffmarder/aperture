defmodule Aperture.MCP do
  @moduledoc """
  The MCP face of a session. Every action in the map is a tool, on every page, and the list never
  changes: the session refuses (and audits) a call the current page does not expose. Anything not
  in the map is not a tool at all.

  Two tools are not from the map, and neither touches the site. `report` is present when the
  agent is doing a run of a job that asks for a result, and takes that job's columns.
  `request_action` is present during any run: the agent says what it needed that no action does,
  and that goes to whoever writes the map. Asking makes nothing available.

  The list used to follow the page state. Claude Code picked the change up a step late, and in the
  container most runs failed for it (docs/spikes/stack3.md).
  """
  use Anubis.Server, name: "aperture", version: "0.0.0", capabilities: [:tools]

  alias Anubis.Server.Response
  alias Aperture.{Session, SiteMap}

  @impl true
  def init(_client_info, frame) do
    frame =
      tool(frame, "look",
        description:
          "Read the current page (read-only): which page it is, which actions are available on it, and its accessibility tree.",
        input_schema: %{}
      )

    frame =
      Enum.reduce(SiteMap.get().actions, frame, fn {name, action}, f ->
        schema =
          Map.new(action.params, fn
            {p, %{type: :date}} ->
              {String.to_atom(p),
               {:required, {:meta, :string, description: "A date, as YYYY-MM-DD"}}}

            {p, _} ->
              {String.to_atom(p), {:required, :string}}
          end)

        tool(f, name, description: action.description, input_schema: schema)
      end)

    frame =
      case Aperture.Jobs.report_columns() do
        [] ->
          frame

        columns ->
          tool(frame, "report",
            description:
              "Report the result of this task, once, when you have finished: one text for each column. Use an empty text where you found nothing. It changes nothing on the site. Reporting again replaces what you reported.",
            input_schema: Map.new(columns, &{String.to_atom(&1), {:required, :string}})
          )
      end

    frame =
      if Aperture.Jobs.reporting() do
        tool(frame, "request_action",
          description:
            "Use this when the task needs something that none of your tools does. Say in `need` what you needed to do and on which page. It goes to the people who maintain these tools. It changes nothing on the site and makes nothing new available in this session: afterwards carry on with what you can do, or finish.",
          input_schema: %{need: {:required, :string}}
        )
      else
        frame
      end

    {:ok, frame}
  end

  @doc "Every name that can be a tool now. A call to any other name is to nothing."
  def tool_names do
    aside =
      cond do
        is_nil(Aperture.Jobs.reporting()) -> []
        Aperture.Jobs.report_columns() == [] -> ["request_action"]
        true -> ["request_action", "report"]
      end

    ["look" | Map.keys(SiteMap.get().actions)] ++ aside
  end

  # The schema is what the agent is shown. The library would also check each call against it, and
  # answer a call that fails without the broker hearing of it: an attempt nobody recorded. So the
  # library's check is replaced by one that passes everything, and the broker checks and records.
  defp tool(frame, name, opts) do
    frame = register_tool(frame, name, opts)
    pass = fn args -> {:ok, args} end
    %{frame | tools: Map.update!(frame.tools, name, &%{&1 | validate_input: pass})}
  end

  @impl true
  def handle_tool_call("look", _args, frame), do: {:reply, reply(Session.look()), frame}

  def handle_tool_call("report", args, frame) do
    case Aperture.Jobs.report(args) do
      :ok -> {:reply, reply(%{reported: true}), frame}
      {:error, why} -> {:reply, Response.error(Response.tool(), why), frame}
    end
  end

  def handle_tool_call("request_action", args, frame) do
    case Aperture.Jobs.ask(args) do
      :ok -> {:reply, reply(%{passed_on: true}), frame}
      {:error, why} -> {:reply, Response.error(Response.tool(), why), frame}
    end
  end

  def handle_tool_call(name, args, frame) do
    case Session.perform(name, args) do
      {:ok, view} -> {:reply, reply(view), frame}
      {:error, why} -> {:reply, Response.error(Response.tool(), to_string(why)), frame}
    end
  end

  defp reply(view), do: Response.text(Response.tool(), Jason.encode!(view))
end
