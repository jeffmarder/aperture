defmodule Aperture.Session do
  @moduledoc """
  One browser session: owns the driver (a Node/Playwright child on a Port), knows the current page
  state, and is the only place an action turns into browser commands. Every call is checked against
  the map here, and every attempt, performed, held or refused, is written to the audit log.

  A commit action is not performed when it is called. It is held, with the page as it was, until a
  person approves or refuses it (`decide/3`). While one is held nothing else can be done. The
  caller waits a while for the decision; after that it is told the action is still held, and
  `look` shows the outcome. A held action is lost if the session restarts: it is then not done.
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
  def look, do: GenServer.call(__MODULE__, :look, hold_wait_ms() + 60_000)
  def reset, do: GenServer.call(__MODULE__, :reset, 60_000)

  def perform(name, args),
    do: GenServer.call(__MODULE__, {:perform, name, args}, hold_wait_ms() + 60_000)

  @doc """
  Starts the browser session again on another map, already loaded and checked. Returns when the
  new session has opened its start page (and signed in, where the map has a login). Anything the
  old session held is lost. `credential` names the stored credential to sign in with; without
  one the session uses the broker's environment, if that has one.
  """
  def switch(map, credential \\ nil) do
    SiteMap.put(map)
    Application.put_env(:aperture, :session_credential, credential)
    :ok = Supervisor.terminate_child(Aperture.Supervisor, __MODULE__)
    {:ok, _} = Supervisor.restart_child(Aperture.Supervisor, __MODULE__)
    _ = page_state()
    :ok
  end

  @doc """
  Writes to the audit log a call that is not an action on the site: the agent's report of a
  result, its request for an action the map lacks, or (`:unknown`) a call to a name that is no
  tool at all. `problem` is why it was refused, if it was. Returns the page's state and address.
  """
  def noted(name, values, problem),
    do: GenServer.call(__MODULE__, {:noted, name, values, problem}, 60_000)

  @doc "The run's id, the page's state and address, and where its frames are (nil without a screencast)."
  def info, do: GenServer.call(__MODULE__, :info, 60_000)

  @doc "The action waiting for a person, or nil."
  def held, do: GenServer.call(__MODULE__, :held, 60_000)

  @doc "A person's decision on the held action `id`: :approve or :refuse. `by` names them in the audit log. :ok, or {:error, :not_held}."
  def decide(id, decision, by) when decision in [:approve, :refuse],
    do: GenServer.call(__MODULE__, {:decide, id, decision, by}, 60_000)

  @doc """
  How long a caller waits for a person before it is told the action is still held. It must stay
  well under the MCP library's request timeout (30 s by default), or the caller gets an error.
  """
  def hold_wait_ms, do: Application.get_env(:aperture, :hold_wait_ms, 20_000)

  @doc "How long an action stays held. After that it is refused without a person."
  def hold_expiry_ms, do: Application.get_env(:aperture, :hold_expiry_ms, 600_000)

  @impl true
  def init(_) do
    # One run per start of the session. Every audit entry carries it, with the page's address.
    Process.put(
      :run,
      "#{System.os_time(:millisecond)}-#{Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)}"
    )

    node = System.find_executable("node") || raise "node not found"
    script = Application.app_dir(:aperture, "priv/driver/driver.mjs")
    frames = frames_dir(Process.get(:run))

    port =
      Port.open({:spawn_executable, node}, [
        :binary,
        :exit_status,
        {:line, 4_000_000},
        args: [script],
        env: if(frames, do: [{~c"APERTURE_FRAMES_DIR", String.to_charlist(frames)}], else: [])
      ])

    s = %{
      port: port,
      map: SiteMap.get(),
      page_state: "unknown",
      seq: 0,
      held: nil,
      last: nil,
      stuck: MapSet.new(),
      login_error: nil,
      # The name of a stored credential, or nil. Never the credential: a crash prints this.
      credential: Application.get_env(:aperture, :session_credential)
    }

    {:ok, s, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, s) do
    {s, _} = goto_start(s)
    {:noreply, s}
  end

  @impl true
  def handle_call(:page_state, _from, s), do: {:reply, s.page_state, s}

  # Not an action on the site: nothing is sent to the driver.
  def handle_call({:noted, name, values, problem}, _from, s) do
    entry = %{action: name, args: stringify(values), from: s.page_state}

    audit(
      case {name, problem} do
        {_, :unknown} -> Map.put(entry, :refused, "there is no action called #{name}")
        {"report", _} -> entry |> Map.put(:report, true) |> put_if(problem, :refused, problem)
        _ -> entry |> Map.put(:request, true) |> put_if(problem, :refused, problem)
      end
    )

    {:reply, %{state: s.page_state, url: Process.get(:url)}, s}
  end

  def handle_call(:info, _from, s) do
    info = %{
      run: Process.get(:run),
      state: s.page_state,
      url: Process.get(:url),
      frames: Process.get(:frames),
      login_error: s.login_error
    }

    {:reply, info, s}
  end

  def handle_call(:held, _from, s), do: {:reply, s.held && Map.delete(s.held, :waiters), s}

  # While an action is held, a look waits for the decision like the call that asked for it.
  def handle_call(:look, from, %{held: %{}} = s), do: {:noreply, wait(s, from, :look)}

  def handle_call(:look, _from, %{login_error: why} = s) when is_binary(why),
    do: {:reply, view(s, {:error, why}), s}

  def handle_call(:look, _from, s) do
    {s, obs} = settle(s, [])
    {:reply, view(s, obs), s}
  end

  def handle_call(:reset, _from, s) do
    {s, obs} =
      goto_start(release(s, {:error, "the session was reset; the held action was not done"}))

    {:reply, view(s, obs), s}
  end

  def handle_call({:perform, name, args}, _from, %{held: %{action: held}} = s) do
    why = "#{held} is waiting for a person's decision; nothing else can be done until then"
    audit(%{action: name, args: stringify(args), from: s.page_state, refused: why})
    {:reply, {:error, why}, s}
  end

  def handle_call({:perform, name, args}, from, s) do
    args = stringify(args)

    case SiteMap.check(s.map, s.page_state, name, args) do
      :ok ->
        {s, reply} = execute(%{s | last: nil}, name, args, %{})
        {:reply, reply, s}

      :hold ->
        {s, obs, _} = recognise(s)
        id = Base.url_encode64(:crypto.strong_rand_bytes(9))

        held = %{
          id: id,
          action: name,
          args: args,
          from: s.page_state,
          since: now(),
          expires:
            DateTime.utc_now()
            |> DateTime.add(hold_expiry_ms(), :millisecond)
            |> DateTime.to_iso8601(),
          page: page_of(obs),
          waiters: []
        }

        audit(%{action: name, args: args, from: s.page_state, held: id})
        Process.send_after(self(), {:hold_expired, id}, hold_expiry_ms())
        {:noreply, wait(%{s | held: held, last: nil}, from, :perform)}

      {:refuse, why} ->
        audit(%{action: name, args: args, from: s.page_state, refused: why})
        {:reply, {:error, why}, s}
    end
  end

  def handle_call({:decide, id, decision, by}, _from, %{held: %{id: id} = held} = s) do
    mark = %{held: id, decision: to_string(decision), by: by}

    {s, reply} =
      case decision do
        :refuse ->
          audit(Map.merge(%{action: held.action, args: held.args, from: held.from}, mark))
          {s, {:error, "a person refused #{held.action}; it was not done"}}

        :approve ->
          # The approval was for the page the person was shown. If it is another state now, stop.
          {s, _obs, state} = recognise(s)

          if state == held.from do
            execute(s, held.action, held.args, mark)
          else
            why = "#{held.action} was approved, but the page changed (#{state}); it was not done"

            audit(
              Map.merge(%{action: held.action, args: held.args, from: state, refused: why}, mark)
            )

            {%{s | page_state: state}, {:error, why}}
          end
      end

    outcome =
      case reply do
        {:ok, _} -> "approved and done"
        {:error, why} -> why
      end

    s = release(%{s | last: %{action: held.action, outcome: outcome}}, reply)
    {:reply, :ok, s}
  end

  def handle_call({:decide, _, _, _}, _from, s), do: {:reply, {:error, :not_held}, s}

  @impl true
  def handle_info({port, {:exit_status, code}}, %{port: port} = s),
    do: {:stop, {:driver_exited, code}, s}

  # A caller has waited long enough: tell it the action is still held.
  def handle_info({:wait_over, ref}, %{held: %{waiters: waiters} = held} = s) do
    case List.keytake(waiters, ref, 0) do
      {{_, from, kind}, rest} ->
        view = view(s, nil)
        GenServer.reply(from, if(kind == :look, do: view, else: {:ok, view}))
        {:noreply, %{s | held: %{held | waiters: rest}}}

      nil ->
        {:noreply, s}
    end
  end

  # Nobody decided in time: the held action is refused.
  def handle_info({:hold_expired, id}, %{held: %{id: id} = held} = s) do
    why = "#{held.action} waited too long for a person's decision and was not done"
    audit(%{action: held.action, args: held.args, from: held.from, held: id, refused: why})
    {:noreply, release(%{s | last: %{action: held.action, outcome: why}}, {:error, why})}
  end

  def handle_info(_other, s), do: {:noreply, s}

  # --- holding --------------------------------------------------------------------------------

  defp wait(%{held: held} = s, from, kind) do
    ref = make_ref()
    Process.send_after(self(), {:wait_over, ref}, hold_wait_ms())
    %{s | held: %{held | waiters: held.waiters ++ [{ref, from, kind}]}}
  end

  # The held action is over: answer everyone who was waiting on it.
  defp release(%{held: nil} = s, _reply), do: s

  defp release(%{held: held} = s, reply) do
    s = %{s | held: nil}

    looked =
      if Enum.any?(held.waiters, &(elem(&1, 2) == :look)), do: view(s, elem(recognise(s), 1))

    for {_ref, from, kind} <- held.waiters,
        do: GenServer.reply(from, if(kind == :look, do: looked, else: reply))

    s
  end

  # --- acting ---------------------------------------------------------------------------------

  # Runs an action that has passed every check. `mark` is added to its audit entry.
  defp execute(s, name, args, mark) do
    from = s.page_state
    action = s.map.actions[name]
    s = clear(s)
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
      |> Map.merge(mark)
      |> put_if(failed, :error, failed)
      |> put_if(astray, :expected, action.leads_to)
    )

    cond do
      failed ->
        {s, {:error, "#{name} failed at step #{done + 1}: #{failed}"}}

      astray ->
        {s, {:ok, Map.put(view(s, obs), :note, "the page is not where #{name} should lead")}}

      true ->
        {s, {:ok, view(s, obs)}}
    end
  end

  # The steps of one action, in order, stopping at the first that fails.
  defp run(s, [], done), do: {s, done, nil}

  # A day in a calendar the page draws: read the month it shows, then do what gets to the day.
  defp run(s, [%{op: "pick", calendar: name, date: date} | rest], done) do
    calendar = s.map.calendars[name]

    with {s, {:ok, %{"text" => shown}}} <- driver(s, SiteMap.month_shown(calendar)),
         {s, {:ok, commands}} <- {s, SiteMap.pick(calendar, date, shown)},
         {s, _, nil} <- run(s, commands, 0) do
      run(s, rest, done + 1)
    else
      {s, {:error, why}} -> {s, done, why}
      {s, _, why} -> {s, done, why}
    end
  end

  defp run(s, [cmd | rest], done) do
    case driver(s, cmd) do
      {s, {:ok, _}} -> run(s, rest, done + 1)
      {s, {:error, why}} -> {s, done, why}
    end
  end

  defp goto_start(s) do
    s = sign_in(s)

    if s.login_error do
      {%{s | page_state: "unknown"}, {:error, s.login_error}}
    else
      {s, _} = driver(s, %{op: "goto", url: s.map.origin <> s.map.start})
      arrived(settle(s, []))
    end
  end

  # The driver's own test of a sign-in (no password field is left) can pass when the site sent it
  # back to the first step. The real test is that the start page is a page the map knows.
  defp arrived({%{map: %{login: login}, page_state: "unknown"} = s, _obs})
       when is_binary(login) do
    why =
      "the broker did not arrive signed in at a page the map knows; the sign-in probably failed"

    audit(%{login: true, ok: false, error: why})
    {%{s | login_error: why}, {:error, why}}
  end

  defp arrived(result), do: result

  # Where the map has a login, signs in before the agent's page exists. The credential goes to the
  # driver and nowhere else; the audit entry says only whether it worked.
  defp sign_in(%{map: %{login: nil}} = s), do: s

  defp sign_in(s) do
    {s, result} =
      case Aperture.Credentials.fetch(s.credential, s.map) do
        {:ok, c} ->
          driver(s, %{
            op: "login",
            url: s.map.origin <> s.map.login,
            username: c.username,
            password: c.password
          })

        :none ->
          {s, {:error, "the map needs a login and the broker has no credential"}}

        {:error, why} ->
          {s, {:error, why}}
      end

    case result do
      {:ok, _} ->
        audit(put_if(%{login: true, ok: true}, s.credential, :credential, s.credential))
        %{s | login_error: nil}

      {:error, why} ->
        audit(
          put_if(%{login: true, ok: false, error: why}, s.credential, :credential, s.credential)
        )

        %{s | login_error: "the broker could not sign in: #{why}"}
    end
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
    s = clear(s)

    case driver(s, %{op: "observe", frames: s.map.frames}) do
      {s, {:ok, %{"url" => url}} = obs} ->
        Process.put(:url, url)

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

  # Gets the map's dismissals out of the way: for each one whose container is on the page, clicks
  # its one button inside that container. Nobody asks for this; the map lists it and the audit log
  # records it. A dismissal that cannot be done is recorded once and left.
  defp clear(s, rounds \\ 5)
  defp clear(s, 0), do: s

  defp clear(s, rounds) do
    {s, clicked?} =
      Enum.reduce(s.map.dismiss, {s, false}, fn d, {s, any?} ->
        within = SiteMap.command(d.within)

        with {s, {:ok, %{"count" => 1}}} <- driver(s, Map.put(within, :op, "count")),
             cmd = Map.merge(SiteMap.command(d.click), %{op: "click", within: within, wait_ms: 0}),
             {s, {:ok, _}} <- driver(s, cmd) do
          audit(%{dismiss: d.name, ok: true})
          {%{s | stuck: MapSet.delete(s.stuck, d.name)}, true}
        else
          {s, {:ok, %{"count" => _}}} ->
            {%{s | stuck: MapSet.delete(s.stuck, d.name)}, any?}

          {s, {:error, why}} ->
            if d.name not in s.stuck, do: audit(%{dismiss: d.name, ok: false, error: why})
            {%{s | stuck: MapSet.put(s.stuck, d.name)}, any?}
        end
      end)

    if clicked?, do: clear(s, rounds - 1), else: s
  end

  defp present?(s, has) do
    Enum.reduce_while(has, {s, true}, fn el, {s, _} ->
      case driver(s, Map.put(SiteMap.command(el), :op, "count")) do
        {s, {:ok, %{"count" => n}}} when n >= 1 -> {:cont, {s, true}}
        {s, _} -> {:halt, {s, false}}
      end
    end)
  end

  # What the agent is shown. While an action is held nothing is available.
  defp view(%{held: %{} = held} = s, _obs) do
    %{
      state: s.page_state,
      available: [],
      held: Map.take(held, [:action, :args, :since]),
      note:
        "#{held.action} is waiting for a person's approval and has not been done. Nothing else can be done until they decide. Call look to wait for the decision."
    }
  end

  defp view(s, {:ok, obs}) do
    put_if(
      %{
        state: s.page_state,
        available: SiteMap.actions_in(s.map, s.page_state),
        page: obs["aria"]
      },
      s.last,
      :last_decision,
      s.last
    )
  end

  defp view(s, {:error, why}), do: %{state: s.page_state, available: [], error: why}

  defp page_of({:ok, obs}), do: obs["aria"]
  defp page_of(_), do: nil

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

  # Where this run's screencast goes, or nil when APERTURE_SCREENCAST is 0. Frames show the site's
  # pages, so they stay under .local/. Only the newest few runs are kept.
  defp frames_dir(run) do
    if System.get_env("APERTURE_SCREENCAST", "1") in ~w(0 false off no) do
      nil
    else
      root = Path.expand(".local/frames")
      File.mkdir_p!(root)

      for old <- root |> File.ls!() |> Enum.sort(:desc) |> Enum.drop(9),
          do: File.rm_rf(Path.join(root, old))

      dir = Path.join(root, run)
      Process.put(:frames, dir)
      dir
    end
  end

  defp stringify(args), do: Map.new(args, fn {k, v} -> {to_string(k), v} end)

  defp put_if(map, falsy, _k, _v) when falsy in [nil, false], do: map
  defp put_if(map, _, k, v), do: Map.put(map, k, v)

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp audit(entry) do
    File.mkdir_p!(".local")

    entry = Map.merge(entry, %{ts: now(), run: Process.get(:run), url: Process.get(:url)})
    File.write!(".local/audit.jsonl", Jason.encode!(entry) <> "\n", [:append])
  end
end
