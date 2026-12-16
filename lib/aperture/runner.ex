defmodule Aperture.Runner do
  @moduledoc """
  Does the runs, one at a time, oldest first. For each: the browser session starts again on the
  job's map, the agent is started with the job's instructions, and what it answers is kept. A run
  is not over while an action of its is still waiting for a person: the next run would start a
  new session, and the held action would be lost.

  The agent is Claude Code in the container (`Aperture.Agent`) unless the application's
  environment names another function, as the tests do.
  """
  use GenServer
  require Logger
  alias Aperture.{Jobs, Session}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Tells the runner there may be something to do. Harmless when it is not running."
  def poke, do: GenServer.cast(__MODULE__, :next)

  @doc "Stops a run: a queued one never starts, the running one's agent is killed."
  def stop(run_id), do: GenServer.call(__MODULE__, {:stop, run_id}, 30_000)

  @impl true
  def init(_) do
    Jobs.fail_interrupted()
    send(self(), :next)
    {:ok, %{pid: nil, run: nil, container: nil}}
  end

  @impl true
  def handle_cast(:next, state), do: {:noreply, next(state)}

  @impl true
  def handle_info(:next, state), do: {:noreply, next(state)}

  def handle_info({:DOWN, _ref, :process, pid, reason}, %{pid: pid} = state) do
    # The run's own process records how it ended. If it died first, say so here.
    with %{status: "running"} = run <- Jobs.run(state.run) do
      Logger.error("run #{run.id} crashed: #{inspect(reason)}")

      Jobs.mark(run,
        status: "failed",
        result: "The run stopped unexpectedly.",
        finished_at: Jobs.now()
      )
    end

    Jobs.reporting(nil)
    {:noreply, next(%{state | pid: nil, run: nil, container: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def handle_call({:stop, run_id}, _from, state) do
    run = Jobs.run(run_id)

    cond do
      # The run in hand first, whatever its record says: it is still "queued" for a moment after
      # the runner has taken it, and stopping only the record would let its agent start.
      (run && state.run == run.id) and run.status in ~w(queued running) ->
        Jobs.mark(run, status: "stopped", result: "Stopped by a person.", finished_at: Jobs.now())
        Process.exit(state.pid, :kill)
        stop_agent(state.container)
        {:reply, :ok, state}

      run && run.status == "queued" ->
        Jobs.mark(run,
          status: "stopped",
          result: "Stopped before it started.",
          finished_at: Jobs.now()
        )

        {:reply, :ok, state}

      true ->
        {:reply, {:error, :not_running}, state}
    end
  end

  defp next(%{pid: nil} = state) do
    case Jobs.next_queued() do
      nil ->
        state

      run ->
        container = "aperture-agent-run-#{run.id}"
        {pid, _ref} = spawn_monitor(fn -> perform(run, container) end)
        %{state | pid: pid, run: run.id, container: container}
    end
  end

  defp next(state), do: state

  defp perform(run, container) do
    with {:ok, path} <- Jobs.map_path(run.map),
         {:ok, map} <- Aperture.MapFile.load(path),
         :ok <- Aperture.Credentials.check(run.credential, map),
         :ok = Session.switch(map, run.credential),
         info = Session.info(),
         run = Jobs.mark(run, status: "running", started_at: Jobs.now(), session_run: info.run),
         # No agent is started on a site the broker could not sign in to.
         :ok <- if(info.login_error, do: {:error, sentence(info.login_error)}, else: :ok) do
      prompt =
        "You operate #{map.app} through the aperture tools, which are your only tools.\n\n" <>
          run.prompt <>
          "\n\nIf the task needs something that none of your tools does, do not look for a way " <>
          "round it: call request_action and say what you needed and on which page. " <>
          "Then carry on with what you can do." <>
          report_request(Jobs.columns(run)) <>
          "\n\nFinish with a short account of what you did, and of anything you could not do."

      Jobs.reporting(run.id)

      {exit, out} = agent().(prompt, name: container, max_turns: 30, timeout: 600_000)
      File.mkdir_p!(Path.dirname(Jobs.transcript_path(run)))
      File.write!(Jobs.transcript_path(run), out)
      wait_for_decision()

      {status, result} = Jobs.outcome(exit, out)
      # It finished, and said the map lacks something: a named outcome, for an author to act on.
      status = if status == "done" and Jobs.asked(run) != [], do: "needs action", else: status
      # A person may have stopped it meanwhile; that stands.
      if Jobs.run(run.id).status == "running",
        do: Jobs.mark(run, status: status, result: result, finished_at: Jobs.now())
    else
      {:error, why} ->
        why = if is_list(why), do: "Its map is not valid: " <> Enum.join(why, "; "), else: why
        Jobs.mark(run, status: "failed", result: why, finished_at: Jobs.now())
    end
  end

  defp sentence(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest <> "."

  defp report_request([]), do: ""

  defp report_request(columns),
    do:
      "\n\nWhen you have finished, call the report tool once with the result: " <>
        Enum.join(columns, ", ") <> ". Give every one; use an empty text where you found nothing."

  defp wait_for_decision do
    if Session.held() do
      Process.sleep(500)
      wait_for_decision()
    end
  end

  defp agent do
    {module, function} = Application.get_env(:aperture, :agent, {Aperture.Agent, :run_once})
    &apply(module, function, [&1, &2])
  end

  defp stop_agent(container) do
    {module, function} = Application.get_env(:aperture, :agent_stop, {Aperture.Agent, :stop})
    apply(module, function, [container])
  end
end
