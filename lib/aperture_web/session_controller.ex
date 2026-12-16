defmodule ApertureWeb.SessionController do
  @moduledoc "Signing in and out, and changing one's own password."
  use Phoenix.Controller, formats: [:html]
  alias Aperture.People
  alias ApertureWeb.Auth

  def new(conn, _params), do: render(conn, :new, nobody: not People.any?())

  def create(conn, %{"email" => email, "password" => password}) do
    case People.authenticate(email, password) do
      {:ok, person} ->
        conn |> Auth.sign_in(person) |> redirect(to: "/")

      :error ->
        conn
        |> put_flash(:error, "That address and password do not match anyone who can sign in.")
        |> redirect(to: "/sign-in")
    end
  end

  def create(conn, _), do: conn |> put_status(400) |> text("bad request")

  def delete(conn, _params), do: conn |> Auth.sign_out() |> redirect(to: "/sign-in")

  def password(conn, _params), do: render(conn, :password)

  def change_password(conn, %{"current" => current, "new" => new}) do
    case People.change_password(conn.assigns.current_user, current, new) do
      {:ok, person} ->
        # The new password ends every other session; this one carries on.
        conn
        |> Auth.sign_in(person)
        |> put_flash(:info, "Your password is changed.")
        |> redirect(to: "/")

      {:error, why} ->
        conn |> put_flash(:error, why) |> redirect(to: "/password")
    end
  end

  def change_password(conn, _), do: conn |> put_status(400) |> text("bad request")
end

defmodule ApertureWeb.SessionHTML do
  @moduledoc false
  use Phoenix.Component

  def new(assigns) do
    ~H"""
    <h1>Sign in</h1>
    <p :if={@nobody} class="note">
      Nobody can sign in yet. Make the first admin on the machine Aperture runs on:
      <code>mix aperture.user you@example.com admin</code>
    </p>
    <form method="post" action="/sign-in">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label>E-mail <input type="email" name="email" required autofocus /></label>
      <label>Password <input type="password" name="password" required /></label>
      <button>Sign in</button>
    </form>
    """
  end

  def password(assigns) do
    ~H"""
    <h1>Change your password</h1>
    <p>At least 12 characters. Changing it signs you out everywhere else.</p>
    <form method="post" action="/password">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label>Current password <input type="password" name="current" required /></label>
      <label>New password <input type="password" name="new" required minlength="12" /></label>
      <button>Change password</button>
    </form>
    """
  end
end
