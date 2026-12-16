defmodule Aperture.Repo.Migrations.CreateBatches do
  use Ecto.Migration

  def change do
    create table(:batches) do
      add :job_id, references(:jobs, on_delete: :nilify_all)
      add :job_name, :string, null: false
      add :file_name, :string, null: false
      add :started_by, :string, null: false
      add :header, :text, null: false
      add :rows, :text, null: false
      add :columns, :string, null: false, default: ""
      timestamps(type: :utc_datetime)
    end

    alter table(:runs) do
      add :batch_id, references(:batches, on_delete: :nilify_all)
      add :row, :integer
    end

    create index(:runs, [:batch_id])
  end
end
