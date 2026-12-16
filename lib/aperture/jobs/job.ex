defmodule Aperture.Jobs.Job do
  @moduledoc "A task an operator can start: a map, instructions for the agent, and the fields to fill in."
  use Ecto.Schema

  schema "jobs" do
    field :name, :string
    # A map file's name in the maps directory.
    field :map, :string
    # What the agent is asked to do. {{field}} stands for a value given when the job is started.
    field :instructions, :string
    # The fields' names, separated by commas. Read them with Aperture.Jobs.fields/1.
    field :fields, :string, default: ""
    # The columns of the result the agent reports, separated by commas. Aperture.Jobs.results/1.
    field :results, :string, default: ""
    field :created_by, :string
    timestamps(type: :utc_datetime)
  end
end

defmodule Aperture.Jobs.Run do
  @moduledoc "One time a job was started: by whom, with which values, and how it ended."
  use Ecto.Schema

  schema "runs" do
    field :job_id, :id
    field :job_name, :string
    field :map, :string
    field :prompt, :string
    # The values the operator gave, as JSON.
    field :values, :string, default: "{}"
    field :started_by, :string
    # The job's result columns when this run was started, and what the agent reported, as JSON.
    field :columns, :string, default: ""
    field :report, :string
    # queued, running, done, failed or stopped
    field :status, :string
    field :result, :string
    # The broker's own id for the browser session of this run: audit entries and frames carry it.
    field :session_run, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end
end
