defmodule ApertureWeb.JobsController do
  @moduledoc "Jobs: authors define them, operators start them."
  use Phoenix.Controller, formats: [:html]
  alias Aperture.{Jobs, People, Runner}

  def index(conn, _params) do
    person = conn.assigns.current_user

    render(conn, :index,
      jobs: Jobs.list(),
      operator: People.role?(person, "operator"),
      author: People.role?(person, "author")
    )
  end

  def new(conn, _params), do: form(conn, nil, %{})

  def edit(conn, %{"id" => id}) do
    case Jobs.get(id) do
      nil ->
        not_found(conn)

      job ->
        form(
          conn,
          job,
          Map.new(Map.take(job, [:name, :map, :instructions, :fields, :results]), fn {k, v} ->
            {to_string(k), v}
          end)
        )
    end
  end

  def create(conn, params), do: save(conn, nil, params)

  def update(conn, %{"id" => id} = params) do
    case Jobs.get(id) do
      nil -> not_found(conn)
      job -> save(conn, job, params)
    end
  end

  @doc "An operator starts a job with the values its fields ask for."
  def start(conn, %{"id" => id} = params) do
    with %{} = job <- Jobs.get(id),
         {:ok, run} <- Jobs.start(job, Map.get(params, "values", %{}), conn.assigns.current_user) do
      redirect(conn, to: "/runs/#{run.id}")
    else
      nil -> not_found(conn)
      {:error, why} -> conn |> put_flash(:error, why) |> redirect(to: "/jobs")
    end
  end

  @doc "An operator uploads a list; the job is started once for each row."
  def batch(conn, %{"id" => id} = params) do
    job = Jobs.get(id)

    started =
      with %Plug.Upload{path: path, filename: name} <- params["list"],
           {:ok, text} <- File.read(path) do
        job && Jobs.start_batch(job, name, text, conn.assigns.current_user)
      else
        _ -> {:error, ["Choose a CSV file to upload."]}
      end

    case started do
      nil -> not_found(conn)
      {:ok, batch} -> redirect(conn, to: "/batches/#{batch.id}")
      {:error, why} -> conn |> put_flash(:error, Enum.join(why, " ")) |> redirect(to: "/jobs")
    end
  end

  @doc "A batch as a CSV file, for anyone signed in."
  def batch_result(conn, %{"id" => id}) do
    with {id, ""} <- Integer.parse(id), %{} = batch <- Jobs.batch(id) do
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="batch-#{batch.id}.csv"))
      |> send_resp(200, Jobs.batch_csv(batch))
    else
      _ -> not_found(conn)
    end
  end

  @doc "An operator stops what is left of a batch."
  def batch_stop(conn, %{"id" => id}) do
    with {id, ""} <- Integer.parse(id), %{} = batch <- Jobs.batch(id) do
      Jobs.stop_batch(batch)
      redirect(conn, to: "/batches/#{batch.id}")
    else
      _ -> not_found(conn)
    end
  end

  @doc "A run as a CSV file, for anyone signed in."
  def result(conn, %{"id" => id}) do
    with {id, ""} <- Integer.parse(id), %{} = run <- Jobs.run(id) do
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="run-#{run.id}.csv"))
      |> send_resp(200, Jobs.csv(run))
    else
      _ -> not_found(conn)
    end
  end

  @doc "An operator stops a run."
  def stop(conn, %{"id" => id}) do
    case Integer.parse(id) do
      {id, ""} -> Runner.stop(id)
      _ -> :error
    end

    redirect(conn, to: "/runs/#{id}")
  end

  defp save(conn, job, params) do
    case Jobs.save(job, params, conn.assigns.current_user) do
      {:ok, _} -> conn |> put_flash(:info, "The job is saved.") |> redirect(to: "/jobs")
      {:error, why} -> conn |> put_flash(:error, why) |> form(job, params)
    end
  end

  defp form(conn, job, values),
    do: render(conn, :form, job: job, values: values, maps: Jobs.maps())

  defp not_found(conn), do: conn |> put_status(404) |> text("not found")
end

defmodule ApertureWeb.JobsHTML do
  @moduledoc false
  use Phoenix.Component
  alias Aperture.Jobs

  def index(assigns) do
    ~H"""
    <h1>Jobs</h1>
    <p :if={@jobs == []}>There are no jobs yet. An author defines them.</p>
    <div :for={job <- @jobs} class="job">
      <h2>{job.name}</h2>
      <p>On <code>{job.map}</code>. <a :if={@author} href={"/jobs/#{job.id}/edit"}>Change</a></p>
      <pre>{job.instructions}</pre>
      <p :if={Jobs.results(job) != []}>Reports: {Enum.join(Jobs.results(job), ", ")}</p>
      <form :if={@operator} method="post" action={"/jobs/#{job.id}/start"}>
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <label :for={field <- Jobs.fields(job)}>
          {field} <input type="text" name={"values[#{field}]"} required maxlength="500" />
        </label>
        <button>Start</button>
      </form>
      <form
        :if={@operator and Jobs.fields(job) != []}
        method="post"
        action={"/jobs/#{job.id}/batch"}
        enctype="multipart/form-data"
      >
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <label>
          Or start it once for each row of a list: a CSV file whose header row has {Enum.join(
            Jobs.fields(job),
            ", "
          )}
          <input type="file" name="list" accept=".csv,text/csv" required />
        </label>
        <button>Start a run for each row</button>
      </form>
    </div>
    <p :if={@author}><a href="/jobs/new">Define a job</a></p>
    """
  end

  def form(assigns) do
    ~H"""
    <h1>{if @job, do: "Change the job", else: "Define a job"}</h1>
    <p>
      A job says what to do; its map says what can be done. Nothing written here lets the agent do
      more than the map allows.
    </p>
    <form method="post" action={if @job, do: "/jobs/#{@job.id}", else: "/jobs"}>
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label>Name <input type="text" name="name" value={@values["name"]} required maxlength="80" /></label>
      <label>
        Map
        <select name="map" required>
          <option :for={{file, app} <- @maps} value={file} selected={file == @values["map"]}>
            {file} ({app})
          </option>
        </select>
      </label>
      <label>
        Instructions for the agent. Write a field as {"{{name}}"}. <textarea
          name="instructions"
          rows="8"
          cols="80"
          required
          maxlength="4000"
        >{@values["instructions"]}</textarea>
      </label>
      <label>
        Fields the person starting the job fills in (names, separated by commas)
        <input type="text" name="fields" value={@values["fields"]} />
      </label>
      <label>
        Columns of the result the agent reports, if the job has one (names, separated by commas)
        <input type="text" name="results" value={@values["results"]} />
      </label>
      <button>Save</button>
    </form>
    """
  end
end
