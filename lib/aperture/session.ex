defmodule Aperture.Session do
  @moduledoc """
  One browser session: owns the driver (a Node/Playwright child on a Port), knows the current page
  state, and is the only place an action turns into a browser command. Every call is checked against
  the map here, and every attempt, performed or refused, is written to the audit log.
  """
  use GenServer
  alias Aperture.SiteMap

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def page_state, do: GenServer.call(__MODULE__, :page_state, 60_000)
  def look, do: GenServer.call(__MODULE__, :look, 60_000)
  def perform(name, args), do: GenServer.call(__MODULE__, {:perform, name, args}, 60_000)
  def reset, do: GenServer.call(__MODULE__, :reset, 60_000)

  @impl true
  def init(_) do
    node = System.find_executable("node") || raise "node not found"
    script = Application.app_dir(:aperture, "priv/driver/driver.mjs")

    port =
      Port.open({:spawn_executable, node}, [
        :binary,
        :exit_status,
        {:line, 4_000_000},
        args: [script]
      ])

    {:ok, %{port: port, map: SiteMap.get(), page_state: "unknown", seq: 0}, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, s) do
    {s, _} = goto_start(s)
    {:noreply, s}
  end

  @impl true
  def handle_call(:page_state, _from, s), do: {:reply, s.page_state, s}

  def handle_call(:look, _from, s) do
    {s, res} = driver(s, %{op: "observe"})
    s = settle(s, res)
    {:reply, view(s, res), s}
  end

  def handle_call(:reset, _from, s) do
    {s, res} = goto_start(s)
    {:reply, view(s, res), s}
  end

  def handle_call({:perform, name, args}, _from, s) do
    from = s.page_state
    args = Map.new(args, fn {k, v} -> {to_string(k), v} end)

    case SiteMap.check(s.map, from, name, args) do
      :ok ->
        {s, res} = driver(s, SiteMap.command(s.map.actions[name], args))
        s = settle(s, res)

        audit(%{
          action: name,
          args: args,
          from: from,
          to: s.page_state,
          ok: match?({:ok, _}, res)
        })

        case res do
          {:ok, _} -> {:reply, {:ok, view(s, res)}, s}
          {:error, why} -> {:reply, {:error, why}, s}
        end

      {:refuse, why} ->
        audit(%{action: name, args: args, from: from, refused: why})
        {:reply, {:error, why}, s}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, code}}, %{port: port} = s),
    do: {:stop, {:driver_exited, code}, s}

  def handle_info(_other, s), do: {:noreply, s}

  defp goto_start(s) do
    {s, res} = driver(s, %{op: "goto", url: s.map.origin <> s.map.start})
    {settle(s, res), res}
  end

  defp settle(s, {:ok, %{"url" => url}}), do: %{s | page_state: SiteMap.recognise(s.map, url)}
  defp settle(s, _), do: %{s | page_state: "unknown"}

  defp view(s, {:ok, obs}),
    do: %{
      state: s.page_state,
      available: SiteMap.actions_in(s.map, s.page_state),
      page: obs["aria"]
    }

  defp view(s, {:error, why}), do: %{state: s.page_state, available: [], error: why}

  # One command, one reply line. The driver's stdout carries only protocol lines.
  defp driver(s, cmd) do
    id = s.seq + 1
    port = s.port
    Port.command(port, [Jason.encode!(Map.put(cmd, :id, id)), "\n"])

    res =
      receive do
        {^port, {:data, {:eol, line}}} ->
          case Jason.decode(line) do
            {:ok, %{"id" => ^id, "ok" => true} = m} -> {:ok, m}
            {:ok, %{"id" => ^id, "error" => e}} -> {:error, e}
            other -> {:error, "bad reply from the driver: #{inspect(other)}"}
          end

        {^port, {:exit_status, code}} ->
          send(self(), {port, {:exit_status, code}})
          {:error, "the driver exited (#{code})"}
      after
        30_000 -> {:error, "the driver timed out"}
      end

    {%{s | seq: id}, res}
  end

  defp audit(entry) do
    line = Jason.encode!(Map.put(entry, :ts, DateTime.utc_now() |> DateTime.to_iso8601()))
    File.mkdir_p!(".local")
    File.write!(".local/audit.jsonl", line <> "\n", [:append])
  end
end
