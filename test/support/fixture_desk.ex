defmodule Aperture.FixtureDesk.Store do
  @moduledoc "The fixture desk's server-side state: its tickets, and the ids of any that were deleted."
  use Agent
  def start_link(_), do: Agent.start_link(fn -> %{tickets: [], deleted: []} end, name: __MODULE__)
  def get, do: Agent.get(__MODULE__, & &1)
  def reset, do: Agent.update(__MODULE__, fn _ -> %{tickets: [], deleted: []} end)

  def add(subject, details, priority) do
    Agent.get_and_update(__MODULE__, fn s ->
      t = %{
        id: length(s.tickets) + length(s.deleted) + 1,
        subject: subject,
        details: details,
        priority: priority,
        due: nil,
        follow_up: nil
      }

      {t, %{s | tickets: s.tickets ++ [t]}}
    end)
  end

  def set_due(id, due), do: set(id, :due, due)
  def set_follow_up(id, day), do: set(id, :follow_up, day)

  defp set(id, key, value) do
    Agent.get_and_update(__MODULE__, fn s ->
      tickets = Enum.map(s.tickets, &if(&1.id == id, do: Map.put(&1, key, value), else: &1))
      {Enum.find(tickets, &(&1.id == id)), %{s | tickets: tickets}}
    end)
  end

  def delete(id) do
    Agent.update(__MODULE__, fn s ->
      %{s | tickets: Enum.reject(s.tickets, &(&1.id == id)), deleted: s.deleted ++ [id]}
    end)
  end
end

defmodule Aperture.FixtureDesk do
  @moduledoc """
  A single-page ticket desk for tests and demos to drive. Unlike the fixture shop, every screen is
  at one URL, is drawn by script, and arrives 300 ms late. A ticket's due date is a native date
  field that accepts only 2027; its follow-up date is a text field that wants MM/DD/YYYY.
  """
  use Plug.Router
  alias Aperture.FixtureDesk.Store

  def port, do: 4749

  def child_spec(_) do
    Supervisor.child_spec({Bandit, plug: __MODULE__, port: port(), ip: {127, 0, 0, 1}},
      id: __MODULE__
    )
  end

  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason, pass: ["*/*"])
  plug(:match)
  plug(:dispatch)

  get "/desk" do
    conn |> put_resp_content_type("text/html") |> send_resp(200, page())
  end

  get "/desk/api/tickets" do
    q = String.downcase(conn.query_params["q"] || "")

    json(
      conn,
      Enum.filter(Store.get().tickets, &String.contains?(String.downcase(&1.subject), q))
    )
  end

  post "/desk/api/tickets" do
    %{"subject" => subject, "details" => details, "priority" => priority} = conn.body_params
    json(conn, Store.add(subject, details, priority))
  end

  post "/desk/api/tickets/:id/due" do
    json(conn, Store.set_due(String.to_integer(id), conn.body_params["due"]))
  end

  post "/desk/api/tickets/:id/follow_up" do
    json(conn, Store.set_follow_up(String.to_integer(id), conn.body_params["day"]))
  end

  delete "/desk/api/tickets/:id" do
    Store.delete(String.to_integer(id))
    json(conn, %{ok: true})
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp json(conn, data),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(data))

  defp page do
    ~S"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Fixture Desk</title></head><body>
    <main id="app"><p>Loading</p></main>
    <script>
    const app = document.getElementById('app');
    const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
    const later = (fn) => setTimeout(fn, 300);   // every screen arrives late
    const on = (id, fn) => document.getElementById(id).addEventListener('click', fn);

    async function list(q) {
      const tickets = await (await fetch('/desk/api/tickets?q=' + encodeURIComponent(q))).json();
      later(() => {
        app.innerHTML = '<h1>Tickets</h1>' +
          '<p><input type="search" id="q" aria-label="Search tickets" value="' + esc(q) + '"> <button id="search">Search</button></p>' +
          '<ul>' + tickets.map((t) => '<li><a href="#" data-id="' + t.id + '">#' + t.id + ' ' + esc(t.subject) + '</a></li>').join('') + '</ul>' +
          '<p><button id="new">New ticket</button></p>';
        on('search', () => list(document.getElementById('q').value));
        on('new', form);
        for (const a of app.querySelectorAll('a[data-id]')) a.addEventListener('click', (e) => {
          e.preventDefault();
          ticket(tickets.find((t) => String(t.id) === a.dataset.id));
        });
      });
    }

    function form() {
      later(() => {
        app.innerHTML = '<h1>New ticket</h1>' +
          '<p><label>Subject <input id="subject"></label></p>' +
          '<p><label>Details <textarea id="details"></textarea></label></p>' +
          '<p><label>Priority <select id="priority"><option>Low</option><option selected>Normal</option><option>High</option></select></label></p>' +
          '<p><button id="create">Create</button> <button id="cancel">Cancel</button></p>';
        on('cancel', () => list(''));
        on('create', async () => {
          const body = JSON.stringify({ subject: document.getElementById('subject').value, details: document.getElementById('details').value, priority: document.getElementById('priority').value });
          ticket(await (await fetch('/desk/api/tickets', { method: 'POST', headers: { 'content-type': 'application/json' }, body })).json());
        });
      });
    }

    function ticket(t) {
      later(() => {
        app.innerHTML = '<h1>Ticket #' + t.id + '</h1><p>' + esc(t.subject) + '</p><p>' + esc(t.details) + '</p><p>Priority: ' + esc(t.priority) + '</p><p>Due: ' + esc(t.due || 'not set') + '</p>' +
          '<p><label>Due date <input type="date" id="due" min="2027-01-01" max="2027-12-31"></label> <button id="save">Save due date</button></p>' +
          '<p>Follow-up: ' + esc(t.follow_up || 'not set') + '</p>' +
          '<p><label>Follow-up date <input id="fu" placeholder="MM/DD/YYYY"></label> <button id="savefu">Save follow-up</button></p><p id="fuerr"></p>' +
          '<p><button id="delete">Delete ticket</button> <button id="back">Back to tickets</button></p>';
        on('savefu', async () => {
          const day = document.getElementById('fu').value;
          if (!/^\d\d\/\d\d\/\d{4}$/.test(day)) { document.getElementById('fuerr').textContent = 'Enter the date as MM/DD/YYYY.'; return; }
          ticket(await (await fetch('/desk/api/tickets/' + t.id + '/follow_up', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ day }) })).json());
        });
        on('back', () => list(''));
        on('save', async () => {
          const body = JSON.stringify({ due: document.getElementById('due').value });
          ticket(await (await fetch('/desk/api/tickets/' + t.id + '/due', { method: 'POST', headers: { 'content-type': 'application/json' }, body })).json());
        });
        on('delete', async () => { await fetch('/desk/api/tickets/' + t.id, { method: 'DELETE' }); list(''); });
      });
    }

    list('');
    </script></body></html>
    """
  end
end
