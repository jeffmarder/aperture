defmodule Aperture.Jobs do
  @moduledoc """
  Jobs and their runs. A map says what may be done on a site; a job says what to do this time: which
  map, what the agent is asked, and which values the person starting it fills in. A job cannot
  widen what its map allows.

  Runs go one at a time, in the order they were started: there is one browser session.
  """
  import Ecto.Query
  alias Aperture.Jobs.{Job, Run}
  alias Aperture.Repo

  @ident ~r/^[a-z][a-z0-9_]{0,39}$/
  @placeholder ~r/\{\{\s*([^}\s]*)\s*\}\}/
  @max_fields 10
  @max_value 500

  # --- maps ------------------------------------------------------------------------------------

  @doc "The map files a job can use: every file in the maps directory that validates, with its application's name."
  def maps do
    for path <- Path.wildcard(Path.join(Aperture.maps_dir(), "*.yaml")),
        {:ok, map} <- [Aperture.MapFile.load(path)],
        do: {Path.basename(path), map.app}
  end

  @doc "Where a job's map file is. The name is a bare file name: it cannot lead out of the maps directory."
  def map_path(name) do
    if Regex.match?(~r/^[A-Za-z0-9_-]+\.yaml$/, name),
      do: {:ok, Path.join(Aperture.maps_dir(), name)},
      else: {:error, "#{inspect(name)} is not a map file's name"}
  end

  # --- jobs ------------------------------------------------------------------------------------

  def list, do: Repo.all(from j in Job, order_by: j.name)
  def get(id), do: Repo.get(Job, id)
  def fields(%Job{fields: fields}), do: String.split(fields, ",", trim: true)
  def results(%Job{results: results}), do: String.split(results, ",", trim: true)

  @doc """
  Adds a job, or changes one. `attrs` has name, map, instructions, fields and results (names
  separated by commas or spaces). The results are the columns of what the agent reports.
  """
  def save(job, attrs, %{email: by}) do
    name = attrs |> Map.get("name", "") |> String.trim()
    instructions = attrs |> Map.get("instructions", "") |> String.trim()
    fields = attrs |> Map.get("fields", "") |> String.split(~r/[,\s]+/, trim: true) |> Enum.uniq()

    results =
      attrs |> Map.get("results", "") |> String.split(~r/[,\s]+/, trim: true) |> Enum.uniq()

    used = @placeholder |> Regex.scan(instructions) |> Enum.map(&List.last/1) |> Enum.uniq()
    map = Map.get(attrs, "map", "")

    problem =
      cond do
        name == "" or String.length(name) > 80 ->
          "A job needs a name of at most 80 characters."

        map not in Enum.map(maps(), &elem(&1, 0)) ->
          "Choose one of the maps."

        instructions == "" or String.length(instructions) > 4000 ->
          "A job needs instructions of at most 4000 characters."

        length(fields) > @max_fields ->
          "A job can have at most #{@max_fields} fields."

        bad = Enum.find(fields, &(not Regex.match?(@ident, &1))) ->
          "#{inspect(bad)} is not a field name: use lowercase letters, digits and _."

        missing = Enum.find(used, &(&1 not in fields)) ->
          "The instructions use {{#{missing}}}, which is not one of the fields."

        unused = Enum.find(fields, &(&1 not in used)) ->
          "The field #{unused} is not used in the instructions: write {{#{unused}}} where its value goes."

        length(results) > @max_fields ->
          "A job can have at most #{@max_fields} result columns."

        bad = Enum.find(results, &(not Regex.match?(@ident, &1))) ->
          "#{inspect(bad)} is not a column name: use lowercase letters, digits and _."

        both = Enum.find(results, &(&1 in fields)) ->
          "#{both} is both a field and a result column: give them different names."

        true ->
          nil
      end

    if problem do
      {:error, problem}
    else
      (job || %Job{created_by: by})
      |> Ecto.Changeset.change(
        name: name,
        map: map,
        instructions: instructions,
        fields: Enum.join(fields, ","),
        results: Enum.join(results, ",")
      )
      |> Ecto.Changeset.unique_constraint(:name)
      |> Repo.insert_or_update()
      |> case do
        {:ok, job} -> {:ok, job}
        {:error, _} -> {:error, "There is already a job called #{name}."}
      end
    end
  end

  @doc "What the agent is asked, with the values in place. {:ok, prompt} or {:error, reason}."
  def prompt(%Job{} = job, values) when is_map(values) do
    bad =
      Enum.find_value(fields(job), fn f ->
        v = values[f]

        cond do
          not is_binary(v) or String.trim(v) == "" -> "#{f} is needed."
          String.length(v) > @max_value -> "#{f} is longer than #{@max_value} characters."
          true -> nil
        end
      end)

    if bad do
      {:error, bad}
    else
      {:ok, Regex.replace(@placeholder, job.instructions, fn _, f -> String.trim(values[f]) end)}
    end
  end

  # --- runs ------------------------------------------------------------------------------------

  @doc "Queues a run of the job with these values, started by this person. {:ok, run} or {:error, reason}."
  def start(%Job{} = job, values, %{email: by}) do
    with {:ok, prompt} <- prompt(job, values) do
      run =
        Repo.insert!(%Run{
          job_id: job.id,
          job_name: job.name,
          map: job.map,
          prompt: prompt,
          values: Jason.encode!(Map.take(values, fields(job))),
          started_by: by,
          columns: job.results,
          status: "queued"
        })

      Aperture.Runner.poke()
      {:ok, run}
    end
  end

  def run(id), do: Repo.get(Run, id)
  def runs(limit \\ 50), do: Repo.all(from r in Run, order_by: [desc: r.id], limit: ^limit)
  def running, do: Repo.one(from r in Run, where: r.status == "running", limit: 1)

  def next_queued,
    do: Repo.one(from r in Run, where: r.status == "queued", order_by: r.id, limit: 1)

  def values(%Run{values: json}), do: Jason.decode!(json)

  def columns(%Run{columns: columns}), do: String.split(columns, ",", trim: true)

  @doc "What the agent reported for a run: a map of column to text, or nil if it reported nothing."
  def reported(%Run{report: nil}), do: nil
  def reported(%Run{report: json}), do: Jason.decode!(json)

  # --- the result the agent reports --------------------------------------------------------------

  @max_report 2000

  @doc "The run whose agent is at work now, for the `report` tool: set by the runner, nil otherwise."
  def reporting, do: :persistent_term.get({Aperture, :reporting}, nil)
  def reporting(run_id), do: :persistent_term.put({Aperture, :reporting}, run_id)

  @doc "The columns the agent at work now is to report, or [] when there is nothing to report."
  def report_columns do
    with id when not is_nil(id) <- reporting(),
         %Run{} = run <- run(id),
         do: columns(run),
         else: (_ -> [])
  end

  @doc """
  Takes what the agent reports: one text value for each of the run's columns and nothing else.
  A later report replaces an earlier one. The session writes the attempt to the audit log.
  """
  def report(values) when is_map(values) do
    values = Map.new(values, fn {k, v} -> {to_string(k), v} end)
    run = reporting() && run(reporting())
    columns = if run, do: columns(run), else: []

    problem =
      cond do
        columns == [] ->
          "There is nothing to report in this run."

        missing = Enum.find(columns, &(not is_binary(values[&1]))) ->
          "#{missing} is missing: give every column, with an empty text where there is nothing."

        extra = Enum.find(Map.keys(values), &(&1 not in columns)) ->
          "#{extra} is not one of the columns."

        long = Enum.find(columns, &(String.length(values[&1]) > @max_report)) ->
          "#{long} is longer than #{@max_report} characters."

        true ->
          nil
      end

    Aperture.Session.reported(values, problem)

    if problem do
      {:error, problem}
    else
      mark(run, report: Jason.encode!(values))
      :ok
    end
  end

  @doc "A run as CSV: a header row and one row. Who, when, how it ended, its values, what was reported."
  def csv(%Run{} = run) do
    given = values(run)
    fields = Map.keys(given) |> Enum.sort()
    columns = columns(run)
    reported = reported(run)

    Aperture.CSV.encode([
      ~w(run job status started_by started_at finished_at) ++
        fields ++ columns ++ ~w(reported answer),
      [run.id, run.job_name, run.status, run.started_by, run.started_at, run.finished_at] ++
        Enum.map(fields, &given[&1]) ++
        Enum.map(columns, &(reported && reported[&1])) ++
        [if(reported, do: "yes", else: "no"), run.result]
    ])
  end

  @doc "Records how a run stands now."
  def mark(%Run{} = run, changes),
    do: run |> Ecto.Changeset.change(changes) |> Repo.update!()

  @doc """
  Called when the broker starts. A run that was under way when it last stopped did not finish,
  and one that was waiting is not started behind anyone's back: a person starts it again.
  """
  def fail_interrupted do
    for run <- Repo.all(from r in Run, where: r.status in ["running", "queued"]) do
      {status, why} =
        if run.status == "running",
          do: {"failed", "The broker stopped while this ran."},
          else: {"stopped", "The broker restarted before this started."}

      mark(run, status: status, result: why, finished_at: now())
    end
  end

  def now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc "Where the agent's own output for a run is kept."
  def transcript_path(%Run{id: id}), do: Path.join([".local", "runs", "#{id}.jsonl"])

  @doc "What the agent did, read from its output: a list of {:call, name, args}, {:say, text} and {:final, text}."
  def transcript(%Run{} = run) do
    case File.read(transcript_path(run)) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true), item <- items(line), do: item

      _ ->
        []
    end
  end

  @doc """
  How a run ended, from the agent's exit status and output: {status, what to show}. An agent that
  started without Aperture's tools did nothing, whatever it says and however cleanly it ended.
  """
  def outcome(exit, out) do
    lines = String.split(out, "\n", trim: true)
    final = lines |> Enum.flat_map(&items/1) |> Enum.find(&match?({:final, _, _}, &1))

    cond do
      Enum.any?(lines, &no_tools?/1) ->
        {"failed", "The agent started without Aperture's tools, so it did nothing."}

      exit == :timeout ->
        {"failed", "The agent ran out of time."}

      match?({:final, _, false}, final) and exit == 0 ->
        {"done", elem(final, 1)}

      final ->
        {"failed", elem(final, 1)}

      true ->
        {"failed", "The agent ended without an answer (exit #{inspect(exit)})."}
    end
  end

  # Claude Code's first line lists the tools it started with.
  defp no_tools?(line) do
    case Jason.decode(line) do
      {:ok, %{"type" => "system", "subtype" => "init"} = init} ->
        not Enum.any?(init["tools"] || [], &String.starts_with?(&1, "mcp__aperture__"))

      _ ->
        false
    end
  end

  @doc false
  def items(line) do
    case Jason.decode(line) do
      {:ok, %{"type" => "assistant", "message" => %{"content" => content}}}
      when is_list(content) ->
        Enum.flat_map(content, fn
          %{"type" => "tool_use", "name" => name, "input" => input} ->
            [{:call, String.replace_prefix(name, "mcp__aperture__", ""), Jason.encode!(input)}]

          %{"type" => "text", "text" => text} ->
            [{:say, text}]

          _ ->
            []
        end)

      {:ok, %{"type" => "result"} = e} ->
        [{:final, to_string(e["result"] || ""), e["is_error"] == true}]

      _ ->
        []
    end
  end
end
