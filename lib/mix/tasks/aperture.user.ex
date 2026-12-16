defmodule Mix.Tasks.Aperture.User do
  @shortdoc "Adds a person who may sign in, or sets their roles"
  @moduledoc """
  Adds a person, or changes one who is already there. This is how the first admin is made.

      mix aperture.user ada@example.com admin,approver    add, or set the roles
      mix aperture.user ada@example.com --reset           a new password

  A new password is printed once. Its owner changes it after signing in. Roles: operator,
  approver, author, admin.
  """
  use Mix.Task
  alias Aperture.People

  @impl true
  def run(args) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:ecto_sqlite3)
    {:ok, _} = Aperture.Repo.start_link()
    Ecto.Migrator.run(Aperture.Repo, :up, all: true, log: false)

    case args do
      [email, "--reset"] ->
        person = People.by_email(email) || Mix.raise("Nobody here has the address #{email}")
        {:ok, password} = People.reset_password(person)
        say(person.email, password)

      [email, roles] ->
        roles = String.split(roles, ",", trim: true)

        case People.by_email(email) do
          nil ->
            case People.add(email, roles) do
              {:ok, person, password} -> say(person.email, password)
              {:error, why} -> Mix.raise(why)
            end

          person ->
            case People.update(person, roles, person.active) do
              {:ok, person} -> Mix.shell().info("#{person.email} is now: #{person.roles}")
              {:error, why} -> Mix.raise(why)
            end
        end

      _ ->
        Mix.raise("Usage: mix aperture.user EMAIL ROLE[,ROLE] | mix aperture.user EMAIL --reset")
    end
  end

  defp say(email, password),
    do: Mix.shell().info("#{email} can sign in with this password, shown once: #{password}")
end
