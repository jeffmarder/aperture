defmodule ApertureWeb.PeopleController do
  @moduledoc "For admins: who may sign in, and with which roles."
  use Phoenix.Controller, formats: [:html]
  alias Aperture.People

  def index(conn, _params), do: page(conn, nil)

  def create(conn, params) do
    case People.add(params["email"], roles(params)) do
      # Rendered, not redirected to: the password is on this one page and nowhere else.
      {:ok, person, password} -> page(conn, {person.email, password})
      {:error, why} -> conn |> put_flash(:error, why) |> redirect(to: "/people")
    end
  end

  def update(conn, %{"id" => id} = params) do
    with %{} = person <- People.get(id),
         {:ok, _} <- People.update(person, roles(params), params["active"] == "true") do
      conn |> put_flash(:info, "#{person.email} is updated.") |> redirect(to: "/people")
    else
      {:error, why} when is_binary(why) ->
        conn |> put_flash(:error, why) |> redirect(to: "/people")

      _ ->
        conn |> put_status(404) |> text("not found")
    end
  end

  def reset(conn, %{"id" => id}) do
    case People.get(id) do
      nil ->
        conn |> put_status(404) |> text("not found")

      person ->
        {:ok, password} = People.reset_password(person)
        page(conn, {person.email, password})
    end
  end

  defp page(conn, secret),
    do: render(conn, :index, people: People.list(), all_roles: People.all_roles(), secret: secret)

  defp roles(%{"roles" => roles}) when is_list(roles), do: roles
  defp roles(_), do: []
end

defmodule ApertureWeb.PeopleHTML do
  @moduledoc false
  use Phoenix.Component
  alias Aperture.People

  def index(assigns) do
    ~H"""
    <h1>People</h1>
    <div :if={@secret} class="once">
      <p>
        <strong>{elem(@secret, 0)}</strong>
        can sign in with this password: <code>{elem(@secret, 1)}</code>
      </p>
      <p>It is shown this once. Give it to them; they change it after signing in.</p>
    </div>
    <table>
      <tr :for={person <- @people}>
        <td>{person.email}</td>
        <td>
          <form method="post" action={"/people/#{person.id}"}>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <label :for={role <- @all_roles} style="display:inline;margin-right:1rem">
              <input
                type="checkbox"
                name="roles[]"
                value={role}
                checked={role in People.roles(person)}
              /> {role}
            </label>
            <label style="display:inline;margin-right:1rem">
              <input type="hidden" name="active" value="false" />
              <input type="checkbox" name="active" value="true" checked={person.active} /> may sign in
            </label>
            <button>Save</button>
          </form>
          <form method="post" action={"/people/#{person.id}/reset"}>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <button>New password</button>
          </form>
        </td>
      </tr>
    </table>
    <h2>Add someone</h2>
    <form method="post" action="/people">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label>E-mail <input type="email" name="email" required /></label>
      <p>
        <label :for={role <- @all_roles} style="display:inline;margin-right:1rem">
          <input type="checkbox" name="roles[]" value={role} /> {role}
        </label>
      </p>
      <button>Add</button>
    </form>
    <p>
      Operators start and watch runs. Approvers decide the actions that are held for a person.
      Authors write maps and define jobs. Admins manage this page.
    </p>
    """
  end
end
