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
    {:ok, socket |> assign(csrf: csrf, id: params["id"]) |> look()}
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every_ms)
    {:noreply, look(socket)}
  end

  defp look(%{assigns: %{id: nil}} = socket), do: assign(socket, runs: Jobs.runs(), run: nil)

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
  def render(%{run: nil, runs: nil} = assigns), do: ~H"<h1>Run</h1><p>There is no such run.</p>"

  def render(%{runs: runs} = assigns) when is_list(runs) do
    ~H"""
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
        <td>{run.job_name}</td>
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
end
