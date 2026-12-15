defmodule Aperture.Approvals do
  @moduledoc """
  The page where a person approves or refuses a held commit action. Served on its own loopback
  port, which the contained agent has no route to.

  Every request must carry a token made when the broker starts, which is part of the address the
  broker logs. Without it, the site being driven could approve its own action: it runs in a browser
  on this machine and can send requests to a loopback port.

  Everything shown comes from the agent or from the site, and is escaped.
  """
  use Plug.Router
  require Logger
  alias Aperture.Session

  @key {__MODULE__, :token}

  def port, do: String.to_integer(System.get_env("APERTURE_APPROVALS_PORT", "4750"))

  @doc "Makes the token. Called once, when the application starts."
  def init_token, do: :persistent_term.put(@key, Base.url_encode64(:crypto.strong_rand_bytes(24)))

  def token, do: :persistent_term.get(@key)
  def url, do: "http://127.0.0.1:#{port()}/?t=#{token()}"

  def child_spec(_) do
    Logger.info("Approve or refuse held actions at #{url()}")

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
    |> send_resp(200, page(Session.held()))
  end

  post "/decide" do
    decision = %{"approve" => :approve, "refuse" => :refuse}[conn.params["decision"]]

    if decision && is_binary(conn.params["id"]) do
      Session.decide(conn.params["id"], decision, "approval page")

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

  defp page(nil) do
    layout(~s(<meta http-equiv="refresh" content="2">), "<p>Nothing is waiting for approval.</p>")
  end

  defp page(held) do
    description = Aperture.SiteMap.get().actions[held.action].description

    args =
      Enum.map_join(held.args, fn {k, v} -> "<tr><th>#{esc(k)}</th><td>#{esc(v)}</td></tr>" end)

    layout("", """
    <h2>#{esc(held.action)}</h2>
    <p>#{esc(description)}</p>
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
    <pre>#{esc(held.page || "(not available)")}</pre>
    """)
  end

  defp layout(head, body) do
    """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Aperture approvals</title>#{head}
    <style>body{font:16px system-ui;margin:2rem;max-width:50rem}pre{background:#f4f4f4;padding:1rem;overflow:auto}
    th{text-align:left;padding-right:1rem}button{font:inherit;padding:.4rem 1rem;margin-right:.5rem}</style></head>
    <body><h1>Aperture approvals</h1>#{body}</body></html>
    """
  end

  defp esc(v), do: v |> to_string() |> Plug.HTML.html_escape()
end
