defmodule Aperture.Repo.Migrations.AddResults do
  use Ecto.Migration

  def change do
    alter table(:jobs) do
      add :results, :string, null: false, default: ""
    end

    alter table(:runs) do
      add :columns, :string, null: false, default: ""
      add :report, :text
    end
  end
end
