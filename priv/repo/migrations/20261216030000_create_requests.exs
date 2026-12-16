defmodule Aperture.Repo.Migrations.CreateRequests do
  use Ecto.Migration

  def change do
    create table(:requests) do
      add :run_id, references(:runs, on_delete: :nilify_all)
      add :job_name, :string, null: false
      add :map, :string, null: false
      add :state, :string, null: false
      add :url, :text
      add :need, :text, null: false
      add :status, :string, null: false, default: "open"
      add :closed_by, :string
      timestamps(type: :utc_datetime)
    end

    create index(:requests, [:status])
    create index(:requests, [:run_id])
  end
end
