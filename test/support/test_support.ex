defmodule Aperture.TestSupport do
  @moduledoc "For integration tests: start the application on a given map, and talk MCP to it over HTTP."
  alias Aperture.{MapFile, Session, SiteMap}

  @finch __MODULE__.Finch

  @doc "Starts the application if needed and restarts the browser session on `map_path`."
  def start(map_path, wait \\ :known) do
    # A test that ran without the application may have left the database or the pages running.
    unless List.keymember?(Application.started_applications(), :aperture, 0) do
      for name <- [ApertureWeb.Endpoint, Aperture.Repo], pid = Process.whereis(name) do
        Supervisor.stop(pid)
      end
    end

    {:ok, _} = Application.ensure_all_started(:aperture)
    {:ok, _} = Application.ensure_all_started(:finch)

    # Under the application's supervisor, so it outlives the test that first asked for it.
    case Supervisor.start_child(Aperture.Supervisor, {Finch, name: @finch}) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    SiteMap.put(MapFile.load!(map_path))
    # Not GenServer.stop: a child that exits is counted against the supervisor's restart limit.
    :ok = Supervisor.terminate_child(Aperture.Supervisor, Session)
    {:ok, _} = Supervisor.restart_child(Aperture.Supervisor, Session)
    if wait == :known, do: wait_ready(100), else: wait_up(100)
  end

  # The session answers once it has finished starting, whatever state the page is in.
  defp wait_up(0), do: raise("the browser session did not come up")

  defp wait_up(n) do
    try do
      Session.page_state()
    catch
      :exit, _ ->
        Process.sleep(150)
        wait_up(n - 1)
    end
  end

  defp wait_ready(0), do: raise("the browser session did not come up")

  defp wait_ready(n) do
    state =
      try do
        Session.page_state()
      catch
        :exit, _ -> "unknown"
      end

    if state == "unknown" do
      Process.sleep(150)
      wait_ready(n - 1)
    end
  end

  @doc "An initialised MCP connection to the running broker."
  def connect do
    c = %{url: "http://127.0.0.1:#{Aperture.port()}/mcp", session: nil}

    {c, %{"result" => _}} =
      rpc(c, "initialize", %{
        protocolVersion: "2025-06-18",
        capabilities: %{},
        clientInfo: %{name: "integration-test", version: "0"}
      })

    post(c, %{jsonrpc: "2.0", method: "notifications/initialized"})
    c
  end

  @doc "The names of the tools the broker lists, sorted."
  def tools(c) do
    {_, %{"result" => %{"tools" => tools}}} = rpc(c, "tools/list", %{})
    tools |> Enum.map(& &1["name"]) |> Enum.sort()
  end

  @doc "Calls a tool. {:ok, view} with the decoded reply, or {:error, text} for any refusal or failure."
  def call(c, name, args \\ %{}) do
    case rpc(c, "tools/call", %{name: name, arguments: args}) do
      {_, %{"error" => e}} -> {:error, get_in(e, ["data", "message"]) || e["message"]}
      {_, %{"result" => %{"isError" => true, "content" => [%{"text" => t} | _]}}} -> {:error, t}
      {_, %{"result" => %{"content" => [%{"text" => t} | _]}}} -> {:ok, Jason.decode!(t)}
    end
  end

  @doc """
  Waits for an action to be held, then approves or refuses it. With a signed-in `browser` the
  decision goes through the control room as a person's would; without one it is made directly, by
  a stand-in. Returns the held action. `after_ms` is how long the person takes.
  """
  def decide_when_held(decision, after_ms \\ 0, tries \\ 200, browser \\ nil)
      when decision in [:approve, :refuse] do
    # The session may be starting, or starting again: that is "nothing held yet".
    held =
      try do
        Aperture.Session.held()
      catch
        :exit, _ -> nil
      end

    case held do
      nil when tries > 0 ->
        Process.sleep(100)
        decide_when_held(decision, after_ms, tries - 1, browser)

      nil ->
        raise "nothing was held"

      held ->
        Process.sleep(after_ms)

        if browser do
          {302, _} = web_post(browser, "/decide", %{held: held.id, decision: decision})
        else
          :ok = Aperture.Session.decide(held.id, decision, "a stand-in for the person")
        end

        held
    end
  end

  # --- people, and a browser one of them is signed in with ----------------------------------------

  @doc "For tests that do not start the application: the people's database alone."
  def ensure_repo do
    unless Process.whereis(Aperture.Repo) do
      {:ok, _} = Application.ensure_all_started(:ecto_sqlite3)
      {:ok, pid} = Aperture.Repo.start_link()
      Process.unlink(pid)
      Ecto.Migrator.run(Aperture.Repo, :up, all: true, log: false)
    end

    :ok
  end

  @doc "For tests that do not start the application: the pages too, without a listening port."
  def ensure_web do
    ensure_repo()

    unless Process.whereis(ApertureWeb.Endpoint) do
      {:ok, _} = Application.ensure_all_started(:phoenix_live_view)

      Application.put_env(
        :aperture,
        ApertureWeb.Endpoint,
        ApertureWeb.endpoint_config(server: false)
      )

      {:ok, pid} = ApertureWeb.Endpoint.start_link()
      Process.unlink(pid)
    end

    :ok
  end

  @doc "Adds a person with these roles. Returns {email, password}."
  def person(roles) do
    email = "#{Enum.join(roles, "-")}-#{System.unique_integer([:positive])}@example.com"
    {:ok, _, password} = Aperture.People.add(email, roles)
    {email, password}
  end

  @doc "A browser nobody is signed in with: it keeps the cookie it is given."
  def browser, do: start_cookie(%{cookie: nil})

  @doc "A browser signed in, over HTTP, as a new person with these roles."
  def sign_in(roles) do
    {email, password} = person(roles)
    b = browser()
    {302, b} = web_post(b, "/sign-in", %{email: email, password: password}, :keep)
    Map.put(b, :email, email)
  end

  @doc "GETs a page. {status, body}."
  def web_get(b, path) do
    {resp, _} = web(b, :get, path, nil)
    {resp.status, resp.body}
  end

  @doc "POSTs a form with the page's own forgery token, as the page would. {status, body}, or with :keep, {status, browser}."
  def web_post(b, path, form, keep \\ nil) do
    {page, b} = web(b, :get, "/sign-in", nil)
    [_, token] = Regex.run(~r/name="csrf-token" content="([^"]+)"/, page.body)
    {resp, b} = web(b, :post, path, URI.encode_query(Map.put(form, :_csrf_token, token)))
    if keep, do: {resp.status, b}, else: {resp.status, resp.body}
  end

  @doc "POSTs a form with no forgery token, as another site's page would. Returns the status."
  def web_forge(b, path, form) do
    {resp, _} = web(b, :post, path, URI.encode_query(form))
    resp.status
  end

  # The cookie is kept in a process so that a browser handed to several calls stays one browser.
  defp start_cookie(b) do
    {:ok, jar} = Agent.start(fn -> nil end)
    Map.put(b, :jar, jar)
  end

  defp web(b, method, path, body) do
    cookie = Agent.get(b.jar, & &1)

    headers =
      [{"content-type", "application/x-www-form-urlencoded"}] ++
        if(cookie, do: [{"cookie", cookie}], else: [])

    {:ok, resp} =
      Finch.build(method, "http://127.0.0.1:#{ApertureWeb.port()}#{path}", headers, body)
      |> Finch.request(@finch)

    for {"set-cookie", value} <- resp.headers,
        do: Agent.update(b.jar, fn _ -> value |> String.split(";") |> hd() end)

    {resp, b}
  end

  @doc "The last line of the audit log, decoded."
  def last_audit do
    ".local/audit.jsonl"
    |> File.read!()
    |> String.split("\n", trim: true)
    |> List.last()
    |> Jason.decode!()
  end

  defp rpc(c, method, params) do
    {c, body} =
      post(c, %{
        jsonrpc: "2.0",
        id: System.unique_integer([:positive]),
        method: method,
        params: params
      })

    {c, body}
  end

  defp post(c, message) do
    headers =
      [
        {"content-type", "application/json"},
        {"accept", "application/json, text/event-stream"},
        {"mcp-protocol-version", "2025-06-18"}
      ] ++ if(c.session, do: [{"mcp-session-id", c.session}], else: [])

    {:ok, resp} =
      Finch.build(:post, c.url, headers, Jason.encode!(message))
      |> Finch.request(@finch, receive_timeout: 60_000)

    session =
      Enum.find_value(resp.headers, c.session, fn {k, v} -> if k == "mcp-session-id", do: v end)

    {%{c | session: session}, decode(resp)}
  end

  # A reply is JSON, or an event stream whose last data line is the JSON.
  defp decode(%{body: ""}), do: nil

  defp decode(%{headers: headers, body: body}) do
    if Enum.any?(headers, fn {k, v} -> k == "content-type" and v =~ "event-stream" end) do
      body
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "data:"))
      |> Enum.map(&String.trim(String.trim_leading(&1, "data:")))
      |> Enum.reject(&(&1 == ""))
      |> List.last()
      |> Jason.decode!()
    else
      Jason.decode!(body)
    end
  end
end
