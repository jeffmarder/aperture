defmodule Aperture.ControlRoom do
  @moduledoc """
  The page where a person watches a session and decides on held commit actions: the browser as it
  is now, what the agent can and cannot do, what has been done, and the action waiting for approval.
  Served on its own loopback port, which the contained agent has no route to.

  Every request must carry a token made when the broker starts, which is part of the address the
  broker logs. Without it, the site being driven could approve its own action: it runs in a browser
  on this machine and can send requests to a loopback port.

  Everything shown comes from the agent or from the site, and is escaped.
  """
  use Plug.Router
  require Logger
  alias Aperture.{Session, SiteMap}

  @key {__MODULE__, :token}
  @timeline 60

  def port, do: String.to_integer(System.get_env("APERTURE_CONTROL_PORT", "4750"))

  @doc "Makes the token. Called once, when the application starts."
  def init_token, do: :persistent_term.put(@key, Base.url_encode64(:crypto.strong_rand_bytes(24)))

  def token, do: :persistent_term.get(@key)
  def url, do: "http://127.0.0.1:#{port()}/?t=#{token()}"

  def child_spec(_) do
    Logger.info("Watch the session, and approve or refuse held actions, at #{url()}")

    Supervisor.child_spec({Bandit, plug: __MODULE__, port: port(), ip: {127, 0, 0, 1}},
      id: __MODULE__
    )
  end

  plug(Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"])
  plug(:authorise)
  plug(:match)
  plug(:dispatch)

  defp authorise(conn, _) do
    given = conn.params["t"]

    if is_binary(given) and Plug.Crypto.secure_compare(given, token()) do
      conn
    else
      conn |> send_resp(403, "forbidden") |> halt()
    end
  end

  get "/" do
    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> send_resp(200, page(Session.info(), Session.held(), SiteMap.get()))
  end

  # The newest frame of the screencast.
  get "/frame" do
    with %{frames: dir} when is_binary(dir) <- Session.info(),
         {:ok, jpeg} <- File.read(Path.join(dir, "latest.jpg")) do
      conn
      |> put_resp_content_type("image/jpeg")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, jpeg)
    else
      _ -> send_resp(conn, 404, "no frame")
    end
  end

  post "/decide" do
    decision = %{"approve" => :approve, "refuse" => :refuse}[conn.params["decision"]]

    if decision && is_binary(conn.params["id"]) do
      Session.decide(conn.params["id"], decision, "control room")

      conn
      |> put_resp_header("location", "/?t=#{token()}")
      |> send_resp(303, "")
    else
      send_resp(conn, 400, "bad request")
    end
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  # --- the page -------------------------------------------------------------------------------

  @doc false
  def page(info, held, map, entries \\ nil) do
    entries = entries || timeline(info.run)

    """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Aperture control room</title>
    <meta http-equiv="refresh" content="3">
    <style>body{font:15px system-ui;margin:1.5rem;max-width:70rem}pre{background:#f4f4f4;padding:1rem;overflow:auto}
    th,td{text-align:left;padding:.15rem 1rem .15rem 0;vertical-align:top}button{font:inherit;padding:.4rem 1rem;margin-right:.5rem}
    img{max-width:100%;border:1px solid #ccc}.held{border:2px solid #b60;padding:0 1rem 1rem}.bad{color:#a00}
    .cols{display:grid;grid-template-columns:3fr 2fr;gap:1.5rem}code{background:#f4f4f4;padding:0 .2rem}</style></head>
    <body><h1>Aperture control room</h1>
    <p>#{esc(map.app)} · run <code>#{esc(info.run)}</code> · page <code>#{esc(info.state)}</code> · #{esc(info.url || "")}</p>
    #{held(held, map)}
    <div class="cols"><div>
    <h2>The browser now</h2>
    #{if info.frames, do: ~s(<img id="live" alt="The page the agent is working on" src="/frame?t=#{esc(token())}">), else: "<p>The screencast is off.</p>"}
    </div><div>
    <h2>What the agent can do</h2>
    <table>#{Enum.map_join(Enum.sort(map.actions), &action/1)}</table>
    <p>Nothing else on the site exists for the agent.</p>
    </div></div>
    <h2>What has happened in this run</h2>
    <table>#{Enum.map_join(entries, &entry/1)}</table>
    <script>
    const live = document.getElementById('live');
    if (live) setInterval(() => { live.src = '/frame?t=#{token()}&n=' + Date.now(); }, 400);
    </script></body></html>
    """
  end

  defp held(nil, _map), do: "<p>Nothing is waiting for approval.</p>"

  defp held(held, map) do
    args =
      Enum.map_join(held.args, fn {k, v} -> "<tr><th>#{esc(k)}</th><td>#{esc(v)}</td></tr>" end)

    """
    <div class="held"><h2>Waiting for you: #{esc(held.action)}</h2>
    <p>#{esc(map.actions[held.action].description)}</p>
    <p>The agent asked for this on the page “#{esc(held.from)}” at #{esc(held.since)}. It cannot be undone.
    If nobody decides by #{esc(held.expires)}, it is refused.</p>
    <table>#{args}</table>
    <form method="post" action="/decide">
      <input type="hidden" name="t" value="#{esc(token())}">
      <input type="hidden" name="id" value="#{esc(held.id)}">
      <button name="decision" value="approve">Approve</button>
      <button name="decision" value="refuse">Refuse</button>
    </form>
    <h3>The page as the agent saw it</h3>
    <pre>#{esc(held.page || "(not available)")}</pre></div>
    """
  end

  defp action({name, a}) do
    note = if a.commit, do: "held for a person each time", else: ""
    "<tr><td><code>#{esc(name)}</code></td><td>#{esc(a.description)}</td><td>#{note}</td></tr>"
  end

  # One line of the audit log, in words.
  defp entry(e) do
    {what, outcome, bad?} =
      case e do
        %{"login" => true, "ok" => true} ->
          {"signed in", "", false}

        %{"login" => true} ->
          {"sign-in", e["error"], true}

        %{"dismiss" => d, "ok" => true} ->
          {"dismissed #{d}", "", false}

        %{"dismiss" => d} ->
          {"could not dismiss #{d}", e["error"], true}

        %{"refused" => why} ->
          {e["action"], "refused: #{why}", true}

        %{"decision" => "refuse"} ->
          {e["action"], "refused by a person", true}

        %{"decision" => "approve", "ok" => true} ->
          {e["action"], "approved by a person, done", false}

        %{"held" => _, "action" => a} when not is_map_key(e, "ok") ->
          {a, "held for a person", false}

        %{"ok" => true} ->
          {e["action"], "done, now on #{e["to"]}", false}

        %{"ok" => false} ->
          {e["action"], "failed: #{e["error"]}", true}

        _ ->
          {inspect(e), "", false}
      end

    args = if e["args"] in [nil, %{}], do: "", else: Jason.encode!(e["args"])

    ~s(<tr#{if bad?, do: ~s( class="bad"), else: ""}><td>#{esc(time(e["ts"]))}</td><td><code>#{esc(what)}</code></td>) <>
      "<td>#{esc(args)}</td><td>#{esc(outcome)}</td></tr>"
  end

  defp time(ts) when is_binary(ts), do: String.slice(ts, 11, 8)
  defp time(_), do: ""

  # The last entries of this run in the audit log, oldest first.
  defp timeline(run) do
    case File.read(".local/audit.jsonl") do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.reverse()
        |> Stream.flat_map(fn line ->
          case Jason.decode(line) do
            {:ok, %{"run" => ^run} = e} -> [e]
            _ -> []
          end
        end)
        |> Enum.take(@timeline)
        |> Enum.reverse()

      _ ->
        []
    end
  end

  defp esc(v), do: v |> to_string() |> Plug.HTML.html_escape()
end
