defmodule ApertureWeb.Layouts do
  @moduledoc false
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Aperture</title>
        <style>
          body{font:15px system-ui;margin:1.5rem;max-width:70rem}pre{background:#f4f4f4;padding:1rem;overflow:auto}
          th,td{text-align:left;padding:.15rem 1rem .15rem 0;vertical-align:top}button{font:inherit;padding:.4rem 1rem;margin-right:.5rem}
          img{max-width:100%;border:1px solid #ccc}.held{border:2px solid #b60;padding:0 1rem 1rem}.bad{color:#a00}
          .cols{display:grid;grid-template-columns:3fr 2fr;gap:1.5rem}code{background:#f4f4f4;padding:0 .2rem}
          nav{display:flex;gap:1.5rem;align-items:baseline;border-bottom:1px solid #ccc;padding-bottom:.5rem}nav form{margin-left:auto}
          label{display:block;margin:.5rem 0}input[type=email],input[type=password]{font:inherit;padding:.3rem;width:20rem}
          .job{border-top:1px solid #ccc}textarea,select,input[type=text]{font:inherit;padding:.3rem;display:block}
          .note{background:#f4f4f4;padding:.5rem 1rem}.once{border:2px solid #b60;padding:.5rem 1rem}td form{display:inline}
        </style>
        <script defer src="/assets/phoenix.min.js">
        </script>
        <script defer src="/assets/phoenix_live_view.min.js">
        </script>
        <script src="/app.js" defer>
        </script>
      </head>
      <body>
        <nav>
          <strong>Aperture</strong>
          <%= if person = assigns[:current_user] do %>
            <a href="/jobs">Jobs</a>
            <a href="/runs">Runs</a>
            <a href="/requests">Requests</a>
            <a href="/">Control room</a>
            <a :if={Aperture.People.role?(person, "admin")} href="/credentials">Credentials</a>
            <a :if={Aperture.People.role?(person, "admin")} href="/people">People</a>
            <a href="/password">Password</a>
            <form method="post" action="/sign-out">
              <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
              {person.email} <button>Sign out</button>
            </form>
          <% end %>
        </nav>
        <p :if={msg = Phoenix.Flash.get(assigns[:flash] || %{}, :info)} class="note">{msg}</p>
        <p :if={msg = Phoenix.Flash.get(assigns[:flash] || %{}, :error)} class="note bad">{msg}</p>
        {@inner_content}
      </body>
    </html>
    """
  end

  @doc "The page's one script: connects the live page and keeps the picture of the browser fresh."
  def script,
    do: """
    const token = document.querySelector("meta[name='csrf-token']").content;
    new LiveView.LiveSocket("/live", Phoenix.Socket, { params: { _csrf_token: token } }).connect();
    setInterval(() => {
      const live = document.getElementById("live");
      if (live) live.src = "/frame?n=" + Date.now();
    }, 400);
    """
end

defmodule ApertureWeb.ErrorHTML do
  @moduledoc false
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end
