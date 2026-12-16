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
    # The name of the stored credential its runs sign in with, where its map has a login.
    field :credential, :string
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
    # The job's credential when this run was started: a name, never the credential.
    field :credential, :string
    # The values the operator gave, as JSON.
    field :values, :string, default: "{}"
    field :started_by, :string
    # The job's result columns when this run was started, and what the agent reported, as JSON.
    field :columns, :string, default: ""
    field :report, :string
    # Where the run came from a list: the batch, and which of its rows (0 is the first).
    field :batch_id, :id
    field :row, :integer
    # queued, running, done, "needs action" (it finished, and asked for an action the map lacks),
    # failed or stopped
    field :status, :string
    field :result, :string
    # The broker's own id for the browser session of this run: audit entries and frames carry it.
    field :session_run, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end
end

defmodule Aperture.Jobs.Batch do
  @moduledoc "A list someone uploaded to start a job once for each of its rows. The list is kept as it was."
  use Ecto.Schema

  schema "batches" do
    field :job_id, :id
    field :job_name, :string
    field :file_name, :string
    field :started_by, :string
    # The file's header and its rows, as JSON: a list of texts, and a list of such lists.
    field :header, :string
    field :rows, :string
    # The job's result columns when the batch was started.
    field :columns, :string, default: ""
    timestamps(type: :utc_datetime)
  end
end

defmodule Aperture.Jobs.Request do
  @moduledoc """
  Something an agent needed during a run that no action in the map does. A normal outcome, not an
  error: it goes to whoever writes the map, who adds the action or decides it should not exist.
  """
  use Ecto.Schema

  schema "requests" do
    field :run_id, :id
    field :job_name, :string
    field :map, :string
    # The page the agent was on when it asked: the state the map calls it, and its address.
    field :state, :string
    field :url, :string
    # The agent's own words. Text from an agent: shown to a person, never acted on by the broker.
    field :need, :string
    # open, done or dismissed
    field :status, :string, default: "open"
    field :closed_by, :string
    timestamps(type: :utc_datetime)
  end
end
