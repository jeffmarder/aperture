defmodule ApertureSpike.Session do
  @moduledoc """
  One browser session: owns the hand (a Node/Playwright child on a Port), knows the current page
  state, and is the only place an affordance turns into a browser action. Checks the whitelist
  itself, whatever the MCP layer did, and writes every attempt to the audit log.
  """
  use GenServer
  require Logger
  alias ApertureSpike.SiteMap

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def page_state, do: GenServer.call(__MODULE__, :page_state, 60_000)
  def affordances, do: SiteMap.affordances_in(page_state())
  def look, do: GenServer.call(__MODULE__, :look, 60_000)
  def perform(name, args), do: GenServer.call(__MODULE__, {:perform, name, args}, 60_000)
  def reset, do: GenServer.call(__MODULE__, :reset, 60_000)

  @impl true
  def init(_) do
    node = System.find_executable("node") || raise "node not found"
    hand = Path.expand("hand/hand.mjs", File.cwd!())

    port =
      Port.open({:spawn_executable, node}, [
        :binary,
        :exit_status,
        {:line, 4_000_000},
        args: [hand]
      ])

    {:ok, %{port: port, page_state: "unknown", seq: 0}, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, s) do
    {s, _} = goto_start(s)
    {:noreply, s}
  end

  @impl true
  def handle_call(:page_state, _from, s), do: {:reply, s.page_state, s}

  def handle_call(:look, _from, s) do
    {s, res} = hand(s, %{op: "observe"})
    s = settle(s, res)
    {:reply, view(s, res), s}
  end

  def handle_call(:reset, _from, s) do
    {s, res} = goto_start(s)
    {:reply, view(s, res), s}
  end

  def handle_call({:perform, name, args}, _from, s) do
    from = s.page_state

    if name in SiteMap.affordances_in(from) do
      aff = SiteMap.map().affordances[name]
      {s, res} = hand(s, command(aff.act, args))
      s = settle(s, res)

      audit(%{
        affordance: name,
        args: args,
        from: from,
        to: s.page_state,
        ok: match?({:ok, _}, res)
      })

      case res do
        {:ok, _} -> {:reply, {:ok, %{from: from, view: view(s, res)}}, s}
        {:error, why} -> {:reply, {:error, why}, s}
      end
    else
      audit(%{affordance: name, args: args, from: from, denied: "not available in this state"})
      {:reply, {:error, "no such affordance in state #{from}: #{name}"}, s}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, code}}, %{port: port} = s),
    do: {:stop, {:hand_exited, code}, s}

  def handle_info(_other, s), do: {:noreply, s}

  defp goto_start(s) do
    {s, res} = hand(s, %{op: "goto", url: ApertureSpike.origin() <> SiteMap.map().start})
    {settle(s, res), res}
  end

  defp settle(s, {:ok, %{"url" => url}}), do: moved(s, SiteMap.recognise(url))
  defp settle(s, _), do: moved(s, "unknown")

  # A new page state means a new tool list: tell every connected MCP session.
  defp moved(%{page_state: same} = s, same), do: s

  defp moved(s, new) do
    for pid <- :pg.get_members(ApertureSpike.PG, :mcp_sessions),
        do: send(pid, {:send_notification, "notifications/tools/list_changed", %{}})

    %{s | page_state: new}
  end

  defp view(s, {:ok, obs}),
    do: %{
      state: s.page_state,
      affordances: SiteMap.affordances_in(s.page_state),
      page: obs["aria"]
    }

  defp view(s, {:error, why}), do: %{state: s.page_state, affordances: [], error: why}

  defp command(act, args) do
    Map.new(act, fn
      {k, {:param, p}} -> {k, args[p] || args[to_string(p)]}
      kv -> kv
    end)
  end

  # One command, one reply line. The hand's stdout carries only protocol lines.
  defp hand(s, cmd) do
    id = s.seq + 1
    port = s.port
    Port.command(port, [Jason.encode!(Map.put(cmd, :id, id)), "\n"])

    res =
      receive do
        {^port, {:data, {:eol, line}}} ->
          case Jason.decode(line) do
            {:ok, %{"id" => ^id, "ok" => true} = m} -> {:ok, m}
            {:ok, %{"id" => ^id, "error" => e}} -> {:error, e}
            other -> {:error, "bad reply from the hand: #{inspect(other)}"}
          end

        {^port, {:exit_status, code}} ->
          send(self(), {port, {:exit_status, code}})
          {:error, "the hand exited (#{code})"}
      after
        30_000 -> {:error, "the hand timed out"}
      end

    {%{s | seq: id}, res}
  end

  defp audit(entry) do
    line = Jason.encode!(Map.put(entry, :ts, DateTime.utc_now() |> DateTime.to_iso8601()))
    File.mkdir_p!(".local")
    File.write!(".local/audit.jsonl", line <> "\n", [:append])
  end
end
