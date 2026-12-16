defmodule Aperture.People do
  @moduledoc """
  The people who may sign in, and what each may do.

      operator   start and watch runs
      approver   decide the actions that are held for a person
      author     write maps and define jobs
      admin      add people, set their roles, reset their passwords

  A person can hold several roles. Passwords are stored only as PBKDF2 hashes. A new or reset
  password is made here, shown once to whoever asked for it, and changed by its owner afterwards.
  There is always at least one active admin: the last one cannot be demoted or turned off.
  """
  import Ecto.Query
  alias Aperture.People.Person
  alias Aperture.Repo

  @roles ~w(operator approver author admin)
  @min_password 12

  def all_roles, do: @roles

  def list, do: Repo.all(from(p in Person, order_by: p.email))
  def any?, do: Repo.exists?(Person)
  def get(id), do: Repo.get(Person, id)
  def by_email(email), do: Repo.get_by(Person, email: tidy(email))

  def roles(%Person{roles: roles}), do: String.split(roles, ",", trim: true)
  def role?(%Person{active: true} = person, role), do: role in roles(person)
  def role?(_, _), do: false

  @doc "Adds a person. {:ok, person, password}: the password is shown once and never stored."
  def add(email, roles) do
    email = tidy(email)
    password = new_password()

    with :ok <- check_email(email),
         {:ok, roles} <- check_roles(roles) do
      %Person{email: email, roles: roles, password_hash: Pbkdf2.hash_pwd_salt(password)}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:email)
      |> Repo.insert()
      |> case do
        {:ok, person} -> {:ok, person, password}
        {:error, _} -> {:error, "#{email} is already here"}
      end
    end
  end

  @doc "Sets a person's roles and whether they may sign in at all."
  def update(%Person{} = person, roles, active) when is_boolean(active) do
    with {:ok, roles} <- check_roles(roles),
         :ok <- keep_an_admin(person, roles, active) do
      person |> Ecto.Changeset.change(roles: roles, active: active) |> Repo.update()
    end
  end

  @doc "Gives a person a new password. {:ok, password}: shown once. It signs them out everywhere."
  def reset_password(%Person{} = person) do
    password = new_password()
    {:ok, _} = set_password(person, password)
    {:ok, password}
  end

  @doc "A person changes their own password, proving they know the current one."
  def change_password(%Person{} = person, current, new) do
    cond do
      not Pbkdf2.verify_pass(to_string(current), person.password_hash) ->
        {:error, "The current password is not right."}

      not is_binary(new) or String.length(new) < @min_password ->
        {:error, "A password needs at least #{@min_password} characters."}

      new == current ->
        {:error, "The new password is the same as the current one."}

      true ->
        set_password(person, new)
    end
  end

  @doc "{:ok, person} for an active person and their password; :error for anything else, in the same time."
  def authenticate(email, password) when is_binary(email) and is_binary(password) do
    case by_email(email) do
      %Person{active: true} = person ->
        if Pbkdf2.verify_pass(password, person.password_hash), do: {:ok, person}, else: :error

      _ ->
        Pbkdf2.no_user_verify()
        :error
    end
  end

  def authenticate(_, _), do: :error

  @doc """
  What a browser session remembers beside the person's id. It changes when the password does, so
  a new password ends every session that was signed in with the old one.
  """
  def stamp(%Person{password_hash: hash}),
    do: :sha256 |> :crypto.hash(hash) |> Base.url_encode64() |> binary_part(0, 16)

  defp set_password(person, password),
    do:
      person
      |> Ecto.Changeset.change(password_hash: Pbkdf2.hash_pwd_salt(password))
      |> Repo.update()

  defp new_password, do: Base.url_encode64(:crypto.strong_rand_bytes(15))

  defp tidy(email), do: email |> to_string() |> String.trim() |> String.downcase()

  defp check_email(email) do
    if String.length(email) <= 160 and Regex.match?(~r/^[^\s@]+@[^\s@]+$/, email),
      do: :ok,
      else: {:error, "That is not an e-mail address."}
  end

  defp check_roles(roles) when is_list(roles) do
    case Enum.uniq(roles) -- @roles do
      [] -> {:ok, @roles |> Enum.filter(&(&1 in roles)) |> Enum.join(",")}
      unknown -> {:error, "There is no role called #{Enum.join(unknown, ", ")}."}
    end
  end

  defp check_roles(_), do: {:error, "Roles must be a list."}

  defp keep_an_admin(person, roles, active) do
    stays_admin = active and "admin" in String.split(roles, ",")

    others =
      Repo.exists?(
        from(p in Person,
          where: p.id != ^person.id and p.active and like(p.roles, "%admin%")
        )
      )

    if role?(person, "admin") and not stays_admin and not others,
      do: {:error, "#{person.email} is the only admin. Make someone else an admin first."},
      else: :ok
  end
end
