defmodule ApertureWeb.CredentialsController do
  @moduledoc """
  For admins: the credentials the broker signs in to sites with. A password goes in and is never
  shown again, here or anywhere.
  """
  use Phoenix.Controller, formats: [:html]
  alias Aperture.Credentials

  def index(conn, _params) do
    render(conn, :index,
      credentials: Credentials.list(),
      changes: Credentials.changes(),
      key: Credentials.key()
    )
  end

  def create(conn, params) do
    case Credentials.add(params, conn.assigns.current_user) do
      {:ok, c} -> back(conn, :info, "#{c.name} is stored.")
      {:error, why} -> back(conn, :error, why)
    end
  end

  def update(conn, %{"id" => id} = params) do
    with %{} = credential <- found(id),
         {:ok, c} <- Credentials.replace(credential, params, conn.assigns.current_user) do
      back(conn, :info, "#{c.name} is replaced.")
    else
      nil -> conn |> put_status(404) |> text("not found")
      {:error, why} -> back(conn, :error, why)
    end
  end

  def delete(conn, %{"id" => id}) do
    with %{} = credential <- found(id),
         :ok <- Credentials.delete(credential, conn.assigns.current_user) do
      back(conn, :info, "#{credential.name} is deleted.")
    else
      nil -> conn |> put_status(404) |> text("not found")
      {:error, why} -> back(conn, :error, why)
    end
  end

  defp found(id) do
    case Integer.parse(id) do
      {id, ""} -> Credentials.get(id)
      _ -> nil
    end
  end

  # Always a redirect: a page that came from a POST would be sent again, password and all, on reload.
  defp back(conn, kind, message),
    do: conn |> put_flash(kind, message) |> redirect(to: "/credentials")
end

defmodule ApertureWeb.CredentialsHTML do
  @moduledoc false
  use Phoenix.Component
  alias Aperture.Credentials

  def index(assigns) do
    ~H"""
    <h1>Credentials</h1>
    <p>
      What the broker signs in to a site with. A job names one; the broker signs in before the
      agent's page exists, so the agent sees neither the login form nor the password. A password
      is stored encrypted and is never shown again: to change one, replace it.
    </p>
    <p :if={@key == :none} class="note bad">
      The broker has no key, so it cannot store a password. Run <code>mix aperture.key</code>,
      put the line it prints in the broker's environment, and start the broker again.
    </p>
    <p :if={match?({:error, _}, @key)} class="note bad">{elem(@key, 1)}</p>
    <p :if={@credentials == []}>None are stored.</p>
    <table :if={@credentials != []}>
      <tr>
        <th>Name</th><th>Site</th><th>Username</th><th>Last changed</th><th>Used by</th><th></th>
      </tr>
      <tr :for={credential <- @credentials}>
        <td><code>{credential.name}</code></td>
        <td>{credential.origin}</td>
        <td>{credential.username}</td>
        <td>{credential.updated_at} by {credential.updated_by}</td>
        <td>{Enum.join(Credentials.jobs_using(credential.name), ", ")}</td>
        <td>
          <form
            :if={match?({:ok, _}, @key)}
            method="post"
            action={"/credentials/#{credential.id}"}
            autocomplete="off"
          >
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <label>Site <input type="text" name="origin" value={credential.origin} required /></label>
            <label>Username
            <input type="text" name="username" required maxlength="200" autocomplete="off" /></label>
            <label>
              Password
              <input
                type="password"
                name="password"
                required
                maxlength="1000"
                autocomplete="new-password"
              />
            </label>
            <button>Replace</button>
          </form>
          <form method="post" action={"/credentials/#{credential.id}/delete"}>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <button>Delete</button>
          </form>
        </td>
      </tr>
    </table>
    <h2>Store one</h2>
    <form :if={match?({:ok, _}, @key)} method="post" action="/credentials" autocomplete="off">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label>
        Name (lowercase letters, digits, _ and -; jobs refer to it)
        <input type="text" name="name" required maxlength="40" />
      </label>
      <label>
        Site, as in the map's <code>origin</code>: https://host, with no path. The broker uses
        this credential nowhere else.
        <input type="text" name="origin" required placeholder="https://portal.example.com" />
      </label>
      <label>Username
      <input type="text" name="username" required maxlength="200" autocomplete="off" /></label>
      <label>
        Password
        <input type="password" name="password" required maxlength="1000" autocomplete="new-password" />
      </label>
      <button>Store</button>
    </form>
    <h2 :if={@changes != []}>Changes</h2>
    <table :if={@changes != []}>
      <tr :for={change <- @changes}>
        <td>{change.inserted_at}</td>
        <td><code>{change.name}</code> ({change.origin})</td>
        <td>{change.change} by {change.by}</td>
      </tr>
    </table>
    """
  end
end
