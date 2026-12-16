defmodule ApertureWeb.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :aperture

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: {ApertureWeb, :session_options, []}]],
    longpoll: false
  )

  # Phoenix's and LiveView's own scripts, as they ship. There is no build step.
  plug Plug.Static, at: "/assets", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug(Plug.Static,
    at: "/assets",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)
  )

  # Multipart is for the lists operators upload; the limit is a little over the 1 MB a list may be.
  plug Plug.Parsers, parsers: [:urlencoded, :multipart], pass: ["*/*"], length: 1_200_000
  plug Plug.Head
  plug :session
  plug ApertureWeb.Router

  defp session(conn, _),
    do: Plug.Session.call(conn, Plug.Session.init(ApertureWeb.session_options()))
end
