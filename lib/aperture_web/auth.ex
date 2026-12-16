defmodule ApertureWeb.Auth do
  @moduledoc """
  Who is asking. A signed-in browser holds a person's id and a stamp of their password; a session
  whose person is gone, turned off, or has a new password is nobody.
  """
  import Phoenix.Controller
  import Plug.Conn
  alias Aperture.People

  def init(what), do: what

  def call(conn, :fetch), do: assign(conn, :current_user, person(get_session(conn)))

  def call(%{assigns: %{current_user: nil}} = conn, :signed_in),
    do: conn |> redirect(to: "/sign-in") |> halt()

  def call(conn, :signed_in), do: conn

  def call(conn, {:role, role}) do
    if People.role?(conn.assigns.current_user, role) do
      conn
    else
      conn
      |> put_status(403)
      |> text("Only #{article(role)} #{role} can do that.")
      |> halt()
    end
  end

  @doc "For the live page: the same test, from the same session."
  def on_mount(:default, _params, session, socket) do
    case person(session) do
      nil -> {:halt, Phoenix.LiveView.redirect(socket, to: "/sign-in")}
      person -> {:cont, Phoenix.Component.assign(socket, :current_user, person)}
    end
  end

  def sign_in(conn, person),
    do:
      conn
      |> configure_session(renew: true)
      |> put_session("person", person.id)
      |> put_session("stamp", People.stamp(person))

  def sign_out(conn), do: configure_session(conn, drop: true)

  defp person(%{"person" => id, "stamp" => stamp}) do
    case People.get(id) do
      %{active: true} = person -> if People.stamp(person) == stamp, do: person
      _ -> nil
    end
  end

  defp person(_), do: nil

  defp article(role), do: if(String.starts_with?(role, ~w(a o)), do: "an", else: "a")
end
