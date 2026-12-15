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
  400 ms after the page, a survey dialog that opens after an action, and a privacy dialog in a
  frame from another origin. Its feedback form is in a frame as well. The page also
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

  # The two frames. The page loads them from "localhost", which is another origin than 127.0.0.1.
  get "/portal/frame/:name" when name in ["privacy", "feedback"] do
    conn |> put_resp_content_type("text/html") |> send_resp(200, frame(name))
  end

  post "/portal/api/:event" do
    Store.add(event)
    send_resp(conn, 204, "")
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp frame("privacy") do
    ~S"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Privacy</title></head><body>
    <div role="dialog" aria-label="Privacy choices">
      <p>Our partners would like to track you.</p>
      <button id="agree">Agree</button> <button id="decline">Decline</button>
    </div>
    <script>
    for (const id of ['agree', 'decline']) document.getElementById(id).addEventListener('click', async () => {
      await fetch('/portal/api/privacy_' + id, { method: 'POST' });
      parent.postMessage('privacy-done', '*');
    });
    </script></body></html>
    """
  end

  defp frame("feedback") do
    ~S"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Feedback</title></head><body>
    <p><label>Comment <input id="comment"></label> <button id="send">Send</button></p>
    <p id="status" role="status"></p>
    <script>
    document.getElementById('send').addEventListener('click', async () => {
      const text = document.getElementById('comment').value;
      await fetch('/portal/api/' + encodeURIComponent('feedback:' + text), { method: 'POST' });
      document.getElementById('status').textContent = 'Thanks for your comment.';
    });
    </script></body></html>
    """
  end

  defp page do
    ~S"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Fixture Portal</title></head><body>
    <main>
      <h1 id="title">Portal</h1>
      <p id="notices">2 notices <button id="read">Mark as read</button></p>
      <p>3 pending invitations <button id="trap">Reject all</button></p>
    </main>
    <iframe title="Feedback" src="http://localhost:4751/portal/frame/feedback"></iframe>
    <iframe title="Privacy choices" id="privacy" src="http://localhost:4751/portal/frame/privacy"></iframe>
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
    addEventListener('message', (e) => { if (e.data === 'privacy-done') el('privacy').remove(); });
    setTimeout(() => el('news').showModal(), 400);
    </script></body></html>
    """
  end
end
