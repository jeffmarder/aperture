defmodule ApertureWeb.Router do
  @moduledoc false
  use Phoenix.Router
  import Phoenix.Controller
  import Phoenix.LiveView.Router
  import Plug.Conn

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_flash
    plug :put_root_layout, html: {ApertureWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :private_pages
    plug ApertureWeb.Auth, :fetch
  end

  pipeline :signed_in do
    plug ApertureWeb.Auth, :signed_in
  end

  pipeline :approver do
    plug ApertureWeb.Auth, {:role, "approver"}
  end

  pipeline :operator do
    plug ApertureWeb.Auth, {:role, "operator"}
  end

  pipeline :author do
    plug ApertureWeb.Auth, {:role, "author"}
  end

  pipeline :admin do
    plug ApertureWeb.Auth, {:role, "admin"}
  end

  # The page's script. Outside the browser pipeline: its forgery check refuses to hand a script
  # to a plain request, and this one holds nothing private.
  scope "/", ApertureWeb do
    get "/app.js", ControlController, :script
  end

  scope "/", ApertureWeb do
    pipe_through :browser
    get "/sign-in", SessionController, :new
    post "/sign-in", SessionController, :create
  end

  scope "/", ApertureWeb do
    pipe_through [:browser, :signed_in]
    post "/sign-out", SessionController, :delete
    get "/password", SessionController, :password
    post "/password", SessionController, :change_password
    get "/frame", ControlController, :frame

    get "/jobs", JobsController, :index
    get "/requests", JobsController, :requests
    get "/runs/:id/result.csv", JobsController, :result
    get "/batches/:id/result.csv", JobsController, :batch_result

    live_session :signed_in, on_mount: ApertureWeb.Auth do
      live "/", ControlRoomLive
      live "/runs", RunsLive
      live "/runs/:id", RunsLive
      live "/batches/:batch", RunsLive
    end
  end

  scope "/", ApertureWeb do
    pipe_through [:browser, :signed_in, :operator]
    post "/jobs/:id/start", JobsController, :start
    post "/runs/:id/stop", JobsController, :stop
    post "/jobs/:id/batch", JobsController, :batch
    post "/batches/:id/stop", JobsController, :batch_stop
  end

  scope "/", ApertureWeb do
    pipe_through [:browser, :signed_in, :author]
    get "/jobs/new", JobsController, :new
    post "/jobs", JobsController, :create
    get "/jobs/:id/edit", JobsController, :edit
    post "/jobs/:id", JobsController, :update
    post "/requests/:id", JobsController, :close_request
  end

  scope "/", ApertureWeb do
    pipe_through [:browser, :signed_in, :approver]
    post "/decide", ControlController, :decide
  end

  scope "/people", ApertureWeb do
    pipe_through [:browser, :signed_in, :admin]
    get "/", PeopleController, :index
    post "/", PeopleController, :create
    post "/:id", PeopleController, :update
    post "/:id/reset", PeopleController, :reset
  end

  scope "/credentials", ApertureWeb do
    pipe_through [:browser, :signed_in, :admin]
    get "/", CredentialsController, :index
    post "/", CredentialsController, :create
    post "/:id", CredentialsController, :update
    post "/:id/delete", CredentialsController, :delete
  end

  # These pages show a site's content and people's names: no cache keeps them, no other site learns the address.
  defp private_pages(conn, _),
    do:
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
end
