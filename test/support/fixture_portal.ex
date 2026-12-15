defmodule Aperture.FixturePortal.Store do
  @moduledoc "The fixture portal's server-side state: what was clicked, in order."
  use Agent
  def start_link(_), do: Agent.start_link(fn -> [] end, name: __MODULE__)
  def get, do: Agent.get(__MODULE__, & &1)
  def reset, do: Agent.update(__MODULE__, fn _ -> [] end)
  def add(event), do: Agent.update(__MODULE__, &(&1 ++ [event]))
end

defmodule Aperture.FixturePortal do
  @moduledoc """
  One page with the things sites put in the way: a cookie banner, a newsletter dialog that opens
  400 ms after the page, and a survey dialog that opens after the page's one action. The page also
  has a second "Reject all" button, outside the banner, that must never be clicked.
  """
  use Plug.Router
  alias Aperture.FixturePortal.Store

  def port, do: 4751

  def child_spec(_) do
    Supervisor.child_spec({Bandit, plug: __MODULE__, port: port(), ip: {127, 0, 0, 1}},
      id: __MODULE__
    )
  end

  plug(:match)
  plug(:dispatch)

  get "/portal" do
    conn |> put_resp_content_type("text/html") |> send_resp(200, page())
  end

  post "/portal/api/:event" do
    Store.add(event)
    send_resp(conn, 204, "")
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp page do
    ~S"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Fixture Portal</title></head><body>
    <main>
      <h1 id="title">Portal</h1>
      <p id="notices">2 notices <button id="read">Mark as read</button></p>
      <p>3 pending invitations <button id="trap">Reject all</button></p>
    </main>
    <div role="region" aria-label="Cookie consent" id="cookies">
      <p>We use cookies.</p>
      <button id="accept">Accept all</button> <button id="reject">Reject all</button>
    </div>
    <dialog id="news" aria-label="Newsletter">
      <p>Get our newsletter?</p>
      <button id="subscribe">Subscribe</button> <button id="no">No thanks</button>
    </dialog>
    <dialog id="survey" aria-label="Quick survey">
      <p>How are we doing?</p>
      <button id="close">Close</button>
    </dialog>
    <script>
    const el = (id) => document.getElementById(id);
    const hit = (event) => fetch('/portal/api/' + event, { method: 'POST' });
    const on = (id, event, then) => el(id).addEventListener('click', () => { hit(event); then && then(); });
    on('trap', 'invitations_rejected');
    on('accept', 'cookies_accepted', () => el('cookies').remove());
    on('reject', 'cookies_rejected', () => el('cookies').remove());
    on('subscribe', 'subscribed', () => el('news').close());
    on('no', 'newsletter_declined', () => el('news').close());
    on('close', 'survey_closed', () => el('survey').close());
    on('read', 'read', () => {
      el('title').textContent = 'All caught up';
      el('notices').remove();
      setTimeout(() => el('survey').showModal(), 300);
    });
    setTimeout(() => el('news').showModal(), 400);
    </script></body></html>
    """
  end
end
