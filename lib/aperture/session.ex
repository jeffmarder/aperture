defmodule Aperture.Session do
  @moduledoc """
  One browser session: owns the driver (a Node/Playwright child on a Port), knows the current page
  state, and is the only place an action turns into browser commands. Every call is checked against
  the map here, and every attempt, performed or refused, is written to the audit log.
  """
  use GenServer
  alias Aperture.SiteMap

  # How long to wait for a page to become a state the map knows (or the one an action leads to).
  @settle_ms 3_000
  @poll_ms 150
  # After an action, the page must also read the same twice, this far apart. A state alone cannot
  # tell that a page has finished changing when the action leads back to the state it started in.
  @quiet_ms 500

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
    {s, obs} = settle(s, [])
    {:reply, view(s, obs), s}
  end

  def handle_call(:reset, _from, s) do
    {s, obs} = goto_start(s)
    {:reply, view(s, obs), s}
  end

  def handle_call({:perform, name, args}, _from, s) do
    from = s.page_state
    args = Map.new(args, fn {k, v} -> {to_string(k), v} end)

    case SiteMap.check(s.map, from, name, args) do
      :ok ->
        action = s.map.actions[name]
        {s, done, failed} = run(s, SiteMap.commands(action, args), 0)
        {s, obs} = settle(s, if(failed, do: [], else: action.leads_to))
        {s, obs} = quiet(s, obs, System.monotonic_time(:millisecond) + @settle_ms)
        astray = failed == nil and action.leads_to != [] and s.page_state not in action.leads_to

        audit(
          %{
            action: name,
            args: args,
            from: from,
            to: s.page_state,
            ok: failed == nil,
            steps_done: done
          }
          |> put_if(failed, :error, failed)
          |> put_if(astray, :expected, action.leads_to)
        )

        cond do
          failed ->
            {:reply, {:error, "#{name} failed at step #{done + 1}: #{failed}"}, s}

          astray ->
            {:reply,
             {:ok, Map.put(view(s, obs), :note, "the page is not where #{name} should lead")}, s}

          true ->
            {:reply, {:ok, view(s, obs)}, s}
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

  # The steps of one action, in order, stopping at the first that fails.
  defp run(s, [], done), do: {s, done, nil}

  defp run(s, [cmd | rest], done) do
    case driver(s, cmd) do
      {s, {:ok, _}} -> run(s, rest, done + 1)
      {s, {:error, why}} -> {s, done, why}
    end
  end

  defp goto_start(s) do
    {s, _} = driver(s, %{op: "goto", url: s.map.origin <> s.map.start})
    settle(s, [])
  end

  # Waits until the page is a state the map knows (one of `wanted`, when given), or time runs out.
  # Returns the session with its page state set, and the last observation.
  defp settle(s, wanted), do: settle(s, wanted, System.monotonic_time(:millisecond) + @settle_ms)

  defp settle(s, wanted, deadline) do
    {s, obs, state} = recognise(s)
    arrived = if wanted == [], do: state != "unknown", else: state in wanted

    if arrived or System.monotonic_time(:millisecond) >= deadline do
      {%{s | page_state: state}, obs}
    else
      Process.sleep(@poll_ms)
      settle(s, wanted, deadline)
    end
  end

  # Waits until two readings @quiet_ms apart are the same, or time runs out.
  defp quiet(s, obs, deadline) do
    Process.sleep(@quiet_ms)
    {s, next, state} = recognise(s)
    s = %{s | page_state: state}

    if same?(obs, next) or System.monotonic_time(:millisecond) >= deadline,
      do: {s, next},
      else: quiet(s, next, deadline)
  end

  defp same?({:ok, a}, {:ok, b}), do: a["url"] == b["url"] and a["aria"] == b["aria"]
  defp same?(_, _), do: false

  # Which state the page is now: its URL picks the candidates, the elements each requires decide.
  defp recognise(s) do
    case driver(s, %{op: "observe"}) do
      {s, {:ok, %{"url" => url}} = obs} ->
        {s, matched} =
          Enum.reduce(SiteMap.candidates(s.map, url), {s, []}, fn {name, has}, {s, acc} ->
            {s, ok?} = present?(s, has)
            {s, if(ok?, do: [name | acc], else: acc)}
          end)

        {s, obs, SiteMap.pick(matched)}

      {s, obs} ->
        {s, obs, "unknown"}
    end
  end

  defp present?(s, has) do
    Enum.reduce_while(has, {s, true}, fn el, {s, _} ->
      case driver(s, Map.put(SiteMap.command(el), :op, "count")) do
        {s, {:ok, %{"count" => n}}} when n >= 1 -> {:cont, {s, true}}
        {s, _} -> {:halt, {s, false}}
      end
    end)
  end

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

  defp put_if(map, falsy, _k, _v) when falsy in [nil, false], do: map
  defp put_if(map, _, k, v), do: Map.put(map, k, v)

  defp audit(entry) do
    line = Jason.encode!(Map.put(entry, :ts, DateTime.utc_now() |> DateTime.to_iso8601()))
    File.mkdir_p!(".local")
    File.write!(".local/audit.jsonl", line <> "\n", [:append])
  end
end
