defmodule Aperture.Repo.Migrations.CreateJobsAndRuns do
  use Ecto.Migration

  def change do
    create table(:jobs) do
      add :name, :string, null: false
      add :map, :string, null: false
      add :instructions, :text, null: false
      add :fields, :string, null: false, default: ""
      add :created_by, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:jobs, [:name])

    create table(:runs) do
      add :job_id, references(:jobs, on_delete: :nilify_all)
      add :job_name, :string, null: false
      add :map, :string, null: false
      add :prompt, :text, null: false
      add :values, :text, null: false, default: "{}"
      add :started_by, :string, null: false
      add :status, :string, null: false
      add :result, :text
      add :session_run, :string
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create index(:runs, [:status])
  end
end
