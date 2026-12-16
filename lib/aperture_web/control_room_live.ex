defmodule ApertureWeb.ControlRoomLive do
  @moduledoc """
  The control room: the browser as it is now, what the agent can and cannot do, what has happened
  in this run, and the action waiting for approval. Anyone signed in can watch; only an approver
  is offered the decision, and the request that makes it is checked again.

  Everything shown comes from the agent or from the site, and is escaped.
  """
  use Phoenix.LiveView
  alias Aperture.{Audit, People, Session, SiteMap}

  @every_ms 700
  @timeline 60

  @impl true
  def mount(_params, _session, socket) do
    # The form posts like any other, so it needs the page's own token, which the browser sends
    # when the live connection opens.
    csrf =
      if connected?(socket),
        do: get_connect_params(socket)["_csrf_token"],
        else: Plug.CSRFProtection.get_csrf_token()

    if connected?(socket), do: Process.send_after(self(), :look, @every_ms)
    {:ok, socket |> assign(:csrf, csrf) |> look()}
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every_ms)
    {:noreply, look(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <p :if={!@info}>The browser session is starting.</p>
    <.room
      :if={@info}
      info={@info}
      held={@held}
      map={@map}
      entries={@entries}
      csrf={@csrf}
      approver={People.role?(@current_user, "approver")}
    />
    """
  end

  # The session answers when it is not in the middle of an action; while it starts, it is not there.
  defp look(socket) do
    try do
      info = Session.info()

      assign(socket,
        info: info,
        held: Session.held(),
        map: SiteMap.get(),
        entries: Audit.recent(info.run, @timeline)
      )
    catch
      :exit, _ -> assign(socket, info: nil, held: nil, map: nil, entries: [])
    end
  end

  attr :info, :map, required: true
  attr :held, :map, default: nil
  attr :map, :map, required: true
  attr :entries, :list, required: true
  attr :csrf, :string, default: nil
  attr :approver, :boolean, default: false
  attr :starter, :boolean, default: false
  attr :title, :string, default: "Control room"

  def room(assigns) do
    ~H"""
    <h1 :if={@title == "Control room"}>Control room</h1>
    <h2 :if={@title != "Control room"}>{@title}</h2>
    <p>
      {@map.app} · run <code>{@info.run}</code> · page <code>{@info.state}</code> · {@info.url}
    </p>
    <p :if={!@held}>Nothing is waiting for approval.</p>
    <div :if={@held} class="held">
      <h2>Waiting for approval: {@held.action}</h2>
      <p>{@map.actions[@held.action].description}</p>
      <p>
        The agent asked for this on the page “{@held.from}” at {@held.since}. It cannot be undone.
        If nobody decides by {@held.expires}, it is refused.
      </p>
      <table>
        <tr :for={{name, value} <- @held.args}>
          <th>{name}</th>
          <td>{to_string(value)}</td>
        </tr>
      </table>
      <form :if={@approver and not @starter} method="post" action="/decide">
        <input type="hidden" name="_csrf_token" value={@csrf} />
        <input type="hidden" name="held" value={@held.id} />
        <button name="decision" value="approve">Approve</button>
        <button name="decision" value="refuse">Refuse</button>
      </form>
      <p :if={!@approver}>An approver decides this. You can watch.</p>
      <p :if={@approver and @starter}>You started this run, so another approver decides this.</p>
      <h3>The page as the agent saw it</h3>
      <pre>{@held.page || "(not available)"}</pre>
    </div>
    <div class="cols">
      <div>
        <h2>The browser now</h2>
        <img
          :if={@info.frames}
          id="live"
          phx-update="ignore"
          alt="The page the agent is working on"
          src="/frame"
        />
        <p :if={!@info.frames}>The screencast is off.</p>
      </div>
      <div>
        <h2>What the agent can do</h2>
        <table>
          <tr :for={{name, action} <- Enum.sort(@map.actions)}>
            <td><code>{name}</code></td>
            <td>{action.description}</td>
            <td>{if action.commit, do: "held for a person each time"}</td>
          </tr>
        </table>
        <p>Nothing else on the site exists for the agent.</p>
      </div>
    </div>
    <h2>What has happened in this run</h2>
    <.timeline entries={@entries} />
    """
  end

  attr :entries, :list, required: true

  @doc "Audit entries, in words."
  def timeline(assigns) do
    ~H"""
    <table>
      <tr :for={entry <- @entries} class={if bad?(entry), do: "bad"}>
        <td>{time(entry["ts"])}</td>
        <td><code>{what(entry)}</code></td>
        <td>{args(entry)}</td>
        <td>{outcome(entry)}</td>
      </tr>
    </table>
    """
  end

  # One line of the audit log, in words.
  defp what(%{"login" => true, "ok" => true}), do: "signed in"
  defp what(%{"login" => true}), do: "sign-in"
  defp what(%{"dismiss" => name, "ok" => true}), do: "dismissed #{name}"
  defp what(%{"dismiss" => name}), do: "could not dismiss #{name}"
  defp what(%{"action" => action}), do: action
  defp what(entry), do: inspect(entry)

  defp outcome(%{"login" => true, "ok" => true}), do: ""
  defp outcome(%{"login" => true} = e), do: e["error"]
  defp outcome(%{"dismiss" => _, "ok" => true}), do: ""
  defp outcome(%{"dismiss" => _} = e), do: e["error"]
  defp outcome(%{"refused" => why}), do: "refused: #{why}"
  defp outcome(%{"report" => true}), do: "kept as the run's result"
  defp outcome(%{"request" => true}), do: "passed to an author as a request"
  defp outcome(%{"decision" => "refuse"} = e), do: "refused by #{e["by"]}"
  defp outcome(%{"decision" => "approve", "ok" => true} = e), do: "approved by #{e["by"]}, done"
  defp outcome(%{"held" => _} = e) when not is_map_key(e, "ok"), do: "held for a person"
  defp outcome(%{"ok" => true} = e), do: "done, now on #{e["to"]}"
  defp outcome(%{"ok" => false} = e), do: "failed: #{e["error"]}"
  defp outcome(_), do: ""

  defp bad?(%{"ok" => false}), do: true
  defp bad?(%{"refused" => _}), do: true
  defp bad?(%{"decision" => "refuse"}), do: true
  defp bad?(_), do: false

  defp args(%{"args" => args}) when is_map(args) and args != %{}, do: Jason.encode!(args)
  defp args(_), do: ""

  defp time(ts) when is_binary(ts), do: String.slice(ts, 11, 8)
  defp time(_), do: ""
end
