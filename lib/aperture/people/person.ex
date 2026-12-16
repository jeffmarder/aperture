defmodule Aperture.People.Person do
  @moduledoc "Someone who may sign in: an e-mail address, a password hash, and roles."
  use Ecto.Schema

  schema "people" do
    field(:email, :string)
    field(:password_hash, :string, redact: true)
    # The roles' names, separated by commas. Read them with Aperture.People.roles/1.
    field(:roles, :string, default: "")
    field(:active, :boolean, default: true)
    timestamps(type: :utc_datetime)
  end
end
