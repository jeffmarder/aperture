defmodule ApertureWeb.RunsLive do
  @moduledoc "The runs, newest first, and one run: who started it, how it stands, what the agent did."
  use Phoenix.LiveView
  alias Aperture.{Audit, Jobs, People, Session, SiteMap}

  @every_ms 1000

  @impl true
  def mount(params, _session, socket) do
    csrf =
      if connected?(socket),
        do: get_connect_params(socket)["_csrf_token"],
        else: Plug.CSRFProtection.get_csrf_token()

    if connected?(socket), do: Process.send_after(self(), :look, @every_ms)

    {:ok,
     socket
     |> assign(csrf: csrf, id: params["id"], batch_id: params["batch"], batch: nil)
     |> look()}
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every_ms)
    {:noreply, look(socket)}
  end

  defp look(%{assigns: %{batch_id: id}} = socket) when is_binary(id) do
    batch =
      case Integer.parse(id) do
        {n, ""} -> Jobs.batch(n)
        _ -> nil
      end

    # The row whose action is waiting for a person, if one is.
    running = batch && Jobs.running()

    waiting =
      if running && running.batch_id == batch.id do
        try do
          Session.held() && running.id
        catch
          :exit, _ -> nil
        end
      end

    assign(socket,
      batch: batch || :none,
      rows: (batch && Jobs.batch_runs(batch)) || [],
      waiting: waiting,
      run: nil,
      runs: nil
    )
  end

  defp look(%{assigns: %{id: nil}} = socket),
    do: assign(socket, runs: Jobs.runs(), batches: Jobs.batches(), run: nil)

  defp look(%{assigns: %{id: id}} = socket) do
    run =
      case Integer.parse(id) do
        {n, ""} -> Jobs.run(n)
        _ -> nil
      end

    socket |> assign(run: run, runs: nil) |> assign(session(run))
  end

  # While a run is under way the browser session is its own: show it live.
  defp session(%{status: "running", session_run: session_run}) when is_binary(session_run) do
    try do
      case Session.info() do
        %{run: ^session_run} = info ->
          %{
            info: info,
            held: Session.held(),
            map: SiteMap.get(),
            entries: Audit.recent(session_run, 60)
          }

        _ ->
          %{info: nil, held: nil, map: nil, entries: Audit.recent(session_run, 60)}
      end
    catch
      :exit, _ -> %{info: nil, held: nil, map: nil, entries: []}
    end
  end

  defp session(%{session_run: session_run}) when is_binary(session_run),
    do: %{info: nil, held: nil, map: nil, entries: Audit.recent(session_run, 200)}

  defp session(_), do: %{info: nil, held: nil, map: nil, entries: []}

  @impl true
  def render(%{batch: :none} = assigns), do: ~H"<h1>Batch</h1><p>There is no such batch.</p>"

  def render(%{batch: %{}} = assigns) do
    ~H"""
    <h1>Batch #{@batch.id}: {@batch.job_name}</h1>
    <p>
      From <code>{@batch.file_name}</code>, started by {@batch.started_by} at {@batch.inserted_at}. {length(
        @rows
      )} rows: {tally(@rows)}.
    </p>
    <p :if={@waiting} class="held">
      <a href={"/runs/#{@waiting}"}>Run #{@waiting} is waiting for approval.</a>
    </p>
    <form
      :if={
        Enum.any?(@rows, &(&1.status in ~w(queued running))) and
          People.role?(@current_user, "operator")
      }
      method="post"
      action={"/batches/#{@batch.id}/stop"}
    >
      <input type="hidden" name="_csrf_token" value={@csrf} />
      <button>Stop the rows that have not finished</button>
    </form>
    <p><a href={"/batches/#{@batch.id}/result.csv"}>Download the list with its results as CSV</a></p>
    <table>
      <tr>
        <th>Row</th><th>Run</th><th>Status</th><th :for={name <- value_names(@rows)}>{name}</th>
        <th :for={column <- columns(@batch)}>{column}</th><th>Answer</th>
      </tr>
      <tr :for={run <- @rows}>
        <td>{run.row + 2}</td>
        <td><a href={"/runs/#{run.id}"}>#{run.id}</a></td>
        <td class={if run.status == "failed", do: "bad"}>{run.status}</td>
        <td :for={name <- value_names(@rows)}>{Jobs.values(run)[name]}</td>
        <td :for={column <- columns(@batch)}>{(Jobs.reported(run) || %{})[column]}</td>
        <td>{String.slice(run.result || "", 0, 120)}</td>
      </tr>
    </table>
    """
  end

  def render(%{run: nil, runs: nil} = assigns), do: ~H"<h1>Run</h1><p>There is no such run.</p>"

  def render(%{runs: runs} = assigns) when is_list(runs) do
    ~H"""
    <div :if={@batches != []}>
      <h1>Batches</h1>
      <table>
        <tr>
          <th>Batch</th><th>Job</th><th>List</th><th>Started by</th><th>When</th><th>Rows</th>
        </tr>
        <tr :for={batch <- @batches}>
          <td><a href={"/batches/#{batch.id}"}>#{batch.id}</a></td>
          <td>{batch.job_name}</td>
          <td>{batch.file_name}</td>
          <td>{batch.started_by}</td>
          <td>{batch.inserted_at}</td>
          <td>{counts(batch)}</td>
        </tr>
      </table>
    </div>
    <h1>Runs</h1>
    <p :if={@runs == []}>
      Nothing has been run yet. Start a job on the <a href="/jobs">Jobs</a> page.
    </p>
    <table :if={@runs != []}>
      <tr>
        <th>Run</th><th>Job</th><th>Status</th><th>Started by</th><th>When</th><th>Result</th>
      </tr>
      <tr :for={run <- @runs}>
        <td><a href={"/runs/#{run.id}"}>#{run.id}</a></td>
        <td>
          {run.job_name}
          <a :if={run.batch_id} href={"/batches/#{run.batch_id}"}>(batch #{run.batch_id})</a>
        </td>
        <td class={if run.status == "failed", do: "bad"}>{run.status}</td>
        <td>{run.started_by}</td>
        <td>{run.inserted_at}</td>
        <td>{String.slice(run.result || "", 0, 120)}</td>
      </tr>
    </table>
    """
  end

  def render(assigns) do
    ~H"""
    <h1>Run #{@run.id}: {@run.job_name}</h1>
    <p :if={@run.batch_id}>
      Row {@run.row + 2} of <a href={"/batches/#{@run.batch_id}"}>batch #{@run.batch_id}</a>.
    </p>
    <p>
      <strong class={if @run.status == "failed", do: "bad"}>{@run.status}</strong>
      · started by {@run.started_by} at {@run.inserted_at} · map <code>{@run.map}</code>
      <span :if={@run.finished_at}>· finished at {@run.finished_at}</span>
    </p>
    <p :if={@run.status == "queued"}>Waiting for the run before it to finish.</p>
    <form
      :if={@run.status in ~w(queued running) and People.role?(@current_user, "operator")}
      method="post"
      action={"/runs/#{@run.id}/stop"}
    >
      <input type="hidden" name="_csrf_token" value={@csrf} />
      <button>Stop this run</button>
    </form>
    <table>
      <tr :for={{name, value} <- Jobs.values(@run)}>
        <th>{name}</th>
        <td>{value}</td>
      </tr>
    </table>
    <details>
      <summary>What the agent was asked</summary>
      <pre>{@run.prompt}</pre>
    </details>
    <div :if={Jobs.columns(@run) != []}>
      <h2>Result</h2>
      <table :if={report = Jobs.reported(@run)}>
        <tr :for={column <- Jobs.columns(@run)}>
          <th>{column}</th>
          <td>{report[column]}</td>
        </tr>
      </table>
      <p :if={!Jobs.reported(@run) and @run.status in ~w(queued running)}>Not reported yet.</p>
      <p :if={!Jobs.reported(@run) and @run.status not in ~w(queued running)} class="bad">
        The agent reported no result.
      </p>
    </div>
    <div :if={(asked = Jobs.asked(@run)) != []} class="held">
      <h2>The agent needed something the map does not have</h2>
      <ul>
        <li :for={request <- asked}>
          On <code>{request.state}</code>: {request.need}
          <span :if={request.status != "open"}>({request.status} by {request.closed_by})</span>
        </li>
      </ul>
      <p>This is on the <a href="/requests">Requests</a> page for an author.</p>
    </div>
    <p :if={@run.status not in ~w(queued running)}>
      <a href={"/runs/#{@run.id}/result.csv"}>Download this run as CSV</a>
    </p>
    <div :if={@run.result}>
      <h2>{if @run.status == "done", do: "The agent's answer", else: "How it ended"}</h2>
      <pre>{@run.result}</pre>
    </div>
    <ApertureWeb.ControlRoomLive.room
      :if={@info}
      info={@info}
      held={@held}
      map={@map}
      entries={@entries}
      csrf={@csrf}
      approver={People.role?(@current_user, "approver")}
      starter={Aperture.separate_approval?() and @run.started_by == @current_user.email}
      title="Now"
    />
    <div :if={!@info}>
      <h2>What happened</h2>
      <ApertureWeb.ControlRoomLive.timeline entries={@entries} />
      <p :if={@entries == []}>Nothing yet.</p>
      <div :if={(steps = Jobs.transcript(@run)) != []}>
        <h2>What the agent did, in its own record</h2>
        <table>
          <tr :for={step <- steps}>
            <td>{elem(step, 0)}</td>
            <td>
              <code :if={elem(step, 0) == :call}>{elem(step, 1)}</code><span :if={
                elem(step, 0) != :call
              }>{elem(step, 1)}</span>
            </td>
            <td>{if elem(step, 0) == :call, do: elem(step, 2)}</td>
          </tr>
        </table>
      </div>
    </div>
    """
  end

  defp tally(runs),
    do:
      runs
      |> Enum.frequencies_by(& &1.status)
      |> Enum.sort()
      |> Enum.map_join(", ", fn {s, n} -> "#{n} #{s}" end)

  defp counts(batch),
    do:
      batch
      |> Jobs.batch_counts()
      |> Enum.sort()
      |> Enum.map_join(", ", fn {s, n} -> "#{n} #{s}" end)

  defp value_names([run | _]), do: run |> Jobs.values() |> Map.keys() |> Enum.sort()
  defp value_names([]), do: []
  defp columns(batch), do: String.split(batch.columns, ",", trim: true)
end
