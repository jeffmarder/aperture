defmodule Aperture.Repo.Migrations.CreatePeople do
  use Ecto.Migration

  def change do
    create table(:people) do
      add :email, :string, null: false
      add :password_hash, :string, null: false
      add :roles, :string, null: false, default: ""
      add :active, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    create unique_index(:people, [:email])
  end
end
