defmodule Aperture.FixtureMembers.Store do
  @moduledoc "The fixture members' area's server-side state: live session ids, and how often anyone signed in or failed to."
  use Agent

  def start_link(_),
    do: Agent.start_link(fn -> %{sessions: [], logins: 0, failures: 0} end, name: __MODULE__)

  def get, do: Agent.get(__MODULE__, & &1)
  def reset, do: Agent.update(__MODULE__, fn _ -> %{sessions: [], logins: 0, failures: 0} end)
  def fail, do: Agent.update(__MODULE__, &%{&1 | failures: &1.failures + 1})
  def valid?(sid), do: Agent.get(__MODULE__, &(sid in &1.sessions))

  def open do
    sid = Base.url_encode64(:crypto.strong_rand_bytes(12))
    Agent.update(__MODULE__, &%{&1 | sessions: [sid | &1.sessions], logins: &1.logins + 1})
    sid
  end
end

defmodule Aperture.FixtureMembers do
  @moduledoc """
  A members' area behind a login in two steps: an email page, then a password page. Everything else
  redirects to the login until a session cookie is set. The one account is in `credentials/0`.
  """
  use Plug.Router
  alias Aperture.FixtureMembers.Store

  @email "ada@example.com"
  @password "correct horse battery staple"

  def port, do: 4752
  def credentials, do: %{username: @email, password: @password}

  def child_spec(_) do
    Supervisor.child_spec({Bandit, plug: __MODULE__, port: port(), ip: {127, 0, 0, 1}},
      id: __MODULE__
    )
  end

  plug(Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"])
  plug(:fetch_cookies)
  plug(:match)
  plug(:dispatch)

  get "/members/login" do
    page(conn, "Sign in", ~s(<form method="post" action="/members/login/email">
      <label>Email <input type="email" name="email" autocomplete="username"></label>
      <button type="submit">Next</button></form>))
  end

  post "/members/login/email" do
    email = Plug.HTML.html_escape(conn.body_params["email"] || "")

    page(
      conn,
      "Sign in",
      ~s(<p>Signing in as #{email}</p><form method="post" action="/members/login/password">
      <input type="hidden" name="email" value="#{email}">
      <label>Password <input type="password" name="password" autocomplete="current-password"></label>
      <button type="submit">Sign in</button></form>)
    )
  end

  post "/members/login/password" do
    if conn.body_params["email"] == @email and conn.body_params["password"] == @password do
      conn
      |> put_resp_cookie("sid", Store.open(), http_only: true)
      |> put_resp_header("location", "/members")
      |> send_resp(303, "")
    else
      Store.fail()
      conn |> put_resp_header("location", "/members/login") |> send_resp(303, "")
    end
  end

  get "/members" do
    members(
      conn,
      "Members",
      ~s(<p>Signed in as #{@email}</p><p><a href="/members/invoices">Invoices</a></p>)
    )
  end

  get "/members/invoices" do
    members(
      conn,
      "Invoices",
      ~s(<ul><li>Invoice 1042, 120.00</li></ul><p><a href="/members">Home</a></p>)
    )
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp members(conn, title, body) do
    if Store.valid?(conn.cookies["sid"]) do
      page(conn, title, body <> ~s(<p><a href="/members/login">Sign out</a></p>))
    else
      conn |> put_resp_header("location", "/members/login") |> send_resp(303, "")
    end
  end

  defp page(conn, title, body) do
    html =
      ~s(<!doctype html><html lang="en"><head><meta charset="utf-8"><title>#{title} - Fixture Members</title></head>
      <body><h1>#{title}</h1>#{body}</body></html>)

    conn |> put_resp_content_type("text/html") |> send_resp(200, html)
  end
end
