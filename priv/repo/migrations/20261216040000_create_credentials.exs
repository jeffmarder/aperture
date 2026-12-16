defmodule Aperture.Repo.Migrations.CreateCredentials do
  use Ecto.Migration

  def change do
    create table(:credentials) do
      add :name, :string, null: false
      add :origin, :string, null: false
      add :username, :string, null: false
      # The password, encrypted. Never the password itself.
      add :secret, :binary, null: false
      add :updated_by, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:credentials, [:name])

    # Who added, replaced or deleted which credential. Never a username or a password.
    create table(:credential_changes) do
      add :name, :string, null: false
      add :origin, :string, null: false
      add :change, :string, null: false
      add :by, :string, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    alter table(:jobs) do
      add :credential, :string
    end

    alter table(:runs) do
      add :credential, :string
    end
  end
end
