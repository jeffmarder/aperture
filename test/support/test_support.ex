defmodule Aperture.TestSupport do
  @moduledoc "For integration tests: start the application on a given map, and talk MCP to it over HTTP."
  alias Aperture.{MapFile, Session, SiteMap}

  @finch __MODULE__.Finch

  @doc "Starts the application if needed and restarts the browser session on `map_path`."
  def start(map_path, wait \\ :known) do
    {:ok, _} = Application.ensure_all_started(:aperture)
    {:ok, _} = Application.ensure_all_started(:finch)

    # Under the application's supervisor, so it outlives the test that first asked for it.
    case Supervisor.start_child(Aperture.Supervisor, {Finch, name: @finch}) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    SiteMap.put(MapFile.load!(map_path))
    # Not GenServer.stop: a child that exits is counted against the supervisor's restart limit.
    :ok = Supervisor.terminate_child(Aperture.Supervisor, Session)
    {:ok, _} = Supervisor.restart_child(Aperture.Supervisor, Session)
    if wait == :known, do: wait_ready(100), else: wait_up(100)
  end

  # The session answers once it has finished starting, whatever state the page is in.
  defp wait_up(0), do: raise("the browser session did not come up")

  defp wait_up(n) do
    try do
      Session.page_state()
    catch
      :exit, _ ->
        Process.sleep(150)
        wait_up(n - 1)
    end
  end

  defp wait_ready(0), do: raise("the browser session did not come up")

  defp wait_ready(n) do
    state =
      try do
        Session.page_state()
      catch
        :exit, _ -> "unknown"
      end

    if state == "unknown" do
      Process.sleep(150)
      wait_ready(n - 1)
    end
  end

  @doc "An initialised MCP connection to the running broker."
  def connect do
    c = %{url: "http://127.0.0.1:#{Aperture.port()}/mcp", session: nil}

    {c, %{"result" => _}} =
      rpc(c, "initialize", %{
        protocolVersion: "2025-06-18",
        capabilities: %{},
        clientInfo: %{name: "integration-test", version: "0"}
      })

    post(c, %{jsonrpc: "2.0", method: "notifications/initialized"})
    c
  end

  @doc "The names of the tools the broker lists, sorted."
  def tools(c) do
    {_, %{"result" => %{"tools" => tools}}} = rpc(c, "tools/list", %{})
    tools |> Enum.map(& &1["name"]) |> Enum.sort()
  end

  @doc "Calls a tool. {:ok, view} with the decoded reply, or {:error, text} for any refusal or failure."
  def call(c, name, args \\ %{}) do
    case rpc(c, "tools/call", %{name: name, arguments: args}) do
      {_, %{"error" => e}} -> {:error, get_in(e, ["data", "message"]) || e["message"]}
      {_, %{"result" => %{"isError" => true, "content" => [%{"text" => t} | _]}}} -> {:error, t}
      {_, %{"result" => %{"content" => [%{"text" => t} | _]}}} -> {:ok, Jason.decode!(t)}
    end
  end

  @doc """
  Waits for an action to be held, then approves or refuses it through the control room, as a
  person would. Returns the held action. `after_ms` is how long the person takes.
  """
  def decide_when_held(decision, after_ms \\ 0, tries \\ 200)
      when decision in [:approve, :refuse] do
    # The session may be starting, or starting again: that is "nothing held yet".
    held =
      try do
        Aperture.Session.held()
      catch
        :exit, _ -> nil
      end

    case held do
      nil when tries > 0 ->
        Process.sleep(100)
        decide_when_held(decision, after_ms, tries - 1)

      nil ->
        raise "nothing was held"

      held ->
        Process.sleep(after_ms)
        303 = control_post(%{t: Aperture.ControlRoom.token(), id: held.id, decision: decision})
        held
    end
  end

  @doc "POSTs a form to the control room; returns the status."
  def control_post(form) do
    {:ok, resp} =
      Finch.build(
        :post,
        "http://127.0.0.1:#{Aperture.ControlRoom.port()}/decide",
        [{"content-type", "application/x-www-form-urlencoded"}],
        URI.encode_query(form)
      )
      |> Finch.request(@finch)

    resp.status
  end

  @doc "GETs the control room with the token; returns its HTML."
  def control_page do
    {:ok, %{status: 200, body: body}} =
      Finch.build(:get, Aperture.ControlRoom.url()) |> Finch.request(@finch)

    body
  end

  @doc "GETs the control room's newest frame with the given token; returns {status, body}."
  def control_frame(token) do
    {:ok, resp} =
      Finch.build(:get, "http://127.0.0.1:#{Aperture.ControlRoom.port()}/frame?t=#{token}")
      |> Finch.request(@finch)

    {resp.status, resp.body}
  end

  @doc "The last line of the audit log, decoded."
  def last_audit do
    ".local/audit.jsonl"
    |> File.read!()
    |> String.split("\n", trim: true)
    |> List.last()
    |> Jason.decode!()
  end

  defp rpc(c, method, params) do
    {c, body} =
      post(c, %{
        jsonrpc: "2.0",
        id: System.unique_integer([:positive]),
        method: method,
        params: params
      })

    {c, body}
  end

  defp post(c, message) do
    headers =
      [
        {"content-type", "application/json"},
        {"accept", "application/json, text/event-stream"},
        {"mcp-protocol-version", "2025-06-18"}
      ] ++ if(c.session, do: [{"mcp-session-id", c.session}], else: [])

    {:ok, resp} =
      Finch.build(:post, c.url, headers, Jason.encode!(message))
      |> Finch.request(@finch, receive_timeout: 60_000)

    session =
      Enum.find_value(resp.headers, c.session, fn {k, v} -> if k == "mcp-session-id", do: v end)

    {%{c | session: session}, decode(resp)}
  end

  # A reply is JSON, or an event stream whose last data line is the JSON.
  defp decode(%{body: ""}), do: nil

  defp decode(%{headers: headers, body: body}) do
    if Enum.any?(headers, fn {k, v} -> k == "content-type" and v =~ "event-stream" end) do
      body
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "data:"))
      |> Enum.map(&String.trim(String.trim_leading(&1, "data:")))
      |> Enum.reject(&(&1 == ""))
      |> List.last()
      |> Jason.decode!()
    else
      Jason.decode!(body)
    end
  end
end
